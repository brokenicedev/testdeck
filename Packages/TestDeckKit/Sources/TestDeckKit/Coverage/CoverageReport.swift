import Foundation

/// Coverage of one source file. Missing data is nil, never 0 (spec §16).
public struct CoverageFile: Codable, Sendable, Equatable, Identifiable {
    /// Relative to the project root when inside it.
    public var path: String
    public var linesTotal: Int
    public var linesCovered: Int
    public var methodsTotal: Int?
    public var methodsCovered: Int?
    /// nil when the report has no branch data (PHPUnit's Clover always reports 0 conditionals).
    public var branchesTotal: Int?
    public var branchesCovered: Int?
    public var coveredLines: [Int]
    public var uncoveredLines: [Int]

    public var id: String { path }
    /// nil when the file has no executable lines.
    public var lineRate: Double? { linesTotal > 0 ? Double(linesCovered) / Double(linesTotal) : nil }
    public var methodRate: Double? {
        guard let t = methodsTotal, let c = methodsCovered, t > 0 else { return nil }
        return Double(c) / Double(t)
    }
    public var branchRate: Double? {
        guard let t = branchesTotal, let c = branchesCovered, t > 0 else { return nil }
        return Double(c) / Double(t)
    }
}

public struct CoverageReport: Codable, Sendable, Equatable {
    public enum Format: String, Codable, Sendable { case clover, cobertura }

    public var format: Format
    public var generatedAt: Date?
    public var files: [CoverageFile]

    public init(format: Format, generatedAt: Date?, files: [CoverageFile]) {
        self.format = format
        self.generatedAt = generatedAt
        self.files = files.sorted { $0.path < $1.path }
    }

    public var linesTotal: Int { files.reduce(0) { $0 + $1.linesTotal } }
    public var linesCovered: Int { files.reduce(0) { $0 + $1.linesCovered } }
    public var lineRate: Double? { linesTotal > 0 ? Double(linesCovered) / Double(linesTotal) : nil }
    public var methodsTotal: Int? { sum(\.methodsTotal) }
    public var methodsCovered: Int? { sum(\.methodsCovered) }
    public var methodRate: Double? {
        guard let t = methodsTotal, let c = methodsCovered, t > 0 else { return nil }
        return Double(c) / Double(t)
    }
    public var branchesTotal: Int? { sum(\.branchesTotal) }
    public var branchesCovered: Int? { sum(\.branchesCovered) }
    public var branchRate: Double? {
        guard let t = branchesTotal, let c = branchesCovered, t > 0 else { return nil }
        return Double(c) / Double(t)
    }
    /// Files with executable lines and none of them covered.
    public var uncoveredFiles: [CoverageFile] { files.filter { $0.linesTotal > 0 && $0.linesCovered == 0 } }

    private func sum(_ key: KeyPath<CoverageFile, Int?>) -> Int? {
        let values = files.compactMap { $0[keyPath: key] }
        return values.isEmpty ? nil : values.reduce(0, +)
    }

    /// Coverage aggregated per folder (every ancestor folder of every file).
    public func folders() -> [String: (covered: Int, total: Int)] {
        var result: [String: (covered: Int, total: Int)] = [:]
        for f in files {
            var parts = f.path.split(separator: "/").map(String.init)
            parts.removeLast()
            var path = ""
            for part in parts {
                path = path.isEmpty ? part : "\(path)/\(part)"
                let old = result[path] ?? (0, 0)
                result[path] = (old.covered + f.linesCovered, old.total + f.linesTotal)
            }
        }
        return result
    }

