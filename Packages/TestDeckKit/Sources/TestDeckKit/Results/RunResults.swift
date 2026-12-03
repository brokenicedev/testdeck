import Foundation

/// Result of one executed test case (a data set case is its own outcome).
public struct TestOutcome: Sendable, Equatable, Identifiable, Codable {
    /// Stable id of the test (same format as `DiscoveredTest.id`), shared by its data sets.
    public var testId: String
    /// Whether `testId` exists in the discovered catalog.
    public var isDiscovered: Bool
    public var name: String
    /// Text after "with data set" (e.g. `"two"`, `#0`).
    public var dataset: String?
    public var className: String?
    /// Relative path.
    public var file: String?
    public var line: Int?
    public var status: TestStatus
    public var durationMs: Double?
    public var assertions: Int?
    public var message: String?
    /// Failure location / stack ("file:line" lines).
    public var details: String?
    public var expected: String?
    public var actual: String?
    /// Exception or assertion class.
    public var failureType: String?

    public var id: String { dataset.map { "\(testId)#\($0)" } ?? testId }
}

/// Maps framework names back to discovered test ids (FRAMEWORK_DRIVERS.md §5).
public struct ResultMatcher: Sendable {
    /// Project root as the test process sees it (local path or container path).
    public let projectPath: String
    /// Maps reported paths (including symlinked vendor packages) to project paths.
    public let paths: PathMapper
    private let known: Set<String>
    /// "Tests\Unit\FooTest::test_bar" → id. Class + method identify a PHPUnit test even when
    /// the reported file path differs from the discovered one: PHPUnit reports *real* paths, so
    /// tests reached through a symlink (Composer path repositories in vendor/) or mounted
    /// elsewhere in a container would not match by path.
    private let phpunitByName: [String: String]
    /// Pest tests by file name + description, for the same reason.
    private let pestByDescription: [String: String]
    /// "tests\feature\usertest|__pest_evaluable_…" → id (Pest live names).
    private let pestEvaluable: [String: String]

    public init(catalog: TestCatalog?, projectPath: String, paths: PathMapper? = nil) {
        self.projectPath = projectPath.hasSuffix("/") ? String(projectPath.dropLast()) : projectPath
        self.paths = paths ?? PathMapper(processRoot: projectPath)
        let tests = catalog?.suites.flatMap(\.tests) ?? []
        known = Set(tests.map(\.id))
        var pest: [String: String] = [:]
        var pestDescriptions: [String: String] = [:]
        var byName: [String: String] = [:]
        for t in tests {
            switch t.style {
            case .phpunitMethod:
                byName["\(t.className ?? "")::\(t.name)"] = t.id
            case .pestFunction:
                pest["\(Self.classKey(file: t.file))|\(Self.evaluable(Self.pestDescription(t)))"] = t.id
                let description = (t.describePath + [t.name]).joined(separator: " → ")
                pestDescriptions["\((t.file as NSString).lastPathComponent)|\(description)"] = t.id
            case .cypress, .jsUnit, .playwright:
                break   // Cypress / Vitest / Jest results come from its own JUnit files, not PHP's.
            }
        }
        phpunitByName = byName
        pestByDescription = pestDescriptions
        pestEvaluable = pest
    }

    public func isKnown(_ id: String) -> Bool { known.contains(id) }

    /// Absolute path inside the project → relative; relative paths are returned unchanged.
    public func relative(_ path: String) -> String {
        paths.relative(path) ?? path
    }

    public func phpunitID(file: String, className: String, method: String) -> String {
        let cls = className.hasPrefix("\\") ? String(className.dropFirst()) : className
        return phpunitByName["\(cls)::\(method)"] ?? "\(relative(file))::\(cls)::\(method)"
    }

