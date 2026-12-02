import Foundation
import Testing
@testable import TestDeckKit

/// Real output captured from PHPUnit 11.5.58 and Pest 5.3.7 (paths normalized to /project).
private func output(_ name: String, _ file: String) throws -> String {
    let url = try #require(Bundle.module.url(forResource: "Fixtures/output/\(name)/\(file)", withExtension: nil))
    return try String(contentsOf: url, encoding: .utf8)
}

/// Feeds stderr like the app does and returns the results.
private func results(_ name: String, catalog: TestCatalog?, junit: Bool = true, cutAfterLine: Int? = nil) throws -> (RunResults, [String]) {
    var demux = StructuredStderr()
    var results = RunResults(matcher: ResultMatcher(catalog: catalog, projectPath: "/project"))
    var plain: [String] = []
    var lines = try output(name, "stderr.txt").components(separatedBy: "\n")
    if let cutAfterLine { lines = Array(lines.prefix(cutAfterLine)) }
    for line in lines {
        switch demux.consume(line) {
        case .teamCity(let m)?: results.apply(m)
        case .plain(let l)?: if !l.isEmpty { plain.append(l) }
        case nil: break
        }
    }
    if junit, !demux.junitXML.isEmpty { results.apply(junit: try JUnitParser.parse(demux.junitXML)) }
    return (results, plain)
}

/// Catalog of the fixture projects, as static discovery would build it.
private func phpunitCatalog() -> TestCatalog {
    let file = "tests/Unit/CasesTest.php"
    let names = ["test_skipped", "test_incomplete", "test_risky", "test_error", "test_arrays", "test_even"]
    var tests = names.map { DiscoveredTest(name: $0, style: .phpunitMethod, file: file, line: 1, className: "Tests\\Unit\\CasesTest") }
    tests += ["test_addition", "test_wrong_sum", "slow"].map {
        DiscoveredTest(name: $0, style: .phpunitMethod, file: "tests/Unit/MathTest.php", line: 1, className: "Tests\\Unit\\MathTest")
    }
    return TestCatalog(runner: .phpunit, suites: [.init(name: "Unit", roots: ["tests/Unit"], tests: tests, files: [])], unreadableFiles: [])
}

private func pestCatalog() -> TestCatalog {
    let user = "tests/Feature/UserTest.php", cases = "tests/Feature/CasesTest.php"
    let tests = [
        DiscoveredTest(name: "adds numbers", style: .pestFunction, file: user, line: 2),
        DiscoveredTest(name: "adds numbers twice", style: .pestFunction, file: user, line: 3),
        DiscoveredTest(name: "it handles (special) chars: a.b", style: .pestFunction, file: user, line: 4),
        DiscoveredTest(name: "it uses a dataset", style: .pestFunction, file: user, line: 5, hasDataset: true),
        DiscoveredTest(name: "it shows the profile", style: .pestFunction, file: user, line: 7, describePath: ["profile"]),
        DiscoveredTest(name: "it is skipped", style: .pestFunction, file: cases, line: 2),
        DiscoveredTest(name: "it is a todo", style: .pestFunction, file: cases, line: 3),
        DiscoveredTest(name: "it throws", style: .pestFunction, file: cases, line: 4),
        DiscoveredTest(name: "it compares strings", style: .pestFunction, file: cases, line: 5),
        DiscoveredTest(name: "it checks evens", style: .pestFunction, file: cases, line: 6, hasDataset: true),
    ]
    return TestCatalog(runner: .pest, suites: [.init(name: "Feature", roots: ["tests/Feature"], tests: tests, files: [])], unreadableFiles: [])
}

@Suite struct TeamCityTests {
    @Test func parsesEscapes() throws {
        let m = try #require(TeamCityMessage(line: "##teamcity[testFailed name='a|'b' message='x|ny |[z|] |||0x2192' flowId='1']"))
        #expect(m.name == "testFailed")
        #expect(m["name"] == "a'b")
        #expect(m["message"] == "x\ny [z] |→")
        #expect(TeamCityMessage(line: "plain text") == nil)
        #expect(TeamCityMessage(line: "##teamcity[broken name='x]") == nil)
    }

