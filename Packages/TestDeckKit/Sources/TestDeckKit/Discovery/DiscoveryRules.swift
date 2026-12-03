import DeckLocalization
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
            add("no-manifest", .info, tr("No PHP or JavaScript project found"),
                tr("There is no composer.json or package.json in this folder."),
                suggestion: tr("Make sure you added the project's root folder."))
        }

        // MARK: Dependencies
        if let php = r.php {
            if !php.hasLock {
                add("composer-lock-missing", .warning, tr("composer.lock is missing"),
                    tr("Without a lock file, installed versions can differ between machines and TestDeck cannot read the exact framework versions."),
                    suggestion: tr("Install dependencies to create composer.lock."), command: "composer install")
            }
            if !php.vendorInstalled {
                add("vendor-missing", .error, tr("PHP dependencies are not installed"),
                    tr("vendor/autoload.php does not exist, so no PHP test can run."),
                    suggestion: tr("Install the dependencies."), command: "composer install")
            }
        }
        if let node = r.node {
            if node.lockFiles.count > 1 {
                add("multiple-lockfiles", .warning, tr("More than one JavaScript lock file"),
                    tr("Found {1}. Different package managers may install different versions.", "\(node.lockFiles.joined(separator: ", "))"),
                    suggestion: tr("Keep only the lock file of {1}.", "\(node.packageManager.rawValue)"))
            }
            let jsTools = r.frameworks.filter { $0.kind.ecosystem == .javascript }
            if !node.modulesInstalled && !jsTools.isEmpty {
                add("node-modules-missing", .warning, tr("JavaScript dependencies are not installed"),
                    tr("node_modules does not exist: {1} cannot run.", "\(jsTools.map(\.kind.displayName).joined(separator: ", "))"),
                    suggestion: tr("Install the dependencies."), command: node.packageManager.installCommand)
            }
        }

        // MARK: Frameworks
        let hasPHPTests = r.framework(.phpunit) != nil || r.framework(.pest) != nil
        if r.php != nil && !hasPHPTests {
            add("no-php-test-framework", .warning, tr("No PHP test framework installed"),
                tr("Neither PHPUnit nor Pest is required in composer.json."),
                suggestion: r.isLaravel ? tr("Install Pest (recommended for Laravel) or PHPUnit.") : tr("Install PHPUnit or Pest."),
                command: r.isLaravel ? "composer require pestphp/pest --dev --with-all-dependencies" : "composer require --dev phpunit/phpunit")
        }
        for f in r.frameworks {
            if f.kind.ecosystem == .php, r.php?.vendorInstalled == true, f.binary != nil, !f.binaryPresent {
                add("binary-missing-\(f.kind.rawValue)", .error, tr("{1} is not installed", "\(f.kind.displayName)"),
                    tr("{1} is required but {2} does not exist. Dependencies may be out of date.", "\(f.package)", "\(f.binary ?? "")"),
                    suggestion: tr("Update the installed dependencies."), command: "composer install")
            }
            if f.kind.ecosystem == .javascript, r.node?.modulesInstalled == true, f.installedVersion == nil {
                add("package-missing-\(f.kind.rawValue)", .warning, tr("{1} is not installed", "\(f.kind.displayName)"),
                    tr("{1} is in package.json but not in node_modules.", "\(f.package)"),
                    suggestion: tr("Install the dependencies."), command: r.node?.packageManager.installCommand)
            }
        }
        if let pest = r.framework(.pest)?.version, let phpunit = r.framework(.phpunit)?.version {
            // Pest 2 runs on PHPUnit 10, Pest 3 on 11, Pest 4 on 12.
            let expected = pest.major + 8
            if pest.major >= 2, phpunit.major != expected {
                add("pest-phpunit-mismatch", .error, tr("Pest and PHPUnit versions do not match"),
                    tr("Pest {1} requires PHPUnit {2}.x, but PHPUnit {3} is installed.", "\(pest)", "\(expected)", "\(phpunit)"),
                    suggestion: tr("Let Composer align them."), command: "composer update pestphp/pest phpunit/phpunit --with-all-dependencies")
            }
        }
        if r.framework(.pest) != nil, !exists("tests/Pest.php") {
            add("pest-file-missing", .info, tr("tests/Pest.php is missing"),
                tr("Pest is installed but not initialized: shared setup (uses(), RefreshDatabase…) usually lives in tests/Pest.php."),
                suggestion: tr("Initialize Pest."), command: "./vendor/bin/pest --init")
        }

        // MARK: phpunit.xml
        if hasPHPTests {
            if let error = r.phpunitError {
                add("phpunit-config-invalid", .error, tr("phpunit.xml cannot be read"), error,
                    suggestion: tr("Fix the XML: PHPUnit will fail with the same error."))
            } else if let config = r.phpunit {
                if config.suites.isEmpty {
                    add("phpunit-no-suites", .warning, tr("No test suites in {1}", "\(config.file)"),
                        "<testsuites> is empty, so PHPUnit does not know which tests to run.",
                        suggestion: tr("Add a <testsuite> with the tests directory."))
                }
                if config.sourceIncludes.isEmpty {
                    add("phpunit-no-source", .info, tr("Code coverage has nothing to measure"),
                        tr("{1} has no <source><include> section, so coverage reports stay empty.", "\(config.file)"),
                        suggestion: tr("Add the folders of your code, e.g. <source><include><directory>app</directory></include></source>."))
                }
                for suite in config.suites {
                    let missing = suite.directories.filter { !exists($0) }
                    if !missing.isEmpty {
                        add("suite-dir-missing-\(suite.name)", .warning, tr("Test suite “{1}” points to a missing folder", "\(suite.name)"),
                            tr("{1} does not exist.", "\(missing.joined(separator: ", "))"),
                            suggestion: tr("Fix the <directory> in {1} or create the folder.", "\(config.file)"))
                    }
                }
            } else {
                add("phpunit-config-missing", .warning, tr("phpunit.xml is missing"),
                    tr("PHPUnit and Pest read suites, bootstrap and environment variables from phpunit.xml."),
                    suggestion: r.framework(.pest) != nil ? tr("Initialize Pest to create it.") : tr("Create phpunit.xml."),
                    command: r.framework(.pest) != nil ? "./vendor/bin/pest --init" : "./vendor/bin/phpunit --generate-configuration")
            }
            if r.testDirectories.isEmpty && !exists("tests") {
                add("tests-dir-missing", .warning, tr("No tests folder"),
                    tr("The tests/ folder does not exist."), suggestion: tr("Create tests/Unit and tests/Feature."))
            }
        }

        // MARK: Laravel environment and database
        if r.isLaravel {
            if !r.environment.hasEnv && exists(".env.example") {
                add("env-missing", .info, ".env is missing",
                    tr("Only .env.example exists. Laravel reads .env when there is no .env.testing."),
                    suggestion: tr("Create .env from the example."), command: "cp .env.example .env")
            }
            if let db = r.testDatabase {
                let dbName = db.database?.value ?? "?"
                if db.sharesDevelopmentDatabase {
                    add("test-db-shared", .error, tr("Tests would use the development database"),
                        tr("Test database “{1}” ({2}{3}) is the same as in .env. Tests using RefreshDatabase or DatabaseMigrations would erase its data.", "\(dbName)", "\(db.connection?.value ?? "?")", "\(db.host.map { " on \($0.value)" } ?? "")"),
                        suggestion: tr("Set a dedicated database in .env.testing or phpunit.xml (e.g. DB_DATABASE=testing), or use SQLite in memory."))
                } else if db.database?.source == ".env" {
                    // Only the database *name* matters here: inheriting the connection type is normal.
                    add("test-db-from-env", .warning, tr("Test database name comes from .env"),
                        "There is no .env.testing and phpunit.xml does not set DB_DATABASE, so tests use “\(dbName)” from your development .env\(db.host?.source == db.database?.source ? "" : " (on a different host, \(db.host?.value ?? "default"))"). If both environments ever point to the same server, tests would change development data.",
                        suggestion: tr("Set DB_DATABASE in phpunit.xml or .env.testing (e.g. {1}_testing).", "\(dbName)"))
                }
            }
        }

        return issues.sorted { $0.severity > $1.severity }
    }
}