    /// From JUnit: "tests/X.php" + "`describe` → it works".
    public func pestID(file: String, description: String) -> String {
        let clean = description.replacingOccurrences(of: "`", with: "")
        let id = "\(relative(file))::\(clean)"
        if known.contains(id) { return id }
        return pestByDescription["\((file as NSString).lastPathComponent)|\(clean)"] ?? id
    }

    /// From TeamCity: class "P\Tests\Feature\UserTest" + "__pest_evaluable_…".
    public func pestID(className: String, evaluable: String) -> String? {
        var cls = className.hasPrefix("\\") ? String(className.dropFirst()) : className
        if cls.hasPrefix("P\\") { cls.removeFirst(2) }
        return pestEvaluable["\(cls.lowercased())|\(evaluable)"]
    }

    /// Pest's full description: "`a` → `b` → test" (Str::describe).
    static func pestDescription(_ t: DiscoveredTest) -> String {
        (t.describePath.map { "`\($0)`" } + [t.name]).joined(separator: " → ")
    }

    /// Pest's Str::evaluable: "_" → "__", " " → "_", any other byte outside [A-Za-z0-9_] and
    /// below 0x80 → "_" (multibyte characters are kept).
    static func evaluable(_ description: String) -> String {
        var out = "__pest_evaluable_"
        for scalar in description.replacingOccurrences(of: "_", with: "__").unicodeScalars {
            let v = scalar.value
            let keep = (v >= 48 && v <= 57) || (v >= 65 && v <= 90) || (v >= 97 && v <= 122) || v == 95 || v >= 0x80
            out.unicodeScalars.append(keep ? scalar : "_")
        }
        return out
    }

    static func classKey(file: String) -> String {
        (file.hasSuffix(".php") ? String(file.dropLast(4)) : file).replacingOccurrences(of: "/", with: "\\").lowercased()
    }
}

/// Results of a run, built live from TeamCity events and completed by the JUnit report.
/// JUnit is the source of truth for existence, assertions and failure-vs-error; TeamCity adds
/// what JUnit flattens (risky, incomplete, todo) plus expected / actual values.
public struct RunResults: Sendable, Equatable {
    public private(set) var outcomes: [TestOutcome] = []
    public private(set) var expectedCount: Int?
    public private(set) var hasJUnit = false
    private var index: [String: Int] = [:]
    private var suites: [String] = []      // class names from testSuiteStarted (TeamCity)

    private let matcher: ResultMatcher

    public init(matcher: ResultMatcher) {
        self.matcher = matcher
    }

    public static func == (a: Self, b: Self) -> Bool { a.outcomes == b.outcomes && a.hasJUnit == b.hasJUnit }

    // MARK: TeamCity (live)

