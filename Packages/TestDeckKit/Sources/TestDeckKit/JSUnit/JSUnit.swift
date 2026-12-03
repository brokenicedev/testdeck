import Foundation

/// JavaScript unit test runners. Both read `describe` / `it` / `test` files and write the
/// same JSON report (Vitest's `json` reporter follows Jest's format). They always run on this
/// Mac, from node_modules, never in a container.
public enum JSUnitFramework: String, Sendable, Codable, CaseIterable {
    case vitest, jest

    public var displayName: String {
        switch self {
        case .vitest: "Vitest"
        case .jest: "Jest"
        }
    }

    public var kind: FrameworkKind {
        switch self {
        case .vitest: .vitest
        case .jest: .jest
        }
    }

    public var binary: String { "node_modules/.bin/\(rawValue)" }

    /// The runner the project uses: Vitest first (a project moving from Jest to Vitest often
    /// still declares both).
    public static func detect(_ report: DiscoveryReport) -> JSUnitFramework? {
        allCases.first { report.framework($0.kind) != nil }
    }
}

/// Which files are tests, read statically from the runner's configuration (defaults when the
/// file does not list them).
public struct JSUnitConfig: Sendable, Equatable {
    public var framework: JSUnitFramework
    public var configFile: String?
    public var include: [String]
    public var exclude: [String]

    static let extensions = "{js,jsx,ts,tsx,mjs,cjs,mts,cts}"

    public static func defaults(_ framework: JSUnitFramework) -> [String] {
        switch framework {
        case .vitest: ["**/*.{test,spec}.\(extensions)"]
        case .jest: ["**/__tests__/**/*.\(extensions)", "**/*.{test,spec}.\(extensions)"]
        }
    }

    /// Folders never searched: dependencies, build output, PHP and Cypress.
    public static let ignoredFolders: Set<String> = ["node_modules", "vendor", "dist", "build", "coverage", "storage",
                                                     "bootstrap", ".git", ".nuxt", ".next", ".output", "cypress", "playwright-report"]

    public static func load(root: URL, framework: JSUnitFramework) -> JSUnitConfig {
        let candidates: [String] = switch framework {
        case .vitest: ["vitest.config.ts", "vitest.config.js", "vitest.config.mts", "vitest.config.mjs",
                       "vite.config.ts", "vite.config.js", "vite.config.mts", "vite.config.mjs"]
        case .jest: ["jest.config.js", "jest.config.ts", "jest.config.mjs", "jest.config.cjs", "jest.config.json"]
        }
        var config = JSUnitConfig(framework: framework, configFile: nil, include: defaults(framework), exclude: [])
        for name in candidates {
            guard let text = try? String(contentsOf: root.appendingPathComponent(name), encoding: .utf8) else { continue }
            config.configFile = name
            let source = JSSource.stripComments(text)
            let key = framework == .vitest ? "include" : "testMatch"
            // vite.config without a `test` block configures the app, not Vitest.
            if framework == .vitest, name.hasPrefix("vite."), !source.contains("test") { config.configFile = nil; continue }
            if let list = stringArray(after: key, in: source), !list.isEmpty { config.include = list.map(JSSource.normalize) }
            if let list = stringArray(after: framework == .vitest ? "exclude" : "testPathIgnorePatterns", in: source) {
                config.exclude = list.map(JSSource.normalize)
            }
            return config
        }
        // Jest also reads the "jest" key of package.json.
        if framework == .jest, let data = try? Data(contentsOf: root.appendingPathComponent("package.json")),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let jest = json["jest"] as? [String: Any] {
            config.configFile = "package.json"
            if let match = jest["testMatch"] as? [String], !match.isEmpty {
                config.include = match.map { JSSource.normalize($0.replacingOccurrences(of: "<rootDir>/", with: "")) }
            }
            if let ignore = jest["testPathIgnorePatterns"] as? [String] { config.exclude = ignore }
        }
        return config
    }

