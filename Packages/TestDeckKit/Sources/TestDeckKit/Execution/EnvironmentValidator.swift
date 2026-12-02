import DeckProcess
import Foundation

/// One line of an environment validation.
public struct ValidationCheck: Sendable, Equatable, Identifiable {
    public enum Status: Sendable, Equatable { case ok, warning, error, skipped }
    public var id: String
    public var title: String
    public var status: Status
    public var detail: String
}

public struct ValidationResult: Sendable, Equatable {
    public var checks: [ValidationCheck]
    public var date: Date
    public var phpVersion: String?
    /// "xdebug", "pcov" when loaded.
    public var coverageDrivers: [String]

    public var hasErrors: Bool { checks.contains { $0.status == .error } }
}

/// "Validate Environment": verifies a profile before tests run. It executes the profile's PHP
/// (or Docker) with a one-line script that only prints version and extensions; it never
/// runs project code (no autoload, no artisan).
public enum EnvironmentValidator {
    /// Small PHP probe: version, loaded extensions (lowercase), loaded php.ini.
    static let probeScript = #"echo PHP_VERSION, "\n", strtolower(implode(",", get_loaded_extensions())), "\n", (string) php_ini_loaded_file();"#

    public static func validate(profile: ExecutionProfile, root: URL, report: DiscoveryReport?,
                                dockerPath: String?, baseEnvironment: [String: String]) async -> ValidationResult {
        var checks: [ValidationCheck] = []
        var phpVersion: String?
        var drivers: [String] = []
        let builder = CommandBuilder(root: root, profile: profile, dockerPath: dockerPath, baseEnvironment: baseEnvironment)
        func add(_ id: String, _ title: String, _ status: ValidationCheck.Status, _ detail: String) {
            checks.append(ValidationCheck(id: id, title: title, status: status, detail: detail))
        }
        func finish() -> ValidationResult {
            ValidationResult(checks: checks, date: Date(), phpVersion: phpVersion, coverageDrivers: drivers)
        }

        // 1. Docker
        if profile.kind.usesDocker {
            guard let docker = dockerPath else {
                add("docker", "Docker", .error, CommandBuilderError.dockerNotFound.localizedDescription)
                return finish()
            }
            let info = try? await ProcessRunner.capture(ProcessSpec(executable: docker, arguments: ["info", "--format", "{{.ServerVersion}}"],
                                                                    environment: baseEnvironment, timeout: .seconds(15)))
            guard let info, info.result.succeeded else {
                add("docker", "Docker", .error, "The Docker daemon is not reachable. Start Docker Desktop or OrbStack.")
                return finish()
            }
            add("docker", "Docker", .ok, "Engine \(info.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines))")

            if profile.kind != .dockerContainer, let spec = try? builder.runningServices() {
                let out = try? await ProcessRunner.capture(spec)
                let running = out?.stdoutText.split(separator: "\n").map(String.init) ?? []
                if out?.result.succeeded != true {
                    add("service", "Service \(profile.service ?? "?")", .error, (out?.stderrText).flatMap { $0.isEmpty ? nil : $0 } ?? "docker compose ps failed.")
                    return finish()
                }
                guard let service = profile.service, running.contains(service) else {
                    let hint = profile.kind == .sail ? "./vendor/bin/sail up -d" : "docker compose up -d"
                    add("service", "Service \(profile.service ?? "?")", .error,
                        "Not running (running: \(running.isEmpty ? "none" : running.joined(separator: ", "))). Start it with: \(hint)")
                    return finish()
                }
                add("service", "Service \(service)", .ok, "Running")
            }
        }

        // 2. PHP version and extensions
        let probe: CapturedOutput?
        do {
            probe = try await ProcessRunner.capture(builder.php(["-r", probeScript], timeout: .seconds(30)))
        } catch {
            add("php", "PHP", .error, error.localizedDescription)
            return finish()
        }
        guard let probe, probe.result.succeeded else {
            let reason = probe.map { $0.stderrText.isEmpty ? $0.stdoutText : $0.stderrText }?.trimmingCharacters(in: .whitespacesAndNewlines)
            add("php", "PHP", .error, "PHP did not run\(reason.map { ": \($0)" } ?? ".")")
            return finish()
        }
        let lines = probe.stdoutText.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        phpVersion = lines.first?.trimmingCharacters(in: .whitespaces)
        let extensions = Set((lines.count > 1 ? lines[1] : "").split(separator: ",").map(String.init))
        let ini = lines.count > 2 ? lines[2] : ""
        let phpLabel = profile.kind == .local ? (profile.phpBinary ?? "php") : "php in the container"
        add("php", "PHP \(phpVersion ?? "?")", .ok, "\(phpLabel)\(ini.isEmpty ? "" : " · \(ini)")")

        // 3. Version required by composer.json
        if let required = report?.php?.constraint, let v = phpVersion.flatMap(SemanticVersion.init) {
            switch ComposerConstraint.isSatisfied(v, by: required) {
            case true?: add("php-constraint", "Required PHP \(required)", .ok, "PHP \(phpVersion!) satisfies the project's requirement.")
            case false?: add("php-constraint", "Required PHP \(required)", .error, "The project requires PHP \(required); this environment has \(phpVersion!).")
            case nil: add("php-constraint", "Required PHP \(required)", .warning, "Could not interpret the constraint.")
            }
        }

        // 4. Extensions required by composer.json (ext-*)
        let requiredExtensions = requiredPHPExtensions(root: root)
        let missing = requiredExtensions.filter { !extensions.contains($0) }
        if !requiredExtensions.isEmpty {
            add("extensions", "Required extensions", missing.isEmpty ? .ok : .error,
                missing.isEmpty ? requiredExtensions.joined(separator: ", ") : "Missing: \(missing.joined(separator: ", "))")
        }

        // 5. Coverage driver
        drivers = ["xdebug", "pcov"].filter(extensions.contains)
        add("coverage", "Coverage driver", drivers.isEmpty ? .warning : .ok,
            drivers.isEmpty ? "Neither Xdebug nor PCOV is loaded: tests run, code coverage is not available."
                : drivers.map { $0 == "pcov" ? "PCOV" : "Xdebug" }.joined(separator: " and ") + " loaded")

        // 6. Test database for this profile (variables of the profile included)
        if let report, report.isLaravel {
            let verdict = DatabaseGuard.evaluate(report: report, profile: profile, root: root)
            let summary = [verdict.connection, verdict.database, verdict.host].compactMap { $0 }.joined(separator: " · ")
            switch verdict.level {
            case .safe: add("database", "Test database", .ok, summary.isEmpty ? "Not set" : summary)
            case .warning: add("database", "Test database", .warning, ([summary] + verdict.reasons).joined(separator: "\n"))
            case .danger: add("database", "Test database", .error, ([summary] + verdict.reasons).joined(separator: "\n"))
            }
        }

        // 7. Test runner present where the tests will run
        if let runner = report.flatMap({ FrameworkRegistry.phpRunner(for: $0) }), let binary = runner.kind.binary {
            let present: Bool
            if profile.kind.usesDocker {
                let out = try? await ProcessRunner.capture(builder.containerCommand(["test", "-f", builder.mapPath(binary)], timeout: .seconds(20)))
                present = out?.result.succeeded == true
            } else {
                present = FileManager.default.fileExists(atPath: root.appendingPathComponent(binary).path)
            }
            add("runner", runner.kind.displayName, present ? .ok : .error,
                present ? builder.mapPath(binary)
                    : "\(builder.mapPath(binary)) not found\(profile.kind.usesDocker ? ": check the container path (path mapping) and that dependencies are installed" : ": run composer install").")
        }
        return finish()
    }

    /// `ext-*` keys of composer.json `require` (lowercase, without "ext-").
    static func requiredPHPExtensions(root: URL) -> [String] {
        guard let json = readJSON(root.appendingPathComponent("composer.json")),
              let require = json["require"] as? [String: Any] else { return [] }
        return require.keys.filter { $0.hasPrefix("ext-") }.map { String($0.dropFirst(4)).lowercased() }.sorted()
    }
}
