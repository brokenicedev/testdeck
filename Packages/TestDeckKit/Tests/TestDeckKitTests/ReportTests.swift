import Foundation
import Testing
@testable import TestDeckKit

@Suite struct ReportTests {
    private func outcome(_ cls: String, _ name: String, _ status: TestStatus, ms: Double? = 10, message: String? = nil,
                         dataset: String? = nil) -> TestOutcome {
        TestOutcome(testId: "tests/\(cls).php::Tests\\\(cls)::\(name)", isDiscovered: true, name: name, dataset: dataset,
                    className: "Tests\\\(cls)", file: "tests/\(cls).php", line: 12, status: status, durationMs: ms, assertions: 1,
                    message: message, details: message.map { "\($0)\n\ntests/\(cls).php:12" }, expected: nil, actual: nil, failureType: nil)
    }

    private func report(_ outcomes: [TestOutcome], status: RunRecord.Status = .failed, at date: Date = Date(timeIntervalSince1970: 1_800_000_000),
                        command: String = "php vendor/bin/phpunit") -> RunReport {
        let run = RunRecord(id: UUID().uuidString, projectId: 1, profileId: nil, profileName: "Local PHP", scope: .all, status: status,
                            startedAt: date, finishedAt: nil, durationMs: 1234, command: command, outcomes: [])
        return RunReport(project: "Shop", run: run, outcomes: outcomes, framework: "PHPUnit", lineCoverage: 0.8123,
                         generatedAt: Date(timeIntervalSince1970: 1_800_000_100))
    }