    public mutating func apply(_ m: TeamCityMessage) {
        switch m.name {
        case "testCount":
            expectedCount = m["count"].flatMap(Int.init)
        case "testSuiteStarted":
            suites.append(m["name"] ?? "")
        case "testSuiteFinished":
            if !suites.isEmpty { suites.removeLast() }
        case "testStarted":
            var o = outcome(for: m)
            o.status = .running
            upsert(o)
        case "testFailed":
            var o = outcome(for: m)
            let message = m["message"] ?? ""
            let details = m["details"].flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            if details == nil && message.contains("did not perform any assertions") {
                o.status = .risky
            } else {
                o.status = Self.looksLikeException(message) ? .error : .failed
            }
            o.message = message
            o.details = details?.trimmingCharacters(in: .whitespacesAndNewlines)
            o.expected = m["expected"]
            o.actual = m["actual"]
            if let details, o.line == nil { o.line = Self.firstLine(in: details, file: o.file) }
            upsert(o)
        case "testIgnored":
            var o = outcome(for: m)
            let message = m["message"] ?? ""
            let hasDetails = !(m["details"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            o.status = message == "__TODO__" || hasDetails ? .incomplete : .skipped
            o.message = message == "__TODO__" ? "Todo" : message
            upsert(o)
        case "testFinished":
            var o = outcome(for: m)
            if o.status == .running || o.status == .notRun { o.status = .passed }
            o.durationMs = m["duration"].flatMap(Double.init)
            upsert(o)
        default:
            break
        }
    }

    // MARK: JUnit (final)

    public mutating func apply(junit cases: [JUnitCase]) {
        hasJUnit = true
        for c in cases {
            let (base, dataset) = Self.splitDataset(c.name)
            let testId: String
            var file: String?
            if let f = c.file, f.contains(".php::") {
                // Pest: "tests/X.php::description"
                let path = String(f[..<f.range(of: ".php::")!.lowerBound]) + ".php"
                file = matcher.relative(path)
                testId = matcher.pestID(file: path, description: base)
            } else {
                file = c.file.map(matcher.relative)
                testId = matcher.phpunitID(file: c.file ?? "", className: c.className ?? "", method: base)
            }
            let key = dataset.map { "\(testId)#\($0)" } ?? testId
            var o = index[key].map { outcomes[$0] } ?? TestOutcome(testId: testId, isDiscovered: matcher.isKnown(testId),
                                                                    name: displayName(base, dataset), dataset: dataset,
                                                                    className: c.className, file: file, line: c.line, status: .notRun)
            o.file = o.file ?? file
            o.line = c.line ?? o.line
            o.className = c.className ?? o.className
            o.assertions = c.assertions
            o.durationMs = c.time.map { $0 * 1000 } ?? o.durationMs
            switch c.result {
            case .error(let type, let text):
                o.status = .error
                o.failureType = type
                o.message = o.message ?? Self.junitMessage(text, testName: c.name)
            case .failure(let type, let text):
                o.status = .failed
                o.failureType = type
                o.message = o.message ?? Self.junitMessage(text, testName: c.name)
            case .skipped:
                if o.status != .incomplete { o.status = .skipped }
            case .passed:
                // TeamCity may have reported it as risky (JUnit flattens risky to passed).
                if o.status != .risky { o.status = .passed }
            }
            upsert(o)
        }
        // Live entries JUnit does not know about (e.g. unmatched Pest names) are replaced.
        let junitKeys = Set(cases.map { c -> String in
            let (base, dataset) = Self.splitDataset(c.name)
            let id = c.file?.contains(".php::") == true
                ? matcher.pestID(file: String(c.file![..<c.file!.range(of: ".php::")!.lowerBound]) + ".php", description: base)
                : matcher.phpunitID(file: c.file ?? "", className: c.className ?? "", method: base)
            return dataset.map { "\(id)#\($0)" } ?? id
        })
        outcomes.removeAll { !junitKeys.contains($0.id) && $0.testId.hasPrefix("unmatched:") }
        rebuildIndex()
    }

    /// When the run ends without a report (stopped, crashed): unfinished tests get `status`.
    public mutating func finishUnfinished(as status: TestStatus) {
        for i in outcomes.indices where outcomes[i].status == .running || outcomes[i].status == .queued {
            outcomes[i].status = status
        }
    }

    // MARK: Queries

    /// Worst status per test id (data sets combined).
    public var statusByTest: [String: TestStatus] {
        var result: [String: TestStatus] = [:]
        for o in outcomes {
            result[o.testId] = result[o.testId].map { Self.worst($0, o.status) } ?? o.status
        }
        return result
    }

    public func count(_ status: TestStatus) -> Int { outcomes.filter { $0.status == status }.count }
    public var failures: [TestOutcome] { outcomes.filter(\.status.isFailure) }

    public static func worst(_ a: TestStatus, _ b: TestStatus) -> TestStatus {
        let order: [TestStatus] = [.notRun, .passed, .skipped, .incomplete, .risky, .cancelled, .failed, .error, .queued, .running]
        return (order.firstIndex(of: a) ?? 0) >= (order.firstIndex(of: b) ?? 0) ? a : b
    }

    // MARK: Internals

    private mutating func outcome(for m: TeamCityMessage) -> TestOutcome {
        let rawName = m["name"] ?? ""
        let (base, dataset) = Self.splitDataset(rawName)
        var testId: String
        var file: String?
        var className: String?
        var displayBase = base

        if base.hasPrefix("__pest_evaluable_") {
            className = suites.last { $0.hasPrefix("P\\") }
            if let cls = className, let id = matcher.pestID(className: cls, evaluable: base) {
                testId = id
                file = String(id[..<id.range(of: "::")!.lowerBound])
                displayBase = String(id[id.range(of: "::")!.upperBound...]).components(separatedBy: " → ").last ?? base
            } else {
                testId = "unmatched:\(className ?? "")::\(base)"
            }
        } else if let hint = m["locationHint"], hint.hasPrefix("php_qn://") {
            // php_qn:///abs/tests/FooTest.php::\Tests\FooTest::method
            let parts = String(hint.dropFirst("php_qn://".count)).components(separatedBy: "::")
            let method = parts.count > 2 ? Self.splitDataset(parts[2]).base : base
            file = matcher.relative(parts[0])
            className = parts.count > 1 ? parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "\\")) : nil
            testId = matcher.phpunitID(file: parts[0], className: className ?? "", method: method)
        } else if let key = lastStartedKey(named: rawName) {
            return outcomes[index[key]!]
        } else {
            testId = "unmatched:\(suites.last ?? "")::\(base)"
        }

        let key = dataset.map { "\(testId)#\($0)" } ?? testId
        if let i = index[key] { return outcomes[i] }
        return TestOutcome(testId: testId, isDiscovered: matcher.isKnown(testId), name: displayName(displayBase, dataset),
                           dataset: dataset, className: className, file: file, line: nil, status: .notRun)
    }

