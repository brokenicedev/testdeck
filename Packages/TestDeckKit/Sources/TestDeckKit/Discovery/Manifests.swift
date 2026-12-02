import Foundation

/// Semantic version parsed leniently ("v12.5.12", "3.8", "2.0.0-beta.1").
public struct SemanticVersion: Sendable, Equatable, Comparable, CustomStringConvertible {
    public var major: Int
    public var minor: Int
    public var patch: Int

    public init?(_ string: String) {
        var s = string.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("v") || s.hasPrefix("V") { s.removeFirst() }
        let core = s.split(whereSeparator: { $0 == "-" || $0 == "+" }).first.map(String.init) ?? s
        let parts = core.split(separator: ".").map { Int($0) }
        guard let first = parts.first, let major = first else { return nil }
        self.major = major
        minor = (parts.count > 1 ? parts[1] : 0) ?? 0
        patch = (parts.count > 2 ? parts[2] : 0) ?? 0
    }

    public var description: String { "\(major).\(minor).\(patch)" }

    public static func < (a: Self, b: Self) -> Bool {
        (a.major, a.minor, a.patch) < (b.major, b.minor, b.patch)
    }
}

/// composer.json + composer.lock.
struct ComposerManifest {
    var require: [String: String] = [:]
    var requireDev: [String: String] = [:]
    var platformPHP: String?
    /// Locked versions (name → version without leading "v"), nil when there is no lock file.
    var locked: [String: String]?

    init?(root: URL) {
        guard let json = readJSON(root.appendingPathComponent("composer.json")) else { return nil }
        require = json["require"] as? [String: String] ?? [:]
        requireDev = json["require-dev"] as? [String: String] ?? [:]
        platformPHP = ((json["config"] as? [String: Any])?["platform"] as? [String: Any])?["php"] as? String
        if let lock = readJSON(root.appendingPathComponent("composer.lock")) {
            var versions: [String: String] = [:]
            for key in ["packages", "packages-dev"] {
                for package in lock[key] as? [[String: Any]] ?? [] {
                    if let name = package["name"] as? String, let version = package["version"] as? String {
                        versions[name] = version.hasPrefix("v") ? String(version.dropFirst()) : version
                    }
                }
            }
            locked = versions
        }
    }

    func constraint(_ package: String) -> String? { require[package] ?? requireDev[package] }
    func isDev(_ package: String) -> Bool { requireDev[package] != nil }
    func declares(_ package: String) -> Bool { constraint(package) != nil || locked?[package] != nil }
}

/// package.json (+ installed versions from node_modules or package-lock.json).
struct NodeManifest {
    var dependencies: [String: String] = [:]
    var devDependencies: [String: String] = [:]
    var packageManagerField: String?
    var nodeEngine: String?
    var scripts: [String: String] = [:]
    private var lockVersions: [String: String] = [:]
    private let root: URL

    init?(root: URL) {
        self.root = root
        guard let json = readJSON(root.appendingPathComponent("package.json")) else { return nil }
        dependencies = json["dependencies"] as? [String: String] ?? [:]
        devDependencies = json["devDependencies"] as? [String: String] ?? [:]
        packageManagerField = json["packageManager"] as? String
        nodeEngine = (json["engines"] as? [String: Any])?["node"] as? String
        scripts = json["scripts"] as? [String: String] ?? [:]
        // npm lockfile v2/v3: "packages": { "node_modules/<name>": { "version": … } }
        if let lock = readJSON(root.appendingPathComponent("package-lock.json")),
           let packages = lock["packages"] as? [String: [String: Any]] {
            for (key, value) in packages where key.hasPrefix("node_modules/") {
                let name = String(key.dropFirst("node_modules/".count))
                if !name.contains("/node_modules/"), let v = value["version"] as? String { lockVersions[name] = v }
            }
        }
    }

    func constraint(_ package: String) -> String? { dependencies[package] ?? devDependencies[package] }
    func isDev(_ package: String) -> Bool { devDependencies[package] != nil }

    /// Version actually installed (node_modules), else from package-lock.json.
    func installedVersion(_ package: String) -> String? {
        let manifest = root.appendingPathComponent("node_modules/\(package)/package.json")
        if let json = readJSON(manifest), let v = json["version"] as? String { return v }
        return lockVersions[package]
    }
}

func readJSON(_ url: URL) -> [String: Any]? {
    guard let data = try? Data(contentsOf: url) else { return nil }
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
}