    /// The string literals of the array after `key:` (e.g. `include: ['src/**/*.test.ts']`).
    static func stringArray(after key: String, in source: String) -> [String]? {
        guard let range = source.range(of: #"\b\#(key)\s*:\s*\["#, options: .regularExpression) else { return nil }
        let chars = Array(source[range.upperBound...])
        var result: [String] = []
        var i = 0
        while i < chars.count, chars[i] != "]" {
            if let (value, end) = JSSource.stringLiteral(chars, at: i) {
                result.append(value.replacingOccurrences(of: "<rootDir>/", with: ""))
                i = end
            } else {
                i += 1
            }
        }
        return result
    }

    /// Jest's ignore list holds regular expressions; Vitest's exclude holds globs.
    func isExcluded(_ path: String) -> Bool {
        exclude.contains { pattern in
            if framework == .jest {
                return path.range(of: pattern, options: .regularExpression) != nil || path.contains(pattern)
            }
            return Glob(pattern).matches(path)
        }
    }
}

/// The JavaScript unit test files of a project, parsed statically.
public struct JSUnitCatalog: Sendable, Equatable {
    public var config: JSUnitConfig
    public var specs: [CypressCatalog.Spec]

    public var framework: JSUnitFramework { config.framework }
    public var testCount: Int { specs.reduce(0) { $0 + $1.tests.count } }

    public static func discover(root: URL, config: JSUnitConfig, limit: Int = 5000) -> JSUnitCatalog {
        let globs = config.include.map(Glob.init)
        let fm = FileManager.default
        var files: [String] = []
        if let e = fm.enumerator(atPath: root.path) {
            while files.count < limit, let item = e.nextObject() as? String {
                let name = (item as NSString).lastPathComponent
                let isDir = e.fileAttributes?[.type] as? FileAttributeType == .typeDirectory
                if isDir {
                    if JSUnitConfig.ignoredFolders.contains(name) || name.hasPrefix(".") { e.skipDescendants() }
                    continue
                }
                guard globs.contains(where: { $0.matches(item) }), !config.isExcluded(item) else { continue }
                files.append(item)
            }
        }
        let specs = files.sorted().compactMap { file -> CypressCatalog.Spec? in
            guard let text = try? String(contentsOf: root.appendingPathComponent(file), encoding: .utf8) else { return nil }
            return CypressCatalog.Spec(file: file, tests: CypressSpecParser.parse(text, file: file, dialect: .jest))
        }
        return JSUnitCatalog(config: config, specs: specs)
    }
}

/// Command line of a run: results in a JSON file, coverage (when asked) as Clover.
public enum JSUnitCommand {
    public static func arguments(_ framework: JSUnitFramework, files: [String]?, resultsFile: String,
                                 coverageDirectory: String? = nil) -> [String] {
        var args: [String]
        switch framework {
        case .vitest:
            args = ["run", "--reporter=default", "--reporter=json", "--outputFile.json=\(resultsFile)"]
            if let coverageDirectory {
                args += ["--coverage.enabled=true", "--coverage.reporter=clover", "--coverage.reportOnFailure=true",
                         "--coverage.reportsDirectory=\(coverageDirectory)"]
            }
        case .jest:
            args = ["--json", "--outputFile=\(resultsFile)"]
            if let coverageDirectory {
                args += ["--coverage", "--coverageReporters=clover", "--coverageDirectory=\(coverageDirectory)"]
            }
            if files?.isEmpty == false { args.append("--runTestsByPath") }
        }
        return args + (files ?? [])
    }

    /// No colors, no watch mode, no interactive prompts.
    public static let environment = ["NO_COLOR": "1", "FORCE_COLOR": "0", "CI": "1"]
}

/// Jest's JSON report (also written by Vitest's `json` reporter).
public enum JSUnitResults {
    public struct Report: Sendable, Equatable {
        public var specs: [CypressJUnit.SpecResult]
        /// Files that could not run (import / syntax error), with Jest's or Vitest's message.
        public var fileErrors: [String: String]
    }