    /// testFinished / testFailed carry no locationHint: find the started test with that name.
    private func lastStartedKey(named name: String) -> String? {
        let (base, dataset) = Self.splitDataset(name)
        return outcomes.last { o in
            o.dataset == dataset && (o.testId.hasSuffix("::\(base)") || o.testId.hasSuffix(base))
                && (o.status == .running || o.status == .failed || o.status == .error || o.status == .risky
                    || o.status == .skipped || o.status == .incomplete)
        }?.id
    }

    mutating func upsertRestored(_ o: TestOutcome) { upsert(o) }

    private mutating func upsert(_ o: TestOutcome) {
        if let i = index[o.id] {
            outcomes[i] = o
        } else {
            index[o.id] = outcomes.count
            outcomes.append(o)
        }
    }

    private mutating func rebuildIndex() {
        index = Dictionary(uniqueKeysWithValues: outcomes.enumerated().map { ($1.id, $0) })
    }

    private func displayName(_ base: String, _ dataset: String?) -> String {
        dataset.map { "\(base) with data set \($0)" } ?? base
    }

    static func splitDataset(_ name: String) -> (base: String, dataset: String?) {
        if let r = name.range(of: " with data set ") {
            return (String(name[..<r.lowerBound]), String(name[r.upperBound...]))
        }
        return (name, nil)
    }

    static func looksLikeException(_ message: String) -> Bool {
        message.range(of: #"^[A-Za-z_\\][\w\\]*(Exception|Error)\b"#, options: .regularExpression) != nil
    }

    /// First "path:line" in details that points to the test's file.
    static func firstLine(in details: String, file: String?) -> Int? {
        for line in details.split(separator: "\n") {
            guard let colon = line.lastIndex(of: ":"), let n = Int(line[line.index(after: colon)...]) else { continue }
            if let file, !line.hasSuffix(file + ":\(n)") && !line.contains(file) { continue }
            return n
        }
        return nil
    }

    /// JUnit failure text starts with the test name; keep the human message.
    static func junitMessage(_ text: String, testName: String) -> String {
        var t = text
        if t.hasPrefix(testName) { t.removeFirst(testName.count) }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
