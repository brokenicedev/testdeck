import Foundation

/// Reads a project folder and builds a `DiscoveryReport`.
///
/// Read-only by design (spec §6, §30): it opens a fixed list of files and lists a few folders.
/// It never runs php, composer, node, artisan or any project script.
public enum ProjectScanner {
    public static func scan(_ root: URL, now: Date = Date()) -> DiscoveryReport {
        let fm = FileManager.default
        func exists(_ path: String) -> Bool { fm.fileExists(atPath: root.appendingPathComponent(path).path) }
        func isDir(_ path: String) -> Bool {
            var d: ObjCBool = false
            return fm.fileExists(atPath: root.appendingPathComponent(path).path, isDirectory: &d) && d.boolValue
        }

        let composer = ComposerManifest(root: root)
        let node = NodeManifest(root: root)
        let isLaravel = exists("artisan") && (composer?.declares("laravel/framework") ?? false)

        // PHP
        let php = composer.map { c in
            PHPInfo(constraint: c.require["php"], platform: c.platformPHP,
                    laravelVersion: c.locked?["laravel/framework"],
                    hasLock: c.locked != nil, vendorInstalled: exists("vendor/autoload.php"))
        }

        // Node
        let lockFiles = ["package-lock.json", "pnpm-lock.yaml", "yarn.lock", "bun.lockb", "bun.lock"].filter(exists)
        let nodeInfo = node.map { n in
            NodeInfo(packageManager: packageManager(field: n.packageManagerField, lockFiles: lockFiles),
                     lockFiles: lockFiles, engine: n.nodeEngine,
                     pinnedVersion: [".nvmrc", ".node-version"].lazy
                        .compactMap { try? String(contentsOf: root.appendingPathComponent($0), encoding: .utf8) }
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.first,
                     modulesInstalled: isDir("node_modules"))
        }

        // Frameworks
        var frameworks: [DetectedFramework] = []
        for kind in FrameworkKind.allCases {
            var found: (package: String, constraint: String?, version: String?)?
            switch kind.ecosystem {
            case .php:
                if let c = composer, let p = kind.packages.first(where: c.declares) {
                    found = (p, c.constraint(p), c.locked?[p])
                }
            case .javascript:
                if let n = node, let p = kind.packages.first(where: { n.constraint($0) != nil }) {
                    found = (p, n.constraint(p), n.installedVersion(p))
                }
            }
            guard let found else { continue }
            let binary = kind.binary
            frameworks.append(DetectedFramework(kind: kind, package: found.package, constraint: found.constraint,
                                                installedVersion: found.version, configFiles: kind.configFiles.filter(exists),
                                                binary: binary, binaryPresent: binary.map(exists) ?? false))
        }

        // phpunit.xml
        var phpunit: PHPUnitConfig?
        var phpunitError: String?
        if let url = PHPUnitConfig.find(in: root) {
            do { phpunit = try PHPUnitConfig.parse(url, relativeTo: root) }
            catch { phpunitError = "\(url.lastPathComponent) could not be read: \(error)" }
        }

        let testDirectories = ((try? fm.contentsOfDirectory(atPath: root.appendingPathComponent("tests").path)) ?? [])
            .filter { !$0.hasPrefix(".") && isDir("tests/\($0)") }
            .sorted()

        let envFiles = ((try? fm.contentsOfDirectory(atPath: root.path)) ?? [])
            .filter { $0 == ".env" || $0.hasPrefix(".env.") }
            .sorted()
        var environment = EnvironmentInfo(envFiles: envFiles)
        environment.appURL = EnvFile.load(root.appendingPathComponent(".env"))?["APP_URL"].flatMap { $0.isEmpty ? nil : $0 }

        let testDatabase = isLaravel ? resolveTestDatabase(root: root, phpunit: phpunit, environment: environment,
                                                           laravelVersion: php?.laravelVersion) : nil

        // Docker
        let composeFiles = ["compose.yaml", "compose.yml", "docker-compose.yml", "docker-compose.yaml"].filter(exists)
        let services = composeFiles.flatMap { file in
            ComposeFile.serviceNames((try? String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)) ?? "")
        }
        let sailDeclared = composer?.declares("laravel/sail") ?? false
        var seen = Set<String>()
        let docker = DockerInfo(composeFiles: composeFiles, services: services.filter { seen.insert($0).inserted },
                                hasDockerfile: exists("Dockerfile"),
                                sailInstalled: sailDeclared && exists("vendor/bin/sail") && !composeFiles.isEmpty,
                                sailDeclared: sailDeclared)

