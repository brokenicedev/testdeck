import DeckProcess
import Foundation

public enum CommandBuilderError: Error, LocalizedError, Equatable {
    case phpNotConfigured
    case dockerNotFound
    case serviceNotConfigured
    case containerNotConfigured

    public var errorDescription: String? {
        switch self {
        case .phpNotConfigured: "The profile has no PHP binary."
        case .dockerNotFound: "Docker was not found. Install Docker Desktop or OrbStack, or set its path in Settings."
        case .serviceNotConfigured: "The profile has no Docker Compose service."
        case .containerNotConfigured: "The profile has no container."
        }
    }
}

/// Turns "run PHP with these arguments" into a concrete process for an execution profile.
/// Always an argument array: nothing is interpolated into a shell, except the profile's own
/// pre/post commands, which are run through `sh -c` on purpose and shown to the user.
public struct CommandBuilder: Sendable {
    public let root: URL
    public let profile: ExecutionProfile
    /// Absolute path of `docker` (container profiles).
    public let dockerPath: String?
    /// Login-shell environment for local processes (PATH from Homebrew, Herd, nvm…).
    public let baseEnvironment: [String: String]

    public init(root: URL, profile: ExecutionProfile, dockerPath: String?, baseEnvironment: [String: String]) {
        self.root = root
        self.profile = profile
        self.dockerPath = dockerPath
        self.baseEnvironment = baseEnvironment
    }

    /// Project root as seen by the process (container path for Docker profiles).
    public var projectPath: String {
        profile.kind.usesDocker ? (profile.containerPath ?? defaultContainerPath) : localWorkingDirectory
    }

    /// Sail and most Laravel images mount the project here.
    private var defaultContainerPath: String { "/var/www/html" }

    private var localWorkingDirectory: String {
        guard let wd = profile.workingDirectory, !wd.isEmpty else { return root.path }
        return wd.hasPrefix("/") ? wd : root.appendingPathComponent(wd).path
    }

    /// Maps a path relative to the project root (e.g. "tests/Unit/FooTest.php") to the
    /// process's filesystem.
    public func mapPath(_ relative: String) -> String {
        (projectPath as NSString).appendingPathComponent(relative)
    }

    /// `php <arguments>` in the profile's environment.
    public func php(_ arguments: [String], timeout: Duration? = nil) throws -> ProcessSpec {
        let timeout = timeout ?? profile.timeoutSeconds.map { .seconds($0) }
        switch profile.kind {
        case .local:
            guard let php = profile.phpBinary, !php.isEmpty else { throw CommandBuilderError.phpNotConfigured }
            return ProcessSpec(executable: php, arguments: arguments, environment: localEnvironment,
                               workingDirectory: localWorkingDirectory, timeout: timeout)
        case .dockerCompose, .sail, .dockerContainer:
            return try container([profile.phpBinary ?? "php"] + arguments, timeout: timeout)
        }
    }

    /// Runs a project tool through PHP, e.g. `tool("vendor/bin/pest", ["--filter", "x"])`.
    /// Running it via the profile's php guarantees the selected PHP version is used.
    /// `profileArguments`: append the profile's extra arguments (test runner options, not for
    /// other tools such as Pint).
    public func tool(_ relativeBinary: String, _ arguments: [String], timeout: Duration? = nil, profileArguments: Bool = true) throws -> ProcessSpec {
        try php([relativeBinary] + arguments + (profileArguments ? profile.extraArguments : []), timeout: timeout)
    }

    /// The test command plus, for container profiles, what is needed to stop it *inside* the
    /// container: killing the local `docker compose exec` client does not stop the process in the
    /// container (Docker does not forward the signal), which would leave an orphan test run
    /// writing to the test database.
    public struct TrackedCommand: Sendable {
        public var run: ProcessSpec
        /// Stops this run's process in the container (Stop, timeout, app quit).
        public var stop: ProcessSpec?
        /// Stops test processes left running by previous runs of the same project.
        public var cleanupOrphans: ProcessSpec?
    }

    static let pidDirectory = "/tmp/testdeck"

    /// `owner` identifies the project (pid files are `<owner>-<run>.pid`); `runID` the run.
    public func trackedTool(_ relativeBinary: String, _ arguments: [String], owner: String, runID: String,
                            timeout: Duration? = nil, profileArguments: Bool = true) throws -> TrackedCommand {
        guard profile.kind.usesDocker else {
            // Local runs: the process group is ours, Stop already reaches every child.
            return TrackedCommand(run: try tool(relativeBinary, arguments, timeout: timeout, profileArguments: profileArguments),
                                  stop: nil, cleanupOrphans: nil)
        }
        let file = "\(Self.pidDirectory)/\(owner)-\(runID).pid"
        let php = profile.phpBinary ?? "php"
        let wrapper = "mkdir -p \(Self.pidDirectory) && echo $$ > \(file) && exec \"$@\""
        let run = try container(["sh", "-c", wrapper, "testdeck", php, relativeBinary] + arguments + (profileArguments ? profile.extraArguments : []),
                                timeout: timeout ?? profile.timeoutSeconds.map { .seconds($0) })
        let stop = try container(["sh", "-c", Self.stopScript(files: file)], timeout: .seconds(20))
        let cleanup = try container(["sh", "-c", Self.stopScript(files: "\(Self.pidDirectory)/\(owner)-*.pid", announce: true)
                                         + "; " + Self.untrackedOrphansScript(projectPath: projectPath)],
                                    timeout: .seconds(20))
        return TrackedCommand(run: run, stop: stop, cleanupOrphans: cleanup)
    }

