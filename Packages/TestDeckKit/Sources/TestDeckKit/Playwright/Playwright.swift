import Foundation

/// Which files are Playwright tests, read statically from playwright.config (never run):
/// `testDir`, `testMatch`, `testIgnore` and the project names.
public struct PlaywrightConfig: Sendable, Equatable {
    public var file: String
    /// Relative to the project root ("" = the config's folder).
    public var testDir: String
    /// Globs relative to `testDir`.
    public var testMatch: [String]
    public var testIgnore: [String]
    /// `projects: [{ name: 'chromium' … }]`, usually one per browser.
    public var projects: [String]
    public var baseURL: String?
    /// Settings computed in code (or regular expressions) that TestDeck could not read.
    public var unreadable: [String] = []

    public static let defaultTestMatch = ["**/*.{spec,test}.{js,jsx,ts,tsx,mjs,cjs,mts,cts}"]
    public static let files = ["playwright.config.ts", "playwright.config.js", "playwright.config.mjs",
                               "playwright.config.mts", "playwright.config.cjs", "playwright.config.cts"]

    public static func load(root: URL) -> PlaywrightConfig? {
        for name in files {
            guard let text = try? String(contentsOf: root.appendingPathComponent(name), encoding: .utf8) else { continue }
            return parse(text, file: name)
        }
        return nil
    }

    public static func parse(_ text: String, file: String) -> PlaywrightConfig {
        let source = JSSource.stripComments(text)
        var config = PlaywrightConfig(file: file, testDir: "", testMatch: defaultTestMatch, testIgnore: [], projects: [], baseURL: nil)
        if let dir = string(after: "testDir", in: source) {
            config.testDir = JSSource.normalize(dir).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if config.testDir == "." { config.testDir = "" }
        } else if source.range(of: #"\btestDir\s*:"#, options: .regularExpression) != nil {
            config.unreadable.append("testDir")
        }
        if let match = string(after: "testMatch", in: source) {
            config.testMatch = [match]
        } else if let list = JSUnitConfig.stringArray(after: "testMatch", in: source), !list.isEmpty {
            config.testMatch = list
        } else if source.range(of: #"\btestMatch\s*:"#, options: .regularExpression) != nil {
            config.unreadable.append("testMatch")
        }
        if let ignore = string(after: "testIgnore", in: source) {
            config.testIgnore = [ignore]
        } else if let list = JSUnitConfig.stringArray(after: "testIgnore", in: source) {
            config.testIgnore = list
        }
        config.testMatch = config.testMatch.map(JSSource.normalize)
        config.baseURL = string(after: "baseURL", in: source)
        config.projects = names(inProjectsOf: source)
        return config
    }