    @Test func demuxSeparatesTeamCityJUnitAndRealErrors() {
        var d = StructuredStderr()
        #expect(d.consume("PHP Warning: x") == .plain("PHP Warning: x"))
        if case .teamCity(let m)? = d.consume("##teamcity[testCount count='3' flowId='1']") { #expect(m["count"] == "3") } else { Issue.record() }
        #expect(d.consume("<?xml version=\"1.0\"?>") == nil)
        #expect(d.consume("<testsuites>") == nil)
        #expect(d.consume("</testsuites>") == nil)
        #expect(d.consume("after") == .plain("after"))
        #expect(d.junitXML.contains("<testsuites>"))
    }
}

@Suite struct PestNameTests {
    @Test func evaluableMatchesPestSource() {
        #expect(ResultMatcher.evaluable("it handles (special) chars: a.b") == "__pest_evaluable_it_handles__special__chars__a_b")
        #expect(ResultMatcher.evaluable("`profile` → it shows the profile") == "__pest_evaluable__profile__→_it_shows_the_profile")
        #expect(ResultMatcher.evaluable("snake_case name") == "__pest_evaluable_snake__case_name")
    }
}

@Suite struct PHPUnitResultsTests {
    @Test func finalStatusesCombineJUnitAndTeamCity() throws {
        let (r, plain) = try results("phpunit-11.5", catalog: phpunitCatalog())
        #expect(plain.isEmpty)
        #expect(r.hasJUnit)
        #expect(r.expectedCount == 10)
        let s = r.statusByTest
        let c = "tests/Unit/CasesTest.php::Tests\\Unit\\CasesTest::"
        #expect(s[c + "test_skipped"] == .skipped)
        #expect(s[c + "test_incomplete"] == .incomplete)
        #expect(s[c + "test_risky"] == .risky)
        #expect(s[c + "test_error"] == .error)
        #expect(s[c + "test_arrays"] == .failed)
        #expect(s[c + "test_even"] == .failed)   // "three" fails, "two" passes
        #expect(s["tests/Unit/MathTest.php::Tests\\Unit\\MathTest::test_addition"] == .passed)
        #expect(r.outcomes.count == 10)
        #expect(r.outcomes.allSatisfy { $0.isDiscovered })
        #expect(r.count(.passed) == 3 && r.count(.failed) == 3 && r.count(.error) == 1)
    }

    @Test func failureDetails() throws {
        let (r, _) = try results("phpunit-11.5", catalog: phpunitCatalog())
        let arrays = try #require(r.outcomes.first { $0.name == "test_arrays" })
        #expect(arrays.message?.hasPrefix("Failed asserting that two arrays are equal") == true)
        #expect(arrays.expected?.contains("1 => 3") == true)
        #expect(arrays.actual?.contains("1 => 4") == true)
        #expect(arrays.line == 11)
        #expect(arrays.assertions == 1)
        #expect(arrays.failureType == "PHPUnit\\Framework\\ExpectationFailedException")
        let error = try #require(r.outcomes.first { $0.name == "test_error" })
        #expect(error.message == "RuntimeException: boom")
        #expect(error.failureType == "RuntimeException")
        let even = r.outcomes.filter { $0.testId.hasSuffix("test_even") }
        #expect(even.map(\.dataset) == ["\"two\"", "\"three\""])
        #expect(even.map(\.status) == [.passed, .failed])
        #expect(r.outcomes.first { $0.name == "test_skipped" }?.message == "needs redis")
    }

    @Test func liveOnlyWhenTheRunIsCutShort() throws {
        // Stop after the first failure is reported: no JUnit, the running test becomes cancelled.
        let lines = try output("phpunit-11.5", "stderr.txt").components(separatedBy: "\n")
        let cut = try #require(lines.firstIndex { $0.contains("testStarted name='test_error'") }) + 1
        var (r, _) = try results("phpunit-11.5", catalog: phpunitCatalog(), junit: false, cutAfterLine: cut)
        #expect(!r.hasJUnit)
        let c = "tests/Unit/CasesTest.php::Tests\\Unit\\CasesTest::"
        #expect(r.statusByTest[c + "test_risky"] == .risky)
        #expect(r.statusByTest[c + "test_incomplete"] == .incomplete)
        #expect(r.statusByTest[c + "test_error"] == .running)
        r.finishUnfinished(as: .cancelled)
        #expect(r.statusByTest[c + "test_error"] == .cancelled)
    }
}

@Suite struct PestResultsTests {
    @Test func liveEventsMatchDiscoveredTests() throws {
        let (r, _) = try results("pest-5.3", catalog: pestCatalog(), junit: false)
        let s = r.statusByTest
        #expect(s["tests/Feature/UserTest.php::adds numbers"] == .passed)
        #expect(s["tests/Feature/UserTest.php::adds numbers twice"] == .failed)
        #expect(s["tests/Feature/UserTest.php::profile → it shows the profile"] == .passed)
        #expect(s["tests/Feature/UserTest.php::it uses a dataset"] == .passed)
        #expect(s["tests/Feature/CasesTest.php::it is a todo"] == .incomplete)
        #expect(s["tests/Feature/CasesTest.php::it is skipped"] == .skipped)
        #expect(s["tests/Feature/CasesTest.php::it throws"] == .error)
        #expect(r.outcomes.allSatisfy { $0.isDiscovered }, "unmatched: \(r.outcomes.filter { !$0.isDiscovered }.map(\.testId))")
    }

    @Test func finalResults() throws {
        let (r, _) = try results("pest-5.3", catalog: pestCatalog())
        let s = r.statusByTest
        #expect(s.count == 10)
        #expect(s["tests/Feature/CasesTest.php::it checks evens"] == .failed)
        #expect(s["tests/Feature/CasesTest.php::it compares strings"] == .failed)
        #expect(s["tests/Feature/CasesTest.php::it is a todo"] == .incomplete)  // JUnit says skipped; TeamCity knows better
        let strings = try #require(r.outcomes.first { $0.testId.hasSuffix("it compares strings") })
        #expect(strings.expected == "'hello there'")
        #expect(strings.actual == "'hello world'")
        #expect(strings.line == 5)
        #expect(strings.file == "tests/Feature/CasesTest.php")
        #expect(r.outcomes.count == 12)   // 2 + 2 dataset cases
        #expect(r.outcomes.allSatisfy { $0.isDiscovered })
    }
}
