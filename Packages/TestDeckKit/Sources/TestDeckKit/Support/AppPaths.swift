import Foundation

/// Locations of TestDeck's own data. Nothing is ever written inside a user's project
/// unless the user confirms it (see DEVELOPMENT_GUIDELINES.md).
public struct AppPaths: Sendable {
    /// `~/Library/Application Support/TestDeck`
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    /// The real location for the app.
    public static var standard: AppPaths {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return AppPaths(root: base.appendingPathComponent("TestDeck", isDirectory: true))
    }

    /// SQLite database (GRDB, step 4).
    public var database: URL { root.appendingPathComponent("testdeck.sqlite") }

    /// Raw output and artifacts of each run: `Runs/<runId>/`.
    public var runs: URL { root.appendingPathComponent("Runs", isDirectory: true) }

    /// Copies of project files changed by the Configuration Wizard.
    public var backups: URL { root.appendingPathComponent("Backups", isDirectory: true) }

    public func runDirectory(_ id: UUID) -> URL {
        runs.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    /// Creates the folders if needed.
    public func prepare() throws {
        try FileManager.default.createDirectory(at: runs, withIntermediateDirectories: true)
    }
}
