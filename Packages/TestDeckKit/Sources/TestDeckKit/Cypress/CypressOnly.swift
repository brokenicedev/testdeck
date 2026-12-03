import Foundation

/// Runs only some tests of the selected specs. Cypress has no option for it without a plugin
/// (@cypress/grep), so TestDeck writes, outside the project, a support file that loads the
/// project's own support file and then skips (pending) every test not selected. The project
/// is not changed; the patterns reach the browser through `CYPRESS_TESTDECK_ONLY`.
public enum CypressOnly {
    public static let environmentKey = "CYPRESS_TESTDECK_ONLY"

    /// Regex matching the test's full title ("describe … test", as `titlePath.join(' ')`).
    /// `${…}` in a template literal title matches anything.
    public static func pattern(for test: DiscoveredTest) -> String {
        let title = (test.describePath + [test.name]).joined(separator: " ")
        let parts = title.components(separatedBy: "${")
        var source = NSRegularExpression.escapedPattern(for: parts[0])
        for part in parts.dropFirst() {
            if let close = part.firstIndex(of: "}") {
                source += ".*" + NSRegularExpression.escapedPattern(for: String(part[part.index(after: close)...]))
            } else {
                source += NSRegularExpression.escapedPattern(for: "${" + part)
            }
        }
        return "^" + source + "$"
    }

    /// Value of `CYPRESS_TESTDECK_ONLY` (Cypress parses it as JSON).
    public static func environment(_ tests: [DiscoveredTest]) -> [String: String] {
        let patterns = Array(Set(tests.map(pattern(for:)))).sorted()
        let json = (try? JSONEncoder().encode(patterns)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
        return [environmentKey: json]
    }

    /// The project's support file, absolute (nil when the project has none).
    public static func projectSupportFile(root: URL, config: CypressConfig) -> String? {
        let candidates = config.supportFile.map { [$0] }
            ?? ["js", "ts", "jsx", "tsx"].map { "cypress/support/e2e.\($0)" }
        return candidates.map { root.appendingPathComponent($0).path }.first { FileManager.default.fileExists(atPath: $0) }
    }

    public static func script(projectSupport: String?) -> String {
        let load = projectSupport.map { path in
            let literal = (try? JSONEncoder().encode(path)).map { String(decoding: $0, as: UTF8.self) } ?? "\"\(path)\""
            return "import \(literal)\n"
        } ?? ""
        return """
        // Written by TestDeck for one run: the project's support file, then only the selected tests.
        \(load)
        const only = (Cypress.env('TESTDECK_ONLY') || []).map((source) => new RegExp(source))
        if (only.length) {
          beforeEach(function () {
            const title = Cypress.currentTest.titlePath.join(' ')
            if (!only.some((re) => re.test(title))) this.skip()
          })
        }

        """
    }

    /// Writes the support file into the run's folder.
    public static func install(in directory: URL, projectSupport: String?) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("testdeck-support.js")
        try script(projectSupport: projectSupport).write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// The selected tests, or nil when they are every test of their files (whole specs run).
    public static func selection(_ tests: [DiscoveredTest], in catalogTests: [DiscoveredTest]) -> [DiscoveredTest]? {
        let files = Set(tests.map(\.file))
        let selected = Set(tests.map(\.id))
        let inFiles = catalogTests.filter { files.contains($0.file) }
        return inFiles.allSatisfy { selected.contains($0.id) } ? nil : tests
    }
}