        // CI
        var ci: [CIConfig] = []
        let workflows = ((try? fm.contentsOfDirectory(atPath: root.appendingPathComponent(".github/workflows").path)) ?? [])
            .filter { $0.hasSuffix(".yml") || $0.hasSuffix(".yaml") }.sorted()
        ci += workflows.map { CIConfig(provider: .githubActions, path: ".github/workflows/\($0)") }
        if exists(".gitlab-ci.yml") { ci.append(CIConfig(provider: .gitlab, path: ".gitlab-ci.yml")) }
        if exists("Jenkinsfile") { ci.append(CIConfig(provider: .jenkins, path: "Jenkinsfile")) }
        if exists("bitbucket-pipelines.yml") { ci.append(CIConfig(provider: .bitbucket, path: "bitbucket-pipelines.yml")) }
        if exists("azure-pipelines.yml") { ci.append(CIConfig(provider: .azure, path: "azure-pipelines.yml")) }

        var report = DiscoveryReport(root: root.path, scannedAt: now, isLaravel: isLaravel, php: php, node: nodeInfo,
                                     frameworks: frameworks, phpunit: phpunit, phpunitError: phpunitError,
                                     testDirectories: testDirectories, environment: environment, testDatabase: testDatabase,
                                     docker: docker, ci: ci, issues: [])
        report.issues = DiscoveryRules.evaluate(report, root: root)
        return report
    }

    static func packageManager(field: String?, lockFiles: [String]) -> NodeInfo.PackageManager {
        if let field, let name = field.split(separator: "@").first, let pm = NodeInfo.PackageManager(rawValue: String(name)) {
            return pm
        }
        if lockFiles.contains("pnpm-lock.yaml") { return .pnpm }
        if lockFiles.contains("yarn.lock") { return .yarn }
        if lockFiles.contains("bun.lockb") || lockFiles.contains("bun.lock") { return .bun }
        return .npm
    }

    /// Laravel loads `.env.<APP_ENV>` instead of `.env` when it exists, and values already in
    /// the environment (phpunit.xml `<env>`/`<server>`) are not overridden by dotenv.
    static func resolveTestDatabase(root: URL, phpunit: PHPUnitConfig?, environment: EnvironmentInfo,
                                    laravelVersion: String?) -> TestDatabase {
        let dotEnv = EnvFile.load(root.appendingPathComponent(".env"))
        let appEnv = phpunit?.environmentValue("APP_ENV") ?? "testing"
        let envName = ".env.\(appEnv)"
        let fileEnv: (EnvFile, String)? = EnvFile.load(root.appendingPathComponent(envName)).map { ($0, envName) }
            ?? dotEnv.map { ($0, ".env") }

        func value(_ key: String) -> TestDatabase.Value? {
            if let v = phpunit?.environmentValue(key) { return .init(value: v, source: phpunit?.file ?? "phpunit.xml") }
            if let (file, name) = fileEnv, let v = file[key], !v.isEmpty { return .init(value: v, source: name) }
            return nil
        }

        var result = TestDatabase(connection: value("DB_CONNECTION"), database: value("DB_DATABASE"),
                                  host: value("DB_HOST"), port: value("DB_PORT"))
        if result.connection == nil, let major = laravelVersion.flatMap(SemanticVersion.init)?.major {
            // config/database.php default: sqlite since Laravel 11, mysql before.
            result.connection = .init(value: major >= 11 ? "sqlite" : "mysql", source: "Laravel default")
        }
        result.development = .init(connection: dotEnv?["DB_CONNECTION"], database: dotEnv?["DB_DATABASE"], host: dotEnv?["DB_HOST"])
        return result
    }
}

/// Minimal reader for the top-level `services:` keys of a compose file (no YAML dependency).
enum ComposeFile {
    static func serviceNames(_ yaml: String) -> [String] {
        var names: [String] = []
        var inServices = false
        var serviceIndent: Int?
        for line in yaml.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            let indent = line.prefix { $0 == " " }.count
            if indent == 0 {
                inServices = trimmed.hasPrefix("services:")
                serviceIndent = nil
                continue
            }
            guard inServices else { continue }
            if serviceIndent == nil { serviceIndent = indent }
            guard indent == serviceIndent, let colon = trimmed.firstIndex(of: ":") else { continue }
            let name = trimmed[..<colon].trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
            if !name.isEmpty { names.append(name) }
        }
        return names
    }
}
