import Foundation

/// Turns a `DiscoveryReport` into configuration problems with suggested fixes.
/// Commands are suggestions to copy; TestDeck does not run them.
enum DiscoveryRules {
    static func evaluate(_ r: DiscoveryReport, root: URL) -> [DiscoveryIssue] {
        var issues: [DiscoveryIssue] = []
        func add(_ id: String, _ severity: DiscoveryIssue.Severity, _ title: String, _ detail: String,
                 suggestion: String? = nil, command: String? = nil) {
            issues.append(DiscoveryIssue(id: id, severity: severity, title: title, detail: detail, suggestion: suggestion, command: command))
        }
        func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path) }

        if r.php == nil && r.node == nil {
            add("no-manifest", .info, "No PHP or JavaScript project found",
                "There is no composer.json or package.json in this folder.",
                suggestion: "Make sure you added the project's root folder.")
        }

        // MARK: Dependencies
        if let php = r.php {
            if !php.hasLock {
                add("composer-lock-missing", .warning, "composer.lock is missing",
                    "Without a lock file, installed versions can differ between machines and TestDeck cannot read the exact framework versions.",
                    suggestion: "Install dependencies to create composer.lock.", command: "composer install")
            }
            if !php.vendorInstalled {
                add("vendor-missing", .error, "PHP dependencies are not installed",
                    "vendor/autoload.php does not exist, so no PHP test can run.",
                    suggestion: "Install the dependencies.", command: "composer install")
            }
        }
        if let node = r.node {
            if node.lockFiles.count > 1 {
                add("multiple-lockfiles", .warning, "More than one JavaScript lock file",
                    "Found \(node.lockFiles.joined(separator: ", ")). Different package managers may install different versions.",
                    suggestion: "Keep only the lock file of \(node.packageManager.rawValue).")
            }
            let jsTools = r.frameworks.filter { $0.kind.ecosystem == .javascript }
            if !node.modulesInstalled && !jsTools.isEmpty {
                add("node-modules-missing", .warning, "JavaScript dependencies are not installed",
                    "node_modules does not exist: \(jsTools.map(\.kind.displayName).joined(separator: ", ")) cannot run.",
                    suggestion: "Install the dependencies.", command: node.packageManager.installCommand)
            }
        }

        // MARK: Frameworks
        let hasPHPTests = r.framework(.phpunit) != nil || r.framework(.pest) != nil
        if r.php != nil && !hasPHPTests {
            add("no-php-test-framework", .warning, "No PHP test framework installed",
                "Neither PHPUnit nor Pest is required in composer.json.",
                suggestion: r.isLaravel ? "Install Pest (recommended for Laravel) or PHPUnit." : "Install PHPUnit or Pest.",
                command: r.isLaravel ? "composer require pestphp/pest --dev --with-all-dependencies" : "composer require --dev phpunit/phpunit")
        }
        for f in r.frameworks {
            if f.kind.ecosystem == .php, r.php?.vendorInstalled == true, f.binary != nil, !f.binaryPresent {
                add("binary-missing-\(f.kind.rawValue)", .error, "\(f.kind.displayName) is not installed",
                    "\(f.package) is required but \(f.binary ?? "") does not exist. Dependencies may be out of date.",
                    suggestion: "Update the installed dependencies.", command: "composer install")
            }
            if f.kind.ecosystem == .javascript, r.node?.modulesInstalled == true, f.installedVersion == nil {
                add("package-missing-\(f.kind.rawValue)", .warning, "\(f.kind.displayName) is not installed",
                    "\(f.package) is in package.json but not in node_modules.",
                    suggestion: "Install the dependencies.", command: r.node?.packageManager.installCommand)
            }
        }
        if let pest = r.framework(.pest)?.version, let phpunit = r.framework(.phpunit)?.version {
            // Pest 2 runs on PHPUnit 10, Pest 3 on 11, Pest 4 on 12.
            let expected = pest.major + 8
            if pest.major >= 2, phpunit.major != expected {
                add("pest-phpunit-mismatch", .error, "Pest and PHPUnit versions do not match",
                    "Pest \(pest) requires PHPUnit \(expected).x, but PHPUnit \(phpunit) is installed.",
                    suggestion: "Let Composer align them.", command: "composer update pestphp/pest phpunit/phpunit --with-all-dependencies")
            }
        }
        if r.framework(.pest) != nil, !exists("tests/Pest.php") {
            add("pest-file-missing", .info, "tests/Pest.php is missing",
                "Pest is installed but not initialized: shared setup (uses(), RefreshDatabase…) usually lives in tests/Pest.php.",
                suggestion: "Initialize Pest.", command: "./vendor/bin/pest --init")
        }

        // MARK: phpunit.xml
        if hasPHPTests {
            if let error = r.phpunitError {
                add("phpunit-config-invalid", .error, "phpunit.xml cannot be read", error,
                    suggestion: "Fix the XML: PHPUnit will fail with the same error.")
            } else if let config = r.phpunit {
                if config.suites.isEmpty {
                    add("phpunit-no-suites", .warning, "No test suites in \(config.file)",
                        "<testsuites> is empty, so PHPUnit does not know which tests to run.",
                        suggestion: "Add a <testsuite> with the tests directory.")
                }
                if config.sourceIncludes.isEmpty {
                    add("phpunit-no-source", .info, "Code coverage has nothing to measure",
                        "\(config.file) has no <source><include> section, so coverage reports stay empty.",
                        suggestion: "Add the folders of your code, e.g. <source><include><directory>app</directory></include></source>.")
                }
                for suite in config.suites {
                    let missing = suite.directories.filter { !exists($0) }
                    if !missing.isEmpty {
                        add("suite-dir-missing-\(suite.name)", .warning, "Test suite “\(suite.name)” points to a missing folder",
                            "\(missing.joined(separator: ", ")) does not exist.",
                            suggestion: "Fix the <directory> in \(config.file) or create the folder.")
                    }
                }
            } else {
                add("phpunit-config-missing", .warning, "phpunit.xml is missing",
                    "PHPUnit and Pest read suites, bootstrap and environment variables from phpunit.xml.",
                    suggestion: r.framework(.pest) != nil ? "Initialize Pest to create it." : "Create phpunit.xml.",
                    command: r.framework(.pest) != nil ? "./vendor/bin/pest --init" : "./vendor/bin/phpunit --generate-configuration")
            }
            if r.testDirectories.isEmpty && !exists("tests") {
                add("tests-dir-missing", .warning, "No tests folder",
                    "The tests/ folder does not exist.", suggestion: "Create tests/Unit and tests/Feature.")
            }
        }

        // MARK: Laravel environment and database
        if r.isLaravel {
            if !r.environment.hasEnv && exists(".env.example") {
                add("env-missing", .info, ".env is missing",
                    "Only .env.example exists. Laravel reads .env when there is no .env.testing.",
                    suggestion: "Create .env from the example.", command: "cp .env.example .env")
            }
            if let db = r.testDatabase {
                let dbName = db.database?.value ?? "?"
                if db.sharesDevelopmentDatabase {
                    add("test-db-shared", .error, "Tests would use the development database",
                        "Test database “\(dbName)” (\(db.connection?.value ?? "?")\(db.host.map { " on \($0.value)" } ?? "")) is the same as in .env. Tests using RefreshDatabase or DatabaseMigrations would erase its data.",
                        suggestion: "Set a dedicated database in .env.testing or phpunit.xml (e.g. DB_DATABASE=testing), or use SQLite in memory.")
                } else if db.database?.source == ".env" {
                    // Only the database *name* matters here: inheriting the connection type is normal.
                    add("test-db-from-env", .warning, "Test database name comes from .env",
                        "There is no .env.testing and phpunit.xml does not set DB_DATABASE, so tests use “\(dbName)” from your development .env\(db.host?.source == db.database?.source ? "" : " (on a different host, \(db.host?.value ?? "default"))"). If both environments ever point to the same server, tests would change development data.",
                        suggestion: "Set DB_DATABASE in phpunit.xml or .env.testing (e.g. \(dbName)_testing).")
                }
            }
        }

        return issues.sorted { $0.severity > $1.severity }
    }
}
