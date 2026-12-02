import Foundation

/// Result of scanning a project folder. Produced only by reading files: no project code,
/// script or tool is executed.
public struct DiscoveryReport: Sendable, Equatable {
    public var root: String
    public var scannedAt: Date

    public var isLaravel: Bool
    public var php: PHPInfo?
    public var node: NodeInfo?
    public var frameworks: [DetectedFramework]
    public var phpunit: PHPUnitConfig?
    /// Present when phpunit.xml exists but cannot be parsed.
    public var phpunitError: String?
    /// Subfolders of `tests/` (Unit, Feature, Browser…).
    public var testDirectories: [String]
    public var environment: EnvironmentInfo
    public var testDatabase: TestDatabase?
    public var docker: DockerInfo
    public var ci: [CIConfig]
    public var issues: [DiscoveryIssue]

    public func framework(_ kind: FrameworkKind) -> DetectedFramework? { frameworks.first { $0.kind == kind } }
    public var testingFrameworks: [DetectedFramework] { frameworks.filter { $0.kind.category != .codeQuality } }
    public var qualityTools: [DetectedFramework] { frameworks.filter { $0.kind.category == .codeQuality } }
}

public struct PHPInfo: Sendable, Equatable {
    /// `require.php` in composer.json, e.g. "^8.3".
    public var constraint: String?
    /// `config.platform.php`, when the project pins it.
    public var platform: String?
    public var laravelVersion: String?
    public var hasLock: Bool
    /// `vendor/autoload.php` exists.
    public var vendorInstalled: Bool
}

public struct NodeInfo: Sendable, Equatable {
    public enum PackageManager: String, Sendable, CaseIterable {
        case npm, pnpm, yarn, bun

        public var installCommand: String {
            switch self {
            case .npm: "npm install"
            case .pnpm: "pnpm install"
            case .yarn: "yarn install"
            case .bun: "bun install"
            }
        }
    }

    public var packageManager: PackageManager
    /// Lock files found (more than one is a problem).
    public var lockFiles: [String]
    public var engine: String?
    /// From `.nvmrc` or `.node-version`.
    public var pinnedVersion: String?
    public var modulesInstalled: Bool
}

public struct EnvironmentInfo: Sendable, Equatable {
    /// `.env*` files at the root (names only).
    public var envFiles: [String]
    /// `APP_URL` from `.env` (not a secret): the default address of the app for E2E tests.
    public var appURL: String? = nil
    public var hasEnv: Bool { envFiles.contains(".env") }
    public var hasEnvTesting: Bool { envFiles.contains(".env.testing") }
}

/// Database the tests would use, resolved like Laravel does:
/// phpunit.xml `<env>`/`<server>` → `.env.testing` (when APP_ENV is "testing") → `.env`.
public struct TestDatabase: Sendable, Equatable {
    public struct Value: Sendable, Equatable {
        public var value: String
        /// "phpunit.xml", ".env.testing", ".env" or "Laravel default".
        public var source: String
    }

    public var connection: Value?
    public var database: Value?
    public var host: Value?
    public var port: Value?
    public struct Development: Sendable, Equatable {
        public var connection: String?
        public var database: String?
        public var host: String?
    }

    /// Values the development environment uses (`.env`), for comparison.
    public var development = Development()

    public var isInMemorySQLite: Bool {
        connection?.value == "sqlite" && database?.value == ":memory:"
    }

    /// Same connection, database and host as `.env`: tests would write to the dev database.
    public var sharesDevelopmentDatabase: Bool {
        guard let db = database?.value, !isInMemorySQLite, let devDB = development.database else { return false }
        let sameConnection = connection?.value == development.connection
        let sameHost = (host?.value ?? "") == (development.host ?? "")
        return sameConnection && db == devDB && sameHost
    }
}

public struct DockerInfo: Sendable, Equatable {
    public var composeFiles: [String]
    public var services: [String]
    public var hasDockerfile: Bool
    /// laravel/sail is required and `vendor/bin/sail` exists.
    public var sailInstalled: Bool
    public var sailDeclared: Bool
}

public struct CIConfig: Sendable, Equatable, Hashable {
    public enum Provider: String, Sendable { case githubActions = "GitHub Actions", gitlab = "GitLab CI", jenkins = "Jenkins", bitbucket = "Bitbucket Pipelines", azure = "Azure DevOps" }
    public var provider: Provider
    public var path: String
}

/// A configuration problem with a suggested fix. `command` is shown for copying; TestDeck
/// never runs it on its own.
public struct DiscoveryIssue: Sendable, Equatable, Identifiable {
    public enum Severity: Int, Sendable, Comparable {
        case info, warning, error
        public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    }

    /// Stable code, e.g. "vendor-missing".
    public var id: String
    public var severity: Severity
    public var title: String
    public var detail: String
    public var suggestion: String?
    public var command: String?
}
