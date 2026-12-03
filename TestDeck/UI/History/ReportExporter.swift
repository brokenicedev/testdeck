import AppKit
import SwiftUI
import TestDeckKit
import UniformTypeIdentifiers
import WebKit

/// Saves a report: asks where, writes the text formats directly and prints the HTML to an A4 PDF.
@MainActor
enum ReportExporter {
    /// `render` gives the text of a format (HTML for PDF). Returns the saved file.
    @discardableResult
    static func export(_ format: ReportFormat, fileName: String, render: (ReportFormat) -> String) async throws -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(fileName).\(format.fileExtension)"
        panel.allowedContentTypes = [UTType(filenameExtension: format.fileExtension) ?? .data]
        panel.canCreateDirectories = true
        panel.message = tr("Secret values in the command line are masked.")
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        let text = render(format)
        if format == .pdf {
            try await PDFPrinter().print(html: text, to: url)
        } else {
            try Data(text.utf8).write(to: url, options: .atomic)
        }
        return url
    }
}

/// Prints HTML to a paginated PDF with an off-screen web view.
@MainActor
final class PDFPrinter: NSObject, WKNavigationDelegate {
    private var loaded: CheckedContinuation<Void, Error>?
    /// AppKit ends the print operation on a thread of its own.
    nonisolated(unsafe) private var printed: CheckedContinuation<Bool, Never>?

    func print(html: String, to url: URL) async throws {
        let page = NSSize(width: 595, height: 842)  // A4 in points
        let webView = WKWebView(frame: NSRect(origin: .zero, size: NSSize(width: page.width - 72, height: page.height)))
        webView.navigationDelegate = self
        // Printing needs a window, even one that is never shown.
        let window = NSWindow(contentRect: webView.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = webView
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            loaded = c
            webView.loadHTMLString(html, baseURL: nil)
        }

        let info = NSPrintInfo(dictionary: [.jobSavingURL: url])
        info.jobDisposition = .save
        info.paperSize = page
        info.topMargin = 36
        info.bottomMargin = 36
        info.leftMargin = 36
        info.rightMargin = 36
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false
        let operation = webView.printOperation(with: info)
        operation.showsPrintPanel = false
        operation.showsProgressPanel = false
        operation.view?.frame = webView.bounds
        let ok = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            printed = c
            operation.runModal(for: window, delegate: self, didRun: #selector(printOperationDidRun(_:success:contextInfo:)),
                               contextInfo: nil)
        }
        window.contentView = nil
        guard ok, FileManager.default.fileExists(atPath: url.path) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: tr("The PDF could not be created.")])
        }
    }

    @objc nonisolated private func printOperationDidRun(_ operation: NSPrintOperation, success: Bool, contextInfo: UnsafeMutableRawPointer?) {
        printed?.resume(returning: success)
        printed = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded?.resume()
        loaded = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        loaded?.resume(throwing: error)
        loaded = nil
    }
}

/// What an Export menu saves, built only when a format is picked (it may load every result).
struct ReportSource {
    let fileName: String
    let render: (ReportFormat) -> String

    init(_ report: RunReport) {
        fileName = ReportRenderer.fileName(report)
        render = { ReportRenderer.render(report, as: $0) }
    }

    init(_ comparison: RunComparison) {
        fileName = ReportRenderer.fileName(comparison)
        render = { ReportRenderer.render(comparison, as: $0) }
    }
}

/// "Export" menu: one item per format.
struct ExportMenu: View {
    let formats: [ReportFormat]
    var iconOnly = false
    let source: () -> ReportSource?
    @Environment(AppState.self) private var appState

    var body: some View {
        Menu {
            ForEach(formats) { format in
                Button(format.title + "…") { export(format) }
            }
        } label: {
            if iconOnly {
                Image(systemName: "square.and.arrow.up")
            } else {
                Label(tr("Export"), systemImage: "square.and.arrow.up")
            }
        }
        .menuStyle(.button)
        .buttonStyle(.deckOutline(accent: .blue, compact: true))
        .fixedSize()
        .help(tr("Export a report of the run (Markdown, HTML, JSON, CSV, JUnit, PDF)"))
    }

    private func export(_ format: ReportFormat) {
        guard let source = source() else {
            appState.show(.error, tr("The run is not saved yet: try again in a moment."))
            return
        }
        Task {
            do {
                if let url = try await ReportExporter.export(format, fileName: source.fileName, render: source.render) {
                    appState.show(.success, tr("Saved {1}.", "\(url.lastPathComponent)"))
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            } catch {
                appState.show(.error, error.localizedDescription)
            }
        }
    }
}
