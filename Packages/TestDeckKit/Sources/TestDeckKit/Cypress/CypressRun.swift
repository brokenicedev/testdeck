import Foundation
import GRDB

/// `cypress run` as TestDeck launches it: headless, on this Mac, with TestDeck's reporter
/// (live events on stdout, one results file per spec in `reportDirectory`).
public enum CypressCommand {
    public static let binary = "node_modules/.bin/cypress"

    /// `specs` nil = every spec of the config. Cypress cannot run a single test without a
    /// plugin (@cypress/grep), so the smallest unit is a spec file.
    /// `supportFile`: TestDeck's support file that runs only the selected tests (`CypressOnly`).
    public static func arguments(specs: [String]?, reporter: String, reportDirectory: String, supportFile: String? = nil) -> [String] {
        var args = ["run", "--reporter", reporter, "--reporter-options", "output=\(reportDirectory)"]
        if let specs, !specs.isEmpty { args += ["--spec", specs.joined(separator: ",")] }
        if let supportFile { args += ["--config", "supportFile=\(supportFile)"] }
        return args
    }

    /// No ANSI colors in the output TestDeck reads.
    public static let environment = ["NO_COLOR": "1", "FORCE_COLOR": "0", "CYPRESS_NO_COMMAND_LOG": "1"]
}

/// "Running:  orders.cy.js   (3 of 15)" in Cypress's output.
public struct CypressProgress: Sendable, Equatable {
    public var spec: String
    public var index: Int
    public var total: Int

    public static func parse(line: String) -> CypressProgress? {
        let text = line.trimmingCharacters(in: .whitespaces)
        guard text.hasPrefix("Running:"), text.hasSuffix(")"), let open = text.lastIndex(of: "(") else { return nil }
        let counter = text[text.index(after: open)..<text.index(before: text.endIndex)].split(separator: " ")
        guard counter.count == 3, counter[1] == "of", let i = Int(counter[0]), let n = Int(counter[2]) else { return nil }
        let spec = text[text.index(text.startIndex, offsetBy: 8)..<open].trimmingCharacters(in: .whitespaces)
        return CypressProgress(spec: spec, index: i, total: n)
    }
}

/// Result of one Cypress test.
public struct CypressOutcome: Sendable, Equatable, Codable, Identifiable {
    public enum Status: String, Sendable, Codable { case passed, failed, pending }
    /// `CypressTest.id` when the test was found statically, else `<file>::<full title>`.
    public var id: String
    public var file: String
    public var fullTitle: String
    public var status: Status
    public var durationMs: Double?
    public var message: String?
    public var details: String?
    /// Relative to the project root.
    public var screenshots: [String]
    /// Playwright trace (zip) of the failed attempt, for the trace viewer.
    public var trace: String?

    public init(id: String, file: String, fullTitle: String, status: Status, durationMs: Double? = nil,
                message: String? = nil, details: String? = nil, screenshots: [String] = [], trace: String? = nil) {
        self.trace = trace
        self.id = id
        self.file = file
        self.fullTitle = fullTitle
        self.status = status
        self.durationMs = durationMs
        self.message = message
        self.details = details
        self.screenshots = screenshots
    }
}

/// Results of one spec. Also reads the JUnit files of Cypress's built-in mocha-junit-reporter
/// (one file per spec, the spec path on the "Root Suite", test names as full titles).
public enum CypressJUnit {
    public struct SpecResult: Sendable, Equatable {
        /// Path as Cypress reports it (relative to the project root).
        public var file: String
        public var cases: [Case]
    }

    public struct Case: Sendable, Equatable {
        public var fullTitle: String
        public var status: CypressOutcome.Status
        public var durationMs: Double?
        public var message: String?
        public var details: String?
        /// Playwright attachments (absolute paths).
        public var screenshots: [String] = []
        public var trace: String? = nil
    }

    public static func parse(_ data: Data) -> SpecResult? {
        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse(), let file = delegate.file else { return nil }
        return SpecResult(file: file, cases: delegate.cases)
    }

    /// Every junit-*.xml in `directory`.
    public static func load(directory: URL) -> [SpecResult] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "xml" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .compactMap { (try? Data(contentsOf: $0)).flatMap(parse) }
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        var file: String?
        var cases: [Case] = []
        private var current: Case?
        private var text = ""
        private var inFailure = false

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                    attributes: [String: String] = [:]) {
            switch name {
            case "testsuite":
                if file == nil, let f = attributes["file"], !f.isEmpty { file = f }
            case "testcase":
                current = Case(fullTitle: attributes["name"] ?? "", status: .passed,
                               durationMs: attributes["time"].flatMap(Double.init).map { ($0 * 1_000_000).rounded() / 1000 })
            case "failure", "error":
                current?.status = .failed
                current?.message = attributes["message"]
                inFailure = true
                text = ""
            case "skipped":
                current?.status = .pending
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { if inFailure { text += string } }
        func parser(_ parser: XMLParser, foundCDATA block: Data) {
            if inFailure { text += String(decoding: block, as: UTF8.self) }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            switch name {
            case "failure", "error":
                let details = text.trimmingCharacters(in: .whitespacesAndNewlines)
                current?.details = details.isEmpty ? nil : details
                inFailure = false
            case "testcase":
                if let c = current { cases.append(c) }
                current = nil
            default: break
            }
        }
    }
}