    /// `roots`: the project folder as the runner sees it (also its resolved path: /tmp vs /private/tmp).
    public static func parse(_ data: Data, roots: [String]) -> Report? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = json["testResults"] as? [[String: Any]] else { return nil }
        func relative(_ path: String) -> String {
            for root in roots where path.hasPrefix(root + "/") { return String(path.dropFirst(root.count + 1)) }
            return path
        }
        var specs: [CypressJUnit.SpecResult] = []
        var errors: [String: String] = [:]
        for file in results {
            guard let name = file["name"] as? String else { continue }
            let path = relative(name)
            let assertions = file["assertionResults"] as? [[String: Any]] ?? []
            if assertions.isEmpty, file["status"] as? String == "failed" {
                errors[path] = clean(file["message"] as? String ?? "The file could not run")
                continue
            }
            let cases = assertions.map { a -> CypressJUnit.Case in
                let titles = (a["ancestorTitles"] as? [String] ?? []) + [a["title"] as? String ?? ""]
                let status: CypressOutcome.Status = switch a["status"] as? String {
                case "passed": .passed
                case "failed": .failed
                default: .pending          // pending, skipped, todo, disabled
                }
                let failure = (a["failureMessages"] as? [String] ?? []).joined(separator: "\n\n")
                let details = clean(failure)
                return CypressJUnit.Case(fullTitle: titles.joined(separator: " "), status: status,
                                         durationMs: (a["duration"] as? Double).map { ($0 * 1000).rounded() / 1000 },
                                         message: details.split(separator: "\n").first.map(String.init),
                                         details: details.isEmpty ? nil : details)
            }
            specs.append(CypressJUnit.SpecResult(file: path, cases: cases))
        }
        return Report(specs: specs, fileErrors: errors)
    }

    /// Without ANSI escapes (some runners color even with NO_COLOR).
    static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Results mapped onto the discovered tests. Rows of an `.each` test are folded into that
    /// test (failed if any row failed); results of tests not found statically keep their own id.
    /// A file that could not run fails all its tests.
    public static func outcomes(_ report: Report, catalog: JSUnitCatalog) -> [CypressOutcome] {
        outcomes(report, specs: catalog.specs)
    }

    /// Same mapping for any statically parsed JavaScript test files (Playwright too).
    public static func outcomes(_ report: Report, specs catalogSpecs: [CypressCatalog.Spec]) -> [CypressOutcome] {
        var byTitle: [String: CypressTest] = [:]
        var templates: [(file: String, regex: NSRegularExpression, test: CypressTest)] = []
        for spec in catalogSpecs {
            for test in spec.tests {
                byTitle[spec.file + "\n" + test.fullTitle] = test
                if test.isEach, let regex = templateRegex(test.fullTitle) { templates.append((spec.file, regex, test)) }
            }
        }
        var result: [String: CypressOutcome] = [:]
        var order: [String] = []
        func add(_ o: CypressOutcome) {
            if var existing = result[o.id] {
                // Another row of the same .each test.
                if o.status == .failed, existing.status != .failed {
                    existing.status = .failed
                    existing.message = o.message
                    existing.details = o.details
                    existing.screenshots = o.screenshots
                    existing.trace = o.trace
                } else if existing.status == .pending, o.status == .passed {
                    existing.status = .passed
                }
                existing.durationMs = (existing.durationMs ?? 0) + (o.durationMs ?? 0)
                result[o.id] = existing
            } else {
                result[o.id] = o
                order.append(o.id)
            }
        }
        for spec in report.specs {
            for c in spec.cases {
                let test = byTitle[spec.file + "\n" + c.fullTitle] ?? templates.first { t in
                    t.file == spec.file && t.regex.firstMatch(in: c.fullTitle, range: NSRange(c.fullTitle.startIndex..., in: c.fullTitle)) != nil
                }?.test ?? eachTest(in: catalogSpecs, file: spec.file, fullTitle: c.fullTitle)
                let message = test?.isEach == true && c.status == .failed ? c.message.map { "\(c.fullTitle): \($0)" } : c.message
                add(CypressOutcome(id: test?.id ?? spec.file + "::" + c.fullTitle, file: spec.file,
                                   fullTitle: test?.fullTitle ?? c.fullTitle, status: c.status, durationMs: c.durationMs,
                                   message: message, details: c.details, screenshots: c.screenshots, trace: c.trace))
            }
        }
        for (file, message) in report.fileErrors.sorted(by: { $0.key < $1.key }) {
            let tests = catalogSpecs.first { $0.file == file }?.tests ?? []
            // Jest starts with "● Test suite failed to run": the cause is the next line.
            let first = message.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
                .first { !$0.isEmpty && !$0.hasPrefix("●") }
            if tests.isEmpty {
                add(CypressOutcome(id: file + "::", file: file, fullTitle: (file as NSString).lastPathComponent, status: .failed,
                                   message: first, details: message))
            }
            for t in tests {
                add(CypressOutcome(id: t.id, file: file, fullTitle: t.fullTitle, status: .failed,
                                   message: "The file could not run: " + (first ?? ""), details: message))
            }
        }
        return order.compactMap { result[$0] }
    }