    /// Combines the reports of several test steps (same files covered by different steps):
    /// a line is covered if any step covered it.
    public func merged(with other: CoverageReport) -> CoverageReport {
        var byPath = Dictionary(files.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        for f in other.files {
            guard var existing = byPath[f.path] else { byPath[f.path] = f; continue }
            let before = Set(existing.coveredLines)
            let covered = before.union(f.coveredLines)
            // Statements newly covered by the other step (line lists also contain method lines,
            // so totals come from the statement counts, increased by the lines gained).
            let gained = covered.subtracting(before).count
            existing.uncoveredLines = Set(existing.uncoveredLines).union(f.uncoveredLines).subtracting(covered).sorted()
            existing.coveredLines = covered.sorted()
            existing.linesTotal = max(existing.linesTotal, f.linesTotal)
            existing.linesCovered = min(existing.linesTotal, max(existing.linesCovered + gained, f.linesCovered))
            existing.methodsCovered = [existing.methodsCovered, f.methodsCovered].compactMap { $0 }.max()
            byPath[f.path] = existing
        }
        return CoverageReport(format: format, generatedAt: [generatedAt, other.generatedAt].compactMap { $0 }.max(), files: Array(byPath.values))
    }

    /// Files whose line coverage dropped compared with `previous` (same path), with both rates.
    public func regressions(since previous: CoverageReport, tolerance: Double = 0.0001) -> [(file: CoverageFile, before: Double, after: Double)] {
        let old = Dictionary(previous.files.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        return files.compactMap { f in
            guard let after = f.lineRate, let before = old[f.path]?.lineRate, after < before - tolerance else { return nil }
            return (f, before, after)
        }
    }
}

/// Parses coverage XML. Paths under `processRoot` (the root as the test process saw it, e.g.
/// a container path) become relative to the project.
public enum CoverageParser {
    public enum ParseError: Error, Equatable { case invalid(String), unknownFormat }

    public static func parse(_ xml: String, processRoot: String) throws -> CoverageReport {
        try parse(xml, paths: PathMapper(processRoot: processRoot))
    }

    public static func parse(_ xml: String, paths: PathMapper) throws -> CoverageReport {
        let doc: XMLDocument
        do { doc = try XMLDocument(xmlString: xml, options: []) } catch { throw ParseError.invalid(error.localizedDescription) }
        guard let root = doc.rootElement() else { throw ParseError.unknownFormat }
        if root.name == "coverage", root.attribute(forName: "line-rate") != nil { return cobertura(root, paths: paths) }
        if root.name == "coverage" { return clover(root, paths: paths) }
        throw ParseError.unknownFormat
    }

    static func relative(_ path: String, _ paths: PathMapper) -> String {
        paths.relative(path) ?? path
    }

    // MARK: Clover (PHPUnit --coverage-clover, Istanbul's clover reporter)

    static func clover(_ root: XMLElement, paths: PathMapper) -> CoverageReport {
        let generated = root.attribute(forName: "generated")?.stringValue.flatMap(Double.init).map(Date.init(timeIntervalSince1970:))
        let fileNodes = (try? root.nodes(forXPath: "//file")) ?? []
        let files: [CoverageFile] = fileNodes.compactMap { node in
            // PHPUnit puts the absolute path in `name`; Istanbul (Jest, Vitest) in `path`.
            guard let e = node as? XMLElement,
                  let name = e.attribute(forName: "path")?.stringValue ?? e.attribute(forName: "name")?.stringValue else { return nil }
            // File-level metrics are the last <metrics> child of <file> (classes have their own).
            let metrics = (e.children ?? []).compactMap { $0 as? XMLElement }.last { $0.name == "metrics" }
            func metric(_ key: String) -> Int? { metrics?.attribute(forName: key)?.stringValue.flatMap(Int.init) }
            var covered = Set<Int>(), uncovered = Set<Int>()
            for child in e.children ?? [] {
                guard let line = child as? XMLElement, line.name == "line",
                      let num = line.attribute(forName: "num")?.stringValue.flatMap(Int.init),
                      let count = line.attribute(forName: "count")?.stringValue.flatMap(Int.init) else { continue }
                if count > 0 { covered.insert(num) } else { uncovered.insert(num) }
            }
            uncovered.subtract(covered)
            let conditionals = metric("conditionals") ?? 0
            return CoverageFile(path: relative(name, paths),
                                linesTotal: metric("statements") ?? (covered.count + uncovered.count),
                                linesCovered: metric("coveredstatements") ?? covered.count,
                                methodsTotal: metric("methods"), methodsCovered: metric("coveredmethods"),
                                branchesTotal: conditionals > 0 ? conditionals : nil,
                                branchesCovered: conditionals > 0 ? metric("coveredconditionals") : nil,
                                coveredLines: covered.sorted(), uncoveredLines: uncovered.sorted())
        }
        return CoverageReport(format: .clover, generatedAt: generated, files: files)
    }

    // MARK: Cobertura (PHPUnit --coverage-cobertura, many JS tools)

    static func cobertura(_ root: XMLElement, paths: PathMapper) -> CoverageReport {
        let generated = root.attribute(forName: "timestamp")?.stringValue.flatMap(Double.init)
            .map { Date(timeIntervalSince1970: $0 > 1e11 ? $0 / 1000 : $0) }
        let sources = ((try? root.nodes(forXPath: "sources/source")) ?? []).compactMap { $0.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) }
        var byFile: [String: (covered: Set<Int>, uncovered: Set<Int>, branches: Int?, branchesCovered: Int?)] = [:]
        for node in (try? root.nodes(forXPath: "//class")) ?? [] {
            guard let c = node as? XMLElement, let filename = c.attribute(forName: "filename")?.stringValue else { return CoverageReport(format: .cobertura, generatedAt: generated, files: []) }
            let full = filename.hasPrefix("/") ? filename : (sources.first.map { ($0 as NSString).appendingPathComponent(filename) } ?? filename)
            var entry = byFile[full] ?? ([], [], nil, nil)
            for l in (try? c.nodes(forXPath: "lines/line")) ?? [] {
                guard let line = l as? XMLElement,
                      let num = line.attribute(forName: "number")?.stringValue.flatMap(Int.init),
                      let hits = line.attribute(forName: "hits")?.stringValue.flatMap(Int.init) else { continue }
                if hits > 0 { entry.covered.insert(num) } else { entry.uncovered.insert(num) }
                // condition-coverage="50% (1/2)"
                if line.attribute(forName: "branch")?.stringValue == "true",
                   let cc = line.attribute(forName: "condition-coverage")?.stringValue,
                   let open = cc.firstIndex(of: "("), let slash = cc.firstIndex(of: "/"), let close = cc.firstIndex(of: ")"),
                   let done = Int(cc[cc.index(after: open)..<slash]), let all = Int(cc[cc.index(after: slash)..<close]) {
                    entry.branches = (entry.branches ?? 0) + all
                    entry.branchesCovered = (entry.branchesCovered ?? 0) + done
                }
            }
            byFile[full] = entry
        }
        let files = byFile.map { path, e -> CoverageFile in
            let uncovered = e.uncovered.subtracting(e.covered)
            return CoverageFile(path: relative(path, paths), linesTotal: e.covered.count + uncovered.count, linesCovered: e.covered.count,
                                methodsTotal: nil, methodsCovered: nil, branchesTotal: e.branches, branchesCovered: e.branchesCovered,
                                coveredLines: e.covered.sorted(), uncoveredLines: uncovered.sorted())
        }
        return CoverageReport(format: .cobertura, generatedAt: generated, files: files)
    }
}