public enum CypressResults {
    /// Matches JUnit results to the statically found tests (same file, same full title) and
    /// attaches the failure screenshots found under `screenshotsFolder`.
    public static func outcomes(_ specs: [CypressJUnit.SpecResult], catalog: CypressCatalog,
                                screenshots: [String] = []) -> [CypressOutcome] {
        var byKey: [String: CypressTest] = [:]
        for spec in catalog.specs {
            for test in spec.tests { byKey[spec.file + "\n" + test.fullTitle] = test }
        }
        var result: [CypressOutcome] = []
        for spec in specs {
            let file = normalize(spec.file)
            for c in spec.cases {
                let test = byKey[file + "\n" + c.fullTitle]
                let shots = c.status == .failed ? matchScreenshots(test: test, fullTitle: c.fullTitle, file: file, in: screenshots) : []
                result.append(CypressOutcome(id: test?.id ?? file + "::" + c.fullTitle, file: file, fullTitle: c.fullTitle,
                                             status: c.status, durationMs: c.durationMs, message: c.message,
                                             details: c.details, screenshots: shots))
            }
        }
        return result
    }

    static func normalize(_ path: String) -> String {
        var p = path
        while p.hasPrefix("./") { p.removeFirst(2) }
        return p
    }

    /// Cypress names failure screenshots "<describe> -- <test> (failed).png" inside a folder
    /// named after the spec. Compared loosely: Cypress replaces characters invalid in names.
    static func matchScreenshots(test: CypressTest?, fullTitle: String, file: String, in screenshots: [String]) -> [String] {
        let specName = (file as NSString).lastPathComponent
        let title = test.map { ($0.describePath + [$0.title]).joined(separator: " -- ") } ?? fullTitle
        let key = loose(title)
        return screenshots.filter { path in
            let components = path.split(separator: "/").map(String.init)
            guard components.dropLast().contains(specName), let name = components.last else { return false }
            let stem = (name as NSString).deletingPathExtension
            guard stem.contains("(failed)") else { return false }
            let bare = stem.replacingOccurrences(of: "(failed)", with: "")
            let looseName = loose(bare.replacingOccurrences(of: #"\(attempt \d+\)"#, with: "", options: .regularExpression))
            return !key.isEmpty && looseName == key
        }
    }

    private static func loose(_ s: String) -> String {
        String(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    /// PNG files under `folder` (relative to the project root), relative paths.
    public static func screenshots(root: URL, folder: String) -> [String] {
        let base = root.appendingPathComponent(folder)
        guard let e = FileManager.default.enumerator(atPath: base.path) else { return [] }
        var found: [String] = []
        while found.count < 2000, let item = e.nextObject() as? String {
            if item.lowercased().hasSuffix(".png") { found.append(folder + "/" + item) }
        }
        return found.sorted()
    }
}

/// Where the specs that reset the database will write. laracasts/cypress swaps `.env` with
/// `.env.cypress` for the run (`activateCypressEnvFile`) and back at the end.
public struct CypressEnvironmentCheck: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        /// No spec resets the database.
        case notNeeded
        /// `.env.cypress` exists, is switched in by the support file and uses another database.
        case isolated(database: String)
        case missingEnvFile
        /// `.env.cypress` uses the same database as `.env`.
        case sameDatabase(String)
        /// `.env.cypress` exists but nothing calls `activateCypressEnvFile`.
        case swapNotWired
    }

    public var state: State
    /// `.env` is currently the Cypress one (`.env.backup` holds the development one).
    public var isSwapped: Bool

    public var isSafe: Bool {
        switch state {
        case .notNeeded, .isolated: true
        default: false
        }
    }

    public static func inspect(root: URL, catalog: CypressCatalog) -> CypressEnvironmentCheck {
        let fm = FileManager.default
        let swapped = fm.fileExists(atPath: root.appendingPathComponent(".env.backup").path)
            && !fm.fileExists(atPath: root.appendingPathComponent(".env.cypress").path)
        guard !catalog.databaseResetFiles.isEmpty else { return CypressEnvironmentCheck(state: .notNeeded, isSwapped: swapped) }
        // While swapped, .env is the Cypress file and .env.backup the development one.
        let cypressURL = root.appendingPathComponent(swapped ? ".env" : ".env.cypress")
        let localURL = root.appendingPathComponent(swapped ? ".env.backup" : ".env")
        guard let cypress = EnvFile.load(cypressURL) else { return CypressEnvironmentCheck(state: .missingEnvFile, isSwapped: swapped) }
        let local = EnvFile.load(localURL)
        func target(_ env: EnvFile?) -> String {
            [env?["DB_CONNECTION"], env?["DB_HOST"], env?["DB_PORT"], env?["DB_DATABASE"]].map { $0 ?? "" }.joined(separator: "|")
        }
        let database = cypress["DB_DATABASE"] ?? "default"
        if target(cypress) == target(local) { return CypressEnvironmentCheck(state: .sameDatabase(database), isSwapped: swapped) }
        guard swapWired(root: root, catalog: catalog) else { return CypressEnvironmentCheck(state: .swapNotWired, isSwapped: swapped) }
        return CypressEnvironmentCheck(state: .isolated(database: database), isSwapped: swapped)
    }

    /// The support file (or a spec) asks for the swap.
    static func swapWired(root: URL, catalog: CypressCatalog) -> Bool {
        var files = catalog.specs.map(\.file)
        if let support = catalog.config.supportFile { files.insert(JSSource.normalize(support), at: 0) }
        return files.contains { file in
            (try? String(contentsOf: root.appendingPathComponent(file), encoding: .utf8))?.contains("activateCypressEnvFile") == true
        }
    }

    /// Puts the development `.env` back when a run was stopped before Cypress's `after()` hook.
    /// Only renames; never reads or writes the contents. Returns true when it restored.
    @discardableResult
    public static func restoreIfSwapped(root: URL) throws -> Bool {
        let fm = FileManager.default
        let env = root.appendingPathComponent(".env"), backup = root.appendingPathComponent(".env.backup"),
            cypress = root.appendingPathComponent(".env.cypress")
        guard fm.fileExists(atPath: backup.path), !fm.fileExists(atPath: cypress.path), fm.fileExists(atPath: env.path) else { return false }
        try fm.moveItem(at: env, to: cypress)
        try fm.moveItem(at: backup, to: env)
        return true
    }
}

/// A Cypress run, kept per project (separate from the PHPUnit history and dashboard).
public struct E2ERun: Codable, Sendable, Identifiable, Equatable, FetchableRecord, PersistableRecord {
    public enum Status: String, Codable, Sendable { case passed, failed, cancelled, couldNotRun }

    public var id: String
    public var projectId: Int64
    public var framework: String
    public var scopeTitle: String
    public var specs: [String]?
    public var startedAt: Date
    public var durationMs: Double?
    public var status: Status
    public var detail: String?
    public var total: Int
    public var passed: Int
    public var failed: Int
    public var pending: Int
    public var gitBranch: String?
    public var gitSha: String?
    public var command: String
    public var outcomes: [CypressOutcome]

    public static let databaseTableName = "e2e_run"

    public init(id: String = UUID().uuidString, projectId: Int64, framework: String = "cypress", scopeTitle: String,
                specs: [String]?, startedAt: Date, durationMs: Double?, status: Status, detail: String? = nil,
                gitBranch: String? = nil, gitSha: String? = nil, command: String, outcomes: [CypressOutcome]) {
        self.id = id
        self.projectId = projectId
        self.framework = framework
        self.scopeTitle = scopeTitle
        self.specs = specs
        self.startedAt = startedAt
        self.durationMs = durationMs
        self.status = status
        self.detail = detail
        self.gitBranch = gitBranch
        self.gitSha = gitSha
        self.command = command
        self.outcomes = outcomes
        total = outcomes.count
        passed = outcomes.filter { $0.status == .passed }.count
        failed = outcomes.filter { $0.status == .failed }.count
        pending = outcomes.filter { $0.status == .pending }.count
    }
}

public struct E2EStore: Sendable {
    public let database: AppDatabase
    public var keep = 100

    public init(database: AppDatabase) { self.database = database }

    public func save(_ run: E2ERun) throws {
        try database.writer.write { db in
            try run.insert(db)
            let old = try E2ERun.filter(Column("projectId") == run.projectId && Column("framework") == run.framework)
                .order(Column("startedAt").desc).limit(-1, offset: keep).fetchAll(db)
            for r in old { try r.delete(db) }
        }
    }

    /// Newest first.
    public func runs(projectId: Int64, framework: String = "cypress", limit: Int = 50) throws -> [E2ERun] {
        try database.reader.read { db in
            try E2ERun.filter(Column("projectId") == projectId && Column("framework") == framework)
                .order(Column("startedAt").desc).limit(limit).fetchAll(db)
        }
    }

    public func run(id: String) throws -> E2ERun? {
        try database.reader.read { db in try E2ERun.fetchOne(db, key: id) }
    }

    /// Latest result of every test across runs (a spec run updates only its tests).
    public func latestOutcomes(projectId: Int64, framework: String = "cypress") throws -> [String: CypressOutcome] {
        var latest: [String: CypressOutcome] = [:]
        for run in try runs(projectId: projectId, framework: framework, limit: 100).reversed() where run.status != .couldNotRun {
            for o in run.outcomes { latest[o.id] = o }
        }
        return latest
    }
}

extension CypressOutcome {
    public var testStatus: TestStatus {
        switch status {
        case .passed: .passed
        case .failed: .failed
        case .pending: .skipped
        }
    }

    /// The result as the Test Explorer rows show it (failure line, duration).
    public var testOutcome: TestOutcome {
        TestOutcome(testId: id, isDiscovered: true, name: fullTitle, dataset: nil, className: nil, file: file, line: nil,
                    status: testStatus, durationMs: durationMs, assertions: nil, message: message, details: details,
                    expected: nil, actual: nil, failureType: nil)
    }
}