    /// A row whose title the template does not explain (the runner formats some placeholders its
    /// own way): the only `.each` test of the innermost describe that contains it.
    static func eachTest(in specs: [CypressCatalog.Spec], file: String, fullTitle: String) -> CypressTest? {
        let each = specs.first { $0.file == file }?.tests.filter(\.isEach) ?? []
        let containing = each.filter { $0.describePath.isEmpty || fullTitle.hasPrefix($0.describePath.joined(separator: " ") + " ") }
        guard let depth = containing.map(\.describePath.count).max() else { return nil }
        let innermost = containing.filter { $0.describePath.count == depth }
        return innermost.count == 1 ? innermost[0] : nil
    }

    /// `add(%i, %i) = %i` / `$name is $age` → a regex matching the titles the runner builds.
    static func templateRegex(_ template: String) -> NSRegularExpression? {
        // Placeholders become a marker before escaping; "%%" prints a literal "%".
        let any = "\u{2}", percent = "\u{1}"
        var t = template.replacingOccurrences(of: "%%", with: percent)
        t = t.replacingOccurrences(of: #"\$\{[^}]*\}"#, with: any, options: .regularExpression)   // `double ${n}`
        t = t.replacingOccurrences(of: #"%[sdifjoOpc#]"#, with: any, options: .regularExpression)
        t = t.replacingOccurrences(of: #"\$[A-Za-z_][A-Za-z0-9_]*(\.[A-Za-z_][A-Za-z0-9_]*)*"#, with: any, options: .regularExpression)
        guard t.contains(any) else { return nil }
        let pattern = NSRegularExpression.escapedPattern(for: t)
            .replacingOccurrences(of: any, with: ".+")
            .replacingOccurrences(of: percent, with: "%")
        return try? NSRegularExpression(pattern: "^" + pattern + "$")
    }
}

/// The per-file line Vitest's default reporter and Jest print when a test file ends:
/// ` ✓ src/a.test.js (3 tests) 4ms`, ` ❯ b.test.js (7 tests | 1 failed) 5ms`, `PASS src/a.test.js`.
public enum JSUnitProgress {
    public static func finishedFile(line: String) -> String? {
        let text = JSUnitResults.clean(line)
        for prefix in ["PASS ", "FAIL "] where text.hasPrefix(prefix) {
            return text.dropFirst(prefix.count).split(separator: " ").first.map(String.init)
        }
        guard let first = text.first, "✓❯×↓".contains(first) else { return nil }
        let rest = text.dropFirst().trimmingCharacters(in: .whitespaces)
        guard let space = rest.firstIndex(of: " "), rest[space...].trimmingCharacters(in: .whitespaces).hasPrefix("("),
              rest.range(of: #"\(\d+ tests?"#, options: .regularExpression) != nil else { return nil }
        return String(rest[..<space])
    }
}
