import Foundation

/// A test found by static discovery. Its `id` is the stable identity of the test, kept
/// across runs and independent of results (see FRAMEWORK_DRIVERS.md §5).
public struct DiscoveredTest: Sendable, Hashable, Identifiable, Codable {
    public enum Style: String, Sendable, Codable {
        /// `public function test…()` / `#[Test]` in a TestCase class (PHPUnit, also run by Pest).
        case phpunitMethod
        /// `test()` / `it()` / `arch()` call in a Pest file.
        case pestFunction
        /// `it()` / `specify()` in a Cypress spec (browser test, run by Cypress, not PHP).
        case cypress
        /// `it()` / `test()` in a Vitest or Jest test file (JavaScript unit test, run by Node).
        case jsUnit
        /// `test()` in a Playwright test file (browser test, run by Playwright).
        case playwright
    }

    /// `<file>::<Class>::<method>` or `<file>::<describe> → <name>`.
    public var id: String
    /// Display name: method name, or Pest description ("it adds numbers").
    public var name: String
    public var style: Style
    /// Path relative to the project root.
    public var file: String
    public var line: Int
    /// Fully qualified class (PHPUnit style).
    public var className: String?
    /// Enclosing `describe()` blocks (Pest).
    public var describePath: [String]
    public var groups: [String]
    /// Has a data provider / `->with()` dataset: one result per data set when run.
    public var hasDataset: Bool
    /// Marked `->skip()` / `->todo()` / `#[Skip…]` in the source.
    public var isSkippedInSource: Bool
    public var isTodo: Bool

    public init(name: String, style: Style, file: String, line: Int, className: String? = nil,
                describePath: [String] = [], groups: [String] = [], hasDataset: Bool = false,
                isSkippedInSource: Bool = false, isTodo: Bool = false) {
        self.name = name
        self.style = style
        self.file = file
        self.line = line
        self.className = className
        self.describePath = describePath
        self.groups = groups
        self.hasDataset = hasDataset
        self.isSkippedInSource = isSkippedInSource
        self.isTodo = isTodo
        switch style {
        case .phpunitMethod:
            id = "\(file)::\(className ?? "")::\(name)"
        case .pestFunction:
            id = "\(file)::\((describePath + [name]).joined(separator: " → "))"
        case .cypress, .jsUnit, .playwright:
            // Same identity as `CypressTest.id`, so Cypress results map onto the tree.
            id = "\(file)::\((describePath + [name]).joined(separator: " > "))"
        }
    }
}
