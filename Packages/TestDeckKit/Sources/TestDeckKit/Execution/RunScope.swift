import Foundation

/// What to run. Built from the Test Explorer selection.
public enum RunScope: Sendable, Hashable, Codable {
    case all
    case suite(String)
    /// A folder or a file, relative to the project root.
    case path(String)
    /// Tests in a group (`#[Group]`, `@group`, Pest `->group()`).
    case group(String)
    case tests([DiscoveredTest])

    public var title: String {
        switch self {
        case .all: "All tests"
        case .suite(let name): "Suite \(name)"
        case .path(let path): path
        case .group(let name): "Group \(name)"
        case .tests(let tests): tests.count == 1 ? tests[0].name : "\(tests.count) tests"
        }
    }
}

/// Command-line arguments for PHPUnit / Pest (same CLI: Pest is built on PHPUnit).
public enum PHPRunArguments {
    /// Structured reports on stderr: TeamCity events while tests run, JUnit XML at the end.
    /// stdout keeps the framework's normal output for the console. Works the same in Docker
    /// (no files written in the project). Verified with PHPUnit 11.5 and Pest 5.3.
    public static let reporting = ["--log-teamcity", "php://stderr", "--log-junit", "php://stderr"]

    /// Clover coverage on stderr too, after the JUnit report (verified with PHPUnit 11.5 + Xdebug).
    /// Needs a coverage driver (Xdebug with XDEBUG_MODE=coverage, or PCOV) and a <source>.
    public static let coverage = ["--coverage-clover", "php://stderr"]

    /// Arguments that select `scope`. Paths stay relative: the process runs in the project root
    /// (local) or in the mapped container path, so they resolve in both.
    ///
    /// Filters are always a delimited, escaped regex: PHPUnit does *not* escape an undelimited
    /// filter (it only wraps it in /…/), so backslashes in "Tests\Unit\FooTest::bar" would be
    /// read as regex escapes and match nothing. Each name must end there or continue only with a
    /// data set suffix — PHPUnit " with data set …" / "#…", Pest " with (…)" — so
    /// "adds numbers" does not also run "adds numbers twice" (verified on PHPUnit 11, Pest 5).
    public static func arguments(for scope: RunScope, runner: FrameworkKind) -> [String] {
        switch scope {
        case .all:
            return []
        case .suite(let name):
            return ["--testsuite", name]
        case .path(let path):
            return [path]
        case .group(let name):
            return ["--group", name]
        case .tests(let tests):
            guard !tests.isEmpty else { return [] }
            let files = Set(tests.map(\.file))
            return ["--filter", filterPattern(tests)] + (files.count == 1 ? [files.first!] : [])
        }
    }

    static func filterPattern(_ tests: [DiscoveredTest]) -> String {
        let names = Array(Set(tests.map { pregQuote(filterName($0)) })).sorted()
        return "/(?:" + names.joined(separator: "|") + ")(?:$|#| with data set | with \\()/"
    }

    /// What PHPUnit / Pest compare the filter with.
    static func filterName(_ test: DiscoveredTest) -> String {
        switch test.style {
        case .phpunitMethod:
            // "Tests\Unit\MathTest::test_addition" (data sets add " with data set …")
            return "\(test.className ?? "")::\(test.name)"
        case .pestFunction, .cypress, .jsUnit, .playwright:
            return test.name
        }
    }

    /// PHP's preg_quote with "/" as delimiter.
    static func pregQuote(_ s: String) -> String {
        let special = Set(#".\+*?[^]$(){}=!<>|:-#/"#)
        return s.map { special.contains($0) ? "\\\($0)" : String($0) }.joined()
    }
}