    /// The string literal right after `key:` (not a regular expression or an expression).
    static func string(after key: String, in source: String) -> String? {
        guard let range = source.range(of: #"\b\#(key)\s*:\s*"#, options: .regularExpression) else { return nil }
        let chars = Array(source[range.upperBound...])
        return JSSource.stringLiteral(chars, at: 0)?.0
    }

    static func names(inProjectsOf source: String) -> [String] {
        guard let range = source.range(of: #"\bprojects\s*:\s*\["#, options: .regularExpression) else { return [] }
        let rest = String(source[range.upperBound...])
        var names: [String] = []
        var search = rest.startIndex
        while let r = rest.range(of: #"\bname\s*:\s*"#, options: .regularExpression, range: search..<rest.endIndex) {
            if let (name, _) = JSSource.stringLiteral(Array(rest[r.upperBound...].prefix(200)), at: 0) { names.append(name) }
            search = r.upperBound
        }
        return names
    }

    func isTest(_ relativeToTestDir: String) -> Bool {
        let name = (relativeToTestDir as NSString).lastPathComponent
        guard testMatch.contains(where: { Glob($0).matches(relativeToTestDir) || Glob($0).matches(name) }) else { return false }
        return !testIgnore.contains { Glob($0).matches(relativeToTestDir) || Glob($0).matches(name) }
    }
}

/// The Playwright tests of a project.
public struct PlaywrightCatalog: Sendable, Equatable {
    public var config: PlaywrightConfig
    public var specs: [CypressCatalog.Spec]

    public var testCount: Int { specs.reduce(0) { $0 + $1.tests.count } }

    public static func discover(root: URL, config: PlaywrightConfig, limit: Int = 5000) -> PlaywrightCatalog {
        let base = config.testDir
        var files: [String] = []
        if let e = FileManager.default.enumerator(atPath: root.appendingPathComponent(base).path) {
            while files.count < limit, let item = e.nextObject() as? String {
                let name = (item as NSString).lastPathComponent
                if e.fileAttributes?[.type] as? FileAttributeType == .typeDirectory {
                    if JSUnitConfig.ignoredFolders.contains(name) || name.hasPrefix(".") || name == "test-results" { e.skipDescendants() }
                    continue
                }
                guard config.isTest(item) else { continue }
                files.append(base.isEmpty ? item : base + "/" + item)
            }
        }
        let specs = files.sorted().compactMap { file -> CypressCatalog.Spec? in
            guard let text = try? String(contentsOf: root.appendingPathComponent(file), encoding: .utf8) else { return nil }
            return CypressCatalog.Spec(file: file, tests: CypressSpecParser.parse(text, file: file, dialect: .playwright))
        }
        return PlaywrightCatalog(config: config, specs: specs)
    }
}

/// `playwright test` with TestDeck's reporter (live events) and the line reporter (console).
public enum PlaywrightCommand {
    public static let binary = "node_modules/.bin/playwright"

    /// `files` nil = every test. Traces are kept for failed tests, for the trace viewer.
    /// `files`: paths, or `path:line` to run only the test (or describe) declared on that line.
    public static func arguments(files: [String]?, reporter: String) -> [String] {
        ["test", "--reporter=\(reporter),line", "--trace=retain-on-failure"] + (files ?? [])
    }

    /// `file:line` of each test (Playwright runs only the tests declared there).
    public static func locations(_ tests: [DiscoveredTest]) -> [String] {
        Array(Set(tests.map { "\($0.file):\($0.line)" })).sorted()
    }

    public static func environment(resultsFile: String) -> [String: String] {
        ["TESTDECK_RESULTS": resultsFile, "NO_COLOR": "1", "FORCE_COLOR": "0", "CI": "1", "PW_TEST_HTML_REPORT_OPEN": "never"]
    }
}

/// TestDeck's Playwright reporter: a `##testdeck ` JSON line per test as it ends, and every
/// result in `$TESTDECK_RESULTS` at the end.
public enum PlaywrightReporter {
    public static let prefix = "##testdeck "

    public struct Attachment: Codable, Sendable, Equatable {
        public var name: String
        public var path: String
        public var contentType: String?
    }

    public struct Event: Codable, Sendable, Equatable {
        public enum Kind: String, Codable, Sendable { case begin, testBegin, test, error, end }
        public var event: Kind
        public var total: Int?
        public var file: String?
        public var line: Int?
        public var titles: [String]?
        public var project: String?
        public var status: String?
        public var expectedStatus: String?
        public var retry: Int?
        public var durationMs: Double?
        public var message: String?
        public var details: String?
        public var attachments: [Attachment]?
    }

    public static func event(line: some StringProtocol) -> Event? {
        let text = line.trimmingCharacters(in: .whitespaces)
        guard text.hasPrefix(prefix) else { return nil }
        return try? JSONDecoder().decode(Event.self, from: Data(text.dropFirst(prefix.count).utf8))
    }

    /// The results file written at the end.
    public static func load(_ url: URL) -> [Event] {
        struct File: Decodable { var results: [Event] }
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode(File.self, from: data))?.results ?? []
    }

    /// Results of the tests that ended: one per test and browser project, the last attempt
    /// (a test that passed on a retry is flaky: passed, with a note).
    public static func outcomes(_ events: [Event], specs: [CypressCatalog.Spec]) -> [CypressOutcome] {
        var last: [String: Event] = [:]
        var order: [String] = []
        var failedBefore = Set<String>()
        for e in events where e.event == .test {
            guard let file = e.file, let titles = e.titles else { continue }
            let key = file + "\n" + titles.joined(separator: "\n") + "\n" + (e.project ?? "")
            if last[key] == nil { order.append(key) } else if last[key].map(isFailure) == true { failedBefore.insert(key) }
            last[key] = e
        }
        let projects = Set(last.values.compactMap(\.project).filter { !$0.isEmpty })
        var byFile: [String: [CypressJUnit.Case]] = [:]
        var files: [String] = []
        for key in order {
            guard let e = last[key], let file = e.file, let titles = e.titles else { continue }
            var status: CypressOutcome.Status = e.status == "skipped" ? .pending : isFailure(e) ? .failed : .passed
            var message = e.message?.split(separator: "\n").first.map(String.init)
            if e.status == "timedOut", message == nil { message = "Timed out" }
            if e.status == "interrupted" { status = .failed; message = "Interrupted: the run was stopped" }
            if e.expectedStatus == "failed", e.status == "passed" { message = "Expected to fail (test.fail()), but it passed" }
            if status == .passed, failedBefore.contains(key) { message = "Flaky: passed on retry \(e.retry ?? 1)" }
            if projects.count > 1, let p = e.project, let m = message { message = "[\(p)] " + m }
            let attachments = e.attachments ?? []
            var c = CypressJUnit.Case(fullTitle: titles.joined(separator: " "), status: status, durationMs: e.durationMs,
                                      message: message, details: status == .failed ? e.details : nil)
            c.screenshots = attachments.filter { $0.contentType?.hasPrefix("image/") == true }.map(\.path)
            c.trace = attachments.first { $0.name == "trace" }?.path
            if byFile[file] == nil { files.append(file) }
            byFile[file, default: []].append(c)
        }
        let report = JSUnitResults.Report(specs: files.map { CypressJUnit.SpecResult(file: $0, cases: byFile[$0] ?? []) }, fileErrors: [:])
        return JSUnitResults.outcomes(report, specs: specs)
    }

    public static func isFailure(_ e: Event) -> Bool {
        guard let status = e.status, status != "skipped" else { return false }
        return status != (e.expectedStatus ?? "passed")
    }

    /// A readable console line for an event (nil = nothing to show).
    public static func consoleLine(_ e: Event) -> String? {
        guard e.event == .test, let titles = e.titles else { return nil }
        let mark = e.status == "skipped" ? "-" : isFailure(e) ? "✘" : "✓"
        return "  \(mark) \(e.file ?? "") › \(titles.joined(separator: " › "))" + (e.project.map { $0.isEmpty ? "" : " [\($0)]" } ?? "")
    }

    @discardableResult
    public static func install(in directory: URL) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("testdeck-playwright-reporter.cjs")
        try script.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    public static let script = #"""
    // TestDeck reporter for Playwright: one "##testdeck " JSON line per event on stdout,
    // and every result in the file given by TESTDECK_RESULTS.
    const fs = require('fs')
    const path = require('path')

    class TestDeckReporter {
      constructor() { this.results = [] }
      printsToStdio() { return true }
      emit(event) { process.stdout.write('##testdeck ' + JSON.stringify(event) + '\n') }
      onBegin(config, suite) { this.emit({ event: 'begin', total: suite.allTests().length }) }
      onTestBegin(test) { this.emit({ event: 'testBegin', file: this.file(test), titles: this.titles(test) }) }
      onTestEnd(test, result) {
        const project = test.parent && test.parent.project ? test.parent.project() : undefined
        const error = result.error || (result.errors && result.errors[0])
        const e = {
          event: 'test', file: this.file(test), line: test.location.line, titles: this.titles(test),
          project: project ? project.name : '', status: result.status, expectedStatus: test.expectedStatus,
          retry: result.retry, durationMs: result.duration,
          message: error ? this.clean(error.message || String(error.value || '')) : undefined,
          details: error ? this.clean(error.stack || error.message || '') : undefined,
          attachments: (result.attachments || []).filter(a => a.path).map(a => ({ name: a.name, path: a.path, contentType: a.contentType })),
        }
        this.results.push(e)
        this.emit(e)
      }
      onError(error) { this.emit({ event: 'error', message: this.clean(error.message || String(error.value || '')) }) }
      onEnd(result) {
        this.emit({ event: 'end' })
        const out = process.env.TESTDECK_RESULTS
        if (out) fs.writeFileSync(out, JSON.stringify({ status: result.status, results: this.results }))
      }
      file(test) { return path.relative(process.cwd(), test.location.file).split(path.sep).join('/') }
      titles(test) {
        const describes = []
        for (let s = test.parent; s; s = s.parent) if (s.type === 'describe') describes.unshift(s.title)
        return describes.concat([test.title])
      }
      clean(text) { return String(text).replace(/\u001b\[[0-9;]*m/g, '') }
    }
    module.exports = TestDeckReporter
    """#
}
