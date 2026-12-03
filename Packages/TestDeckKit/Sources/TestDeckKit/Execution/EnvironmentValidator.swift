import DeckLocalization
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
                add("docker", tr("Docker"), .error, CommandBuilderError.dockerNotFound.localizedDescription)
                return finish()
            }
            let info = try? await ProcessRunner.capture(ProcessSpec(executable: docker, arguments: ["info", "--format", "{{.ServerVersion}}"],
                                                                    environment: baseEnvironment, timeout: .seconds(15)))
            guard let info, info.result.succeeded else {
                add("docker", tr("Docker"), .error, tr("The Docker daemon is not reachable. Start Docker Desktop or OrbStack."))
                return finish()
            }
            add("docker", tr("Docker"), .ok, tr("Engine {1}", "\(info.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines))"))

            if profile.kind != .dockerContainer, let spec = try? builder.runningServices() {
                let out = try? await ProcessRunner.capture(spec)
                let running = out?.stdoutText.split(separator: "\n").map(String.init) ?? []
                if out?.result.succeeded != true {
                    add("service", tr("Service {1}", "\(profile.service ?? "?")"), .error, (out?.stderrText).flatMap { $0.isEmpty ? nil : $0 } ?? "docker compose ps failed.")
                    return finish()
                }
                guard let service = profile.service, running.contains(service) else {
                    let hint = profile.kind == .sail ? "./vendor/bin/sail up -d" : "docker compose up -d"
                    add("service", tr("Service {1}", "\(profile.service ?? "?")"), .error,
                        tr("Not running (running: {1}). Start it with: {2}", "\(running.isEmpty ? tr("none") : running.joined(separator: ", "))", "\(hint)"))
                    return finish()
                }
                add("service", tr("Service {1}", "\(service)"), .ok, tr("Running"))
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
            add("php", "PHP", .error, tr("PHP did not run{1}", "\(reason.map { ": \($0)" } ?? ".")"))
            return finish()
        }
        let lines = probe.stdoutText.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        phpVersion = lines.first?.trimmingCharacters(in: .whitespaces)
        let extensions = Set((lines.count > 1 ? lines[1] : "").split(separator: ",").map(String.init))
        let ini = lines.count > 2 ? lines[2] : ""
        let phpLabel = profile.kind == .local ? (profile.phpBinary ?? "php") : "php in the container"
        add("php", tr("PHP {1}", "\(phpVersion ?? "?")"), .ok, "\(phpLabel)\(ini.isEmpty ? "" : " · \(ini)")")

        // 3. Version required by composer.json
        if let required = report?.php?.constraint, let v = phpVersion.flatMap(SemanticVersion.init) {
            switch ComposerConstraint.isSatisfied(v, by: required) {
            case true?: add("php-constraint", tr("Required PHP {1}", "\(required)"), .ok, tr("PHP {1} satisfies the project's requirement.", "\(phpVersion!)"))
            case false?: add("php-constraint", tr("Required PHP {1}", "\(required)"), .error, tr("The project requires PHP {1}; this environment has {2}.", "\(required)", "\(phpVersion!)"))
            case nil: add("php-constraint", tr("Required PHP {1}", "\(required)"), .warning, tr("Could not interpret the constraint."))
            }
        }

        // 4. Extensions required by composer.json (ext-*)
        let requiredExtensions = requiredPHPExtensions(root: root)
        let missing = requiredExtensions.filter { !extensions.contains($0) }
        if !requiredExtensions.isEmpty {
            add("extensions", tr("Required extensions"), missing.isEmpty ? .ok : .error,
                missing.isEmpty ? requiredExtensions.joined(separator: ", ") : tr("Missing: {1}", "\(missing.joined(separator: ", "))"))
        }

        // 5. Coverage driver
        drivers = ["xdebug", "pcov"].filter(extensions.contains)
        add("coverage", tr("Coverage driver"), drivers.isEmpty ? .warning : .ok,
            drivers.isEmpty ? tr("Neither Xdebug nor PCOV is loaded: tests run, code coverage is not available.")
                : drivers.map { $0 == "pcov" ? "PCOV" : "Xdebug" }.joined(separator: " and ") + " loaded")

        // 6. Test database for this profile (variables of the profile included)
        if let report, report.isLaravel {
            let verdict = DatabaseGuard.evaluate(report: report, profile: profile, root: root)
            let summary = [verdict.connection, verdict.database, verdict.host].compactMap { $0 }.joined(separator: " · ")
            switch verdict.level {
            case .safe: add("database", tr("Test database"), .ok, summary.isEmpty ? tr("Not set") : summary)
            case .warning: add("database", tr("Test database"), .warning, ([summary] + verdict.reasons).joined(separator: "\n"))
            case .danger: add("database", tr("Test database"), .error, ([summary] + verdict.reasons).joined(separator: "\n"))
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
                    : tr("{1} not found{2}.", "\(builder.mapPath(binary))", "\(profile.kind.usesDocker ? ": check the container path (path mapping) and that dependencies are installed" : ": run composer install")"))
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