    /// Terminates the processes recorded in pid files, only if they still run a project tool
    /// (`vendor/bin/…` in their command line: a stale file could point to a reused pid), then
    /// their children (paratest workers), then removes the files. Ends with `true` (not `exit`)
    /// so other scripts can follow it.
    static func stopScript(files pattern: String, announce: Bool = false) -> String {
        let say = announce ? #"echo "Stopped a test process left running by a previous run (pid $p)";"# : ""
        return """
        for f in \(pattern); do [ -f "$f" ] || continue; p=$(cat "$f"); \
        if kill -0 "$p" 2>/dev/null && grep -q "vendor/bin/" "/proc/$p/cmdline" 2>/dev/null; then \(say) \
        pkill -TERM -P "$p" 2>/dev/null; kill -TERM "$p" 2>/dev/null; i=0; \
        while kill -0 "$p" 2>/dev/null && [ $i -lt 20 ]; do sleep 0.25; i=$((i+1)); done; \
        pkill -KILL -P "$p" 2>/dev/null; kill -KILL "$p" 2>/dev/null; fi; rm -f "$f"; done; true
        """
    }

    /// Test processes started by TestDeck before pid files existed: recognized by TestDeck's own
    /// reporting arguments in the command line *and* running in this project's folder.
    static func untrackedOrphansScript(projectPath: String) -> String {
        let quoted = "'" + projectPath.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
        return """
        command -v pgrep >/dev/null 2>&1 || exit 0; \
        for p in $(pgrep -f -- "--log-teamcity php://stderr"); do \
        [ "$p" = "$$" ] && continue; [ "$(readlink /proc/$p/cwd 2>/dev/null)" = \(quoted) ] || continue; \
        echo "Stopped a test process left running by a previous run (pid $p)"; \
        pkill -TERM -P "$p" 2>/dev/null; kill -TERM "$p" 2>/dev/null; done; exit 0
        """
    }

    /// A project command such as `composer require …`: the local executable (resolved by the
    /// caller) for local profiles, the same command inside the container otherwise.
    public func projectCommand(_ arguments: [String], localExecutable: String?, timeout: Duration? = .seconds(900)) throws -> ProcessSpec {
        guard let first = arguments.first else { throw CommandBuilderError.phpNotConfigured }
        if profile.kind.usesDocker { return try container(arguments, timeout: timeout) }
        return ProcessSpec(executable: localExecutable ?? first, arguments: Array(arguments.dropFirst()), environment: localEnvironment,
                           workingDirectory: localWorkingDirectory, timeout: timeout)
    }

    /// A user-defined shell command (pre/post commands).
    public func shell(_ command: String, timeout: Duration? = .seconds(600)) throws -> ProcessSpec {
        switch profile.kind {
        case .local:
            return ProcessSpec(executable: "/bin/sh", arguments: ["-c", command], environment: localEnvironment,
                               workingDirectory: localWorkingDirectory, timeout: timeout)
        default:
            return try container(["sh", "-c", command], timeout: timeout)
        }
    }

    /// A command executed in the container, without PHP (e.g. `test -f vendor/bin/pest`).
    public func containerCommand(_ arguments: [String], timeout: Duration? = nil) throws -> ProcessSpec {
        try container(arguments, timeout: timeout)
    }

    /// `docker compose ps --status running --services` for compose / Sail profiles.
    public func runningServices() throws -> ProcessSpec {
        guard let docker = dockerPath else { throw CommandBuilderError.dockerNotFound }
        return ProcessSpec(executable: docker, arguments: composePrefix + ["ps", "--status", "running", "--services"],
                           environment: localEnvironment, workingDirectory: root.path, timeout: .seconds(20))
    }

    // MARK: - Internals

    private var localEnvironment: [String: String] {
        var env = baseEnvironment
        if profile.kind == .sail {
            // As vendor/bin/sail does; avoids "WWWUSER variable is not set" warnings from compose.
            if env["WWWUSER"] == nil { env["WWWUSER"] = String(getuid()) }
            if env["WWWGROUP"] == nil { env["WWWGROUP"] = String(getgid()) }
        }
        for (k, v) in profile.environment { env[k] = v }
        return env
    }

    private var composePrefix: [String] {
        ["compose", "--project-directory", root.path] + profile.composeFiles.flatMap { ["-f", root.appendingPathComponent($0).path] }
    }

    private func container(_ command: [String], timeout: Duration?) throws -> ProcessSpec {
        guard let docker = dockerPath else { throw CommandBuilderError.dockerNotFound }
        var args: [String]
        switch profile.kind {
        case .dockerCompose, .sail:
            guard let service = profile.service, !service.isEmpty else { throw CommandBuilderError.serviceNotConfigured }
            args = composePrefix + ["exec", "-T"] + execOptions + [service]
        case .dockerContainer:
            guard let container = profile.container, !container.isEmpty else { throw CommandBuilderError.containerNotConfigured }
            args = ["exec", "-i"] + execOptions + [container]
        case .local:
            preconditionFailure("container() called for a local profile")
        }
        return ProcessSpec(executable: docker, arguments: args + command, environment: localEnvironment,
                           workingDirectory: root.path, timeout: timeout)
    }

    private var execOptions: [String] {
        var options: [String] = []
        if let user = profile.containerUser, !user.isEmpty { options += ["-u", user] }
        options += ["-w", projectPath]
        for key in profile.environment.keys.sorted() { options += ["-e", "\(key)=\(profile.environment[key]!)"] }
        return options
    }
}