    @Test func redactsSecretsInCommands() {
        #expect(ReportRedaction.command("docker compose exec -e DB_PASSWORD=hunter2 -e APP_ENV=testing app php artisan test")
                == "docker compose exec -e DB_PASSWORD=•••••• -e APP_ENV=testing app php artisan test")
        #expect(ReportRedaction.command("API_TOKEN='a b' STRIPE_SECRET=\"x\" php x") == "API_TOKEN=•••••• STRIPE_SECRET=•••••• php x")
        #expect(ReportRedaction.command("php vendor/bin/phpunit --filter=AuthKeyTest") == "php vendor/bin/phpunit --filter=AuthKeyTest")
    }

    @Test func formatsOfARun() throws {
        let r = report([outcome("CartTest", "test_total", .passed),
                        outcome("CartTest", "test_discount", .failed, message: "Failed asserting that 90 is identical to 91."),
                        outcome("MathTest", "test_even", .passed, dataset: "\"two\""),
                        outcome("MathTest", "test_skip", .skipped, ms: nil)],
                       command: "DB_PASSWORD=secret php vendor/bin/phpunit")
        #expect(r.total == 4 && r.passed == 2 && r.failed == 1 && r.skipped == 1)
        #expect(r.command == "DB_PASSWORD=•••••• php vendor/bin/phpunit")

        let md = ReportRenderer.render(r, as: .markdown)
        #expect(md.contains("# Shop — PHPUnit run: Failed"))
        #expect(md.contains("### ❌ Tests\\CartTest › test_discount"))
        #expect(md.contains("| Line coverage | 81.2% |"))
        #expect(md.contains("test_even with data set \"two\""))
        #expect(!md.contains("secret"))
        #expect(!md.contains("with data set \"two\" with data set"))

        let html = ReportRenderer.render(r, as: .html)
        #expect(html.hasPrefix("<!doctype html>") && html.contains("Failed asserting that 90 is identical to 91."))
        #expect(html.contains("with data set &quot;two&quot;"))
        // Message and stack both in the failure box.
        #expect(html.contains("Failed asserting that 90 is identical to 91.\n\ntests/CartTest.php:12"))
        // PHPUnit names that already carry the data set are kept as they are.
        var named = outcome("MathTest", "test_odd with data set #1", .passed, dataset: "#1")
        named.name = "test_odd with data set #1"
        #expect(report([named]).entries[0].name == "test_odd with data set #1")

        let json = ReportRenderer.render(r, as: .json)
        let back = try JSONDecoder.iso8601.decode(RunReport.self, from: Data(json.utf8))
        #expect(back == r)

        let csv = ReportRenderer.render(r, as: .csv)
        let lines = csv.components(separatedBy: "\r\n")
        #expect(lines[0] == "status,group,test,file,line,duration_ms,message")
        #expect(lines[2] == "failed,Tests\\CartTest,test_discount,tests/CartTest.php,12,10.0,Failed asserting that 90 is identical to 91.")
        #expect(lines[3].contains("\"test_even with data set \"\"two\"\"\""))

        let junit = ReportRenderer.render(r, as: .junit)
        let doc = try XMLDocument(xmlString: junit, options: [])
        #expect(doc.rootElement()?.attribute(forName: "tests")?.stringValue == "4")
        #expect(try doc.nodes(forXPath: "//testsuite").count == 2)
        #expect(try doc.nodes(forXPath: "//testcase/failure").count == 1)
        #expect(try doc.nodes(forXPath: "//testcase/skipped").count == 1)
        #expect(ReportRenderer.fileName(r).hasPrefix("Shop-") && ReportRenderer.fileName(r).hasSuffix("-failed"))
    }

    @Test func escapingEdgeCases() throws {
        #expect(ReportRenderer.csvField("=HYPERLINK(\"x\")") == "\"'=HYPERLINK(\"\"x\"\")\"")
        #expect(ReportRenderer.csvField("a,b") == "\"a,b\"")
        #expect(ReportRenderer.xml("a\u{1B}[31m<b>&") == "a[31m&lt;b&gt;&amp;")
        let r = report([outcome("A", "test_<script>", .failed, message: "bad \u{0}byte & <tag>")])
        #expect(!ReportRenderer.render(r, as: .html).contains("<script>"))
        _ = try XMLDocument(xmlString: ReportRenderer.render(r, as: .junit), options: [])   // still valid XML
        #expect(ReportRenderer.render(r, as: .markdown).contains("test_<script>") == true)    // Markdown stays readable
    }

    @Test func comparison() {
        let base = report([outcome("A", "stays_green", .passed, ms: 100), outcome("A", "breaks", .passed),
                           outcome("A", "gets_fixed", .failed, message: "x"), outcome("A", "still_red", .error, message: "y"),
                           outcome("A", "removed", .passed), outcome("A", "slows", .passed, ms: 200)])
        let head = report([outcome("A", "stays_green", .passed, ms: 110), outcome("A", "breaks", .failed, message: "boom"),
                           outcome("A", "gets_fixed", .passed), outcome("A", "still_red", .failed, message: "y"),
                           outcome("A", "added", .passed), outcome("A", "slows", .passed, ms: 900)], at: Date(timeIntervalSince1970: 1_800_100_000))
        let c = RunComparison(base: base, head: head)
        #expect(c.newFailures.map(\.name) == ["breaks"] && c.newFailures[0].message == "boom")
        #expect(c.fixed.map(\.name) == ["gets_fixed"])
        #expect(c.stillFailing.map(\.name) == ["still_red"])
        #expect(c.added.map(\.name) == ["added"] && c.removed.map(\.name) == ["removed"])
        #expect(c.slower.map(\.name) == ["slows"] && c.faster.isEmpty)
        let md = ReportRenderer.render(c, as: .markdown)
        #expect(md.contains("## New failures (1)") && md.contains("passed → failed") && md.contains("200 ms → 900 ms"))
        let csv = ReportRenderer.render(c, as: .csv)
        #expect(csv.contains("new failure,Tests\\A,breaks,tests/A.php,passed,failed,10.0,10.0,boom"))
        #expect(ReportRenderer.render(c, as: .html).contains("New failures (1)"))
        #expect(ReportRenderer.fileName(c).contains("-compare-"))
    }

    @Test func javaScriptRuns() {
        let run = E2ERun(id: "J", projectId: 1, framework: "playwright", scopeTitle: "All Playwright tests", specs: nil,
                         startedAt: Date(), durationMs: 4000, status: .failed, command: "playwright test",
                         outcomes: [CypressOutcome(id: "a.spec.ts::t", file: "a.spec.ts", fullTitle: "shop t", status: .failed, message: "m"),
                                    CypressOutcome(id: "a.spec.ts::u", file: "a.spec.ts", fullTitle: "shop u", status: .pending)])
        let r = RunReport(project: "Shop", run: run)
        #expect(r.framework == "Playwright" && r.failed == 1 && r.skipped == 1 && r.entries[0].group == "a.spec.ts")
    }
}

extension JSONDecoder {
    static var iso8601: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
