import AppKit
import Foundation

/// An installed editor or terminal that can open a project folder.
struct ExternalApp: Identifiable, Hashable {
    let id: String   // bundle identifier
    let name: String
    let url: URL

    var icon: NSImage { NSWorkspace.shared.icon(forFile: url.path) }
}

/// Editors and terminals TestDeck can hand a folder to. Only installed ones are offered.
/// The preferred one is chosen in Settings › General (UserDefaults keys below).
enum ExternalApps {
    static let editorKey = "preferredEditor"
    static let terminalKey = "preferredTerminal"

    private static let knownEditors: [(String, String)] = [
        ("com.jetbrains.PhpStorm", "PhpStorm"),
        ("com.microsoft.VSCode", "Visual Studio Code"),
        ("com.todesktop.230313mzl4w4u92", "Cursor"),
        ("dev.zed.Zed", "Zed"),
        ("com.sublimetext.4", "Sublime Text"),
        ("com.panic.Nova", "Nova"),
        ("com.apple.dt.Xcode", "Xcode"),
    ]

    private static let knownTerminals: [(String, String)] = [
        ("com.apple.Terminal", "Terminal"),
        ("com.googlecode.iterm2", "iTerm"),
        ("dev.warp.Warp-Stable", "Warp"),
        ("com.mitchellh.ghostty", "Ghostty"),
    ]

    static var editors: [ExternalApp] { installed(knownEditors) }
    static var terminals: [ExternalApp] { installed(knownTerminals) }

    /// Preferred editor, or the first installed one.
    static var preferredEditor: ExternalApp? { preferred(editors, key: editorKey) }
    /// Preferred terminal, or Terminal.app.
    static var preferredTerminal: ExternalApp? { preferred(terminals, key: terminalKey) }

    private static func installed(_ list: [(String, String)]) -> [ExternalApp] {
        list.compactMap { id, name in
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { ExternalApp(id: id, name: name, url: $0) }
        }
    }

    private static func preferred(_ apps: [ExternalApp], key: String) -> ExternalApp? {
        let saved = UserDefaults.standard.string(forKey: key)
        return apps.first { $0.id == saved } ?? apps.first
    }

    static func revealInFinder(_ folder: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([folder])
    }

    /// Opens a file at a line in the preferred editor, using the editor's URL scheme when it
    /// has one (PhpStorm, VS Code, Cursor, Zed, Sublime, Nova); otherwise the file is opened
    /// without the line.
    static func openFile(_ file: URL, line: Int?) async throws {
        let path = file.path
        let encoded = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
        let query = path.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+"))) ?? path
        let line = line ?? 1
        guard let editor = preferredEditor else {
            NSWorkspace.shared.open(file)
            return
        }
        let scheme: String? = switch editor.id {
        case "com.jetbrains.PhpStorm": "phpstorm://open?file=\(query)&line=\(line)"
        case "com.microsoft.VSCode": "vscode://file\(encoded):\(line)"
        case "com.todesktop.230313mzl4w4u92": "cursor://file\(encoded):\(line)"
        case "dev.zed.Zed": "zed://file\(encoded):\(line)"
        case "com.sublimetext.4": "subl://open?url=file://\(query)&line=\(line)"
        case "com.panic.Nova": "nova://open?path=\(query)&line=\(line)"
        default: nil
        }
        if let scheme, let url = URL(string: scheme), NSWorkspace.shared.urlForApplication(toOpen: url) != nil {
            NSWorkspace.shared.open(url)
        } else {
            try await open(file, with: editor)
        }
    }

    static func open(_ folder: URL, with app: ExternalApp) async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        _ = try await NSWorkspace.shared.open([folder], withApplicationAt: app.url, configuration: configuration)
    }
}
