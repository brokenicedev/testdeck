import DeckProcess
import Foundation

/// A PHP binary found on this Mac.
public struct PHPInstallation: Sendable, Hashable, Identifiable {
    public var path: String
    /// "Homebrew php@8.3", "Laravel Herd", "PATH"…
    public var source: String
    public var id: String { path }
}

/// Finds PHP binaries by looking at known locations. Listing runs nothing; the version is
/// read on demand with `version(of:)` (it runs that php, never project code).
public enum PHPLocator {
    public static func installations(loginPATH: String?, home: String = NSHomeDirectory()) -> [PHPInstallation] {
        var result: [PHPInstallation] = []
        var seen = Set<String>()
        func add(_ path: String, _ source: String) {
            guard FileManager.default.isExecutableFile(atPath: path) else { return }  // also rejects broken symlinks
            let real = realpath(path, nil).map { p in defer { free(p) }; return String(cString: p) } ?? path
            guard seen.insert(real).inserted else { return }
            result.append(PHPInstallation(path: path, source: source))
        }

        if let php = loginPATH.flatMap({ RuntimeResolverSearch.first("php", in: $0) }) {
            add(php, "Default (PATH)")
        }
        for prefix in ["/opt/homebrew/opt", "/usr/local/opt"] {
            let names = ((try? FileManager.default.contentsOfDirectory(atPath: prefix)) ?? [])
                .filter { $0 == "php" || ($0.hasPrefix("php@") && $0.dropFirst(4).allSatisfy { $0.isNumber || $0 == "." }) }
                .sorted { $0.localizedStandardCompare($1) == .orderedDescending }
            for name in names { add("\(prefix)/\(name)/bin/php", "Homebrew \(name)") }
        }
        let herdBins = ["\(home)/Library/Application Support/Herd/bin", "\(home)/.config/herd-lite/bin"]
        for dir in herdBins {
            let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [])
                .filter { $0 == "php" || ($0.hasPrefix("php") && $0.dropFirst(3).allSatisfy(\.isNumber) && $0.count > 3) }
                .sorted()
            for name in names { add("\(dir)/\(name)", name == "php" ? "Laravel Herd" : "Laravel Herd \(name)") }
        }
        add("/usr/bin/php", "System")
        return result
    }

    /// `PHP_VERSION` of a binary, or nil if it does not run.
    public static func version(of php: String) async -> String? {
        let spec = ProcessSpec(executable: php, arguments: ["-n", "-r", "echo PHP_VERSION;"], timeout: .seconds(10))
        guard let out = try? await ProcessRunner.capture(spec), out.result.succeeded else { return nil }
        let v = out.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
        return v.isEmpty ? nil : v
    }
}

enum RuntimeResolverSearch {
    static func first(_ tool: String, in path: String) -> String? {
        for dir in path.split(separator: ":") {
            let candidate = "\(dir)/\(tool)"
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }
}

/// Profiles proposed for a project from what discovery found (read-only).
public enum ProfileSuggestions {
    public static func suggest(for report: DiscoveryReport, projectId: Int64, root: URL, localPHP: String?) -> [ExecutionProfile] {
        var profiles: [ExecutionProfile] = []
        if report.docker.sailInstalled {
            let env = EnvFile.load(root.appendingPathComponent(".env"))
            let service = env?["APP_SERVICE"].flatMap { $0.isEmpty ? nil : $0 } ?? "laravel.test"
            profiles.append(ExecutionProfile(projectId: projectId, name: "Sail", kind: .sail, service: service,
                                             containerUser: "sail", containerPath: "/var/www/html"))
        } else if let service = guessAppService(report.docker.services) {
            profiles.append(ExecutionProfile(projectId: projectId, name: "Docker Compose (\(service))", kind: .dockerCompose,
                                             composeFiles: report.docker.composeFiles.count == 1 ? [] : report.docker.composeFiles,
                                             service: service, containerPath: "/var/www/html"))
        }
        if let localPHP, report.php != nil {
            profiles.append(ExecutionProfile(projectId: projectId, name: "Local PHP", kind: .local, phpBinary: localPHP))
        }
        return profiles
    }

    /// The service most likely to run PHP: names with app / php / laravel, never databases.
    static func guessAppService(_ services: [String]) -> String? {
        let infra = ["mysql", "maria", "pgsql", "postgres", "redis", "meili", "mailpit", "mailhog", "minio", "selenium",
                     "memcache", "clamav", "osrm", "soketi", "elastic", "typesense", "nginx", "caddy"]
        let candidates = services.filter { s in !infra.contains { s.lowercased().contains($0) } }
        return candidates.first { s in ["app", "php", "laravel", "web"].contains { s.lowercased().contains($0) } }
            ?? candidates.first
    }
}
