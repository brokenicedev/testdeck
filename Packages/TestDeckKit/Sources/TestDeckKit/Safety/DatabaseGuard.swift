import DeckLocalization
import Foundation

/// Checks the database tests would actually use before a run (spec §30).
///
/// Precedence, as Laravel + PHPUnit apply it:
/// 1. variables already in the process environment (the execution profile) win, unless
///    phpunit.xml sets them with `force="true"`;
/// 2. phpunit.xml `<env>` / `<server>`;
/// 3. `.env.<APP_ENV>` (e.g. .env.testing), otherwise `.env`.
/// Docker is not assumed to isolate anything: the same rules apply to every profile.
public enum DatabaseGuard {
    public struct Verdict: Sendable, Equatable {
        public enum Level: Int, Sendable, Comparable {
            case safe, warning, danger
            public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
        }

        /// One effective setting and where it comes from.
        public struct Setting: Sendable, Equatable, Identifiable {
            public var key: String
            public var value: String?
            public var source: String?
            public var id: String { key }
        }

        public enum HostKind: String, Sendable, Equatable {
            case none, local, container, privateNetwork, external
        }

        public var level: Level
        public var reasons: [String]
        public var connection: String?
        public var database: String?
        public var host: String?
        public var appEnv: String?
        public var hostKind: HostKind
        public var settings: [Setting]
        /// Destructive traits that apply to the tests about to run, and where they are declared.
        public var destructiveTraits: [String]
        public var destructiveFiles: [String]
        /// Identifies this configuration: a confirmation is valid only while it is unchanged.
        public var fingerprint: String

        /// Runs started without the user (watch mode, future) are never allowed past a warning.
        public var blocksAutomaticRuns: Bool { level >= .warning }

        public static let notLaravel = Verdict(level: .safe, reasons: [], hostKind: .none, settings: [],
                                               destructiveTraits: [], destructiveFiles: [], fingerprint: "not-laravel")
    }

    public static func evaluate(report: DiscoveryReport, profile: ExecutionProfile, root: URL,
                                usage: DatabaseUsage? = nil, scopeFiles: Set<String>? = nil) -> Verdict {
        guard report.isLaravel, var db = report.testDatabase else { return .notLaravel }

        let forced = Set(report.phpunit?.variables.filter(\.force).map(\.name) ?? [])
        func override(_ key: String, _ value: inout TestDatabase.Value?) {
            if let v = profile.environment[key], !forced.contains(key) {
                value = .init(value: v, source: tr("profile {1}", "\(profile.name)"))
            }
        }
        override("DB_CONNECTION", &db.connection)
        override("DB_DATABASE", &db.database)
        override("DB_HOST", &db.host)
        override("DB_PORT", &db.port)

        var appEnv = report.phpunit?.environmentValue("APP_ENV").map { TestDatabase.Value(value: $0, source: report.phpunit?.file ?? "phpunit.xml") }
        if let v = profile.environment["APP_ENV"], !forced.contains("APP_ENV") { appEnv = .init(value: v, source: tr("profile {1}", "\(profile.name)")) }
        if appEnv == nil, let v = EnvFile.load(root.appendingPathComponent(".env"))?["APP_ENV"] { appEnv = .init(value: v, source: ".env") }

        let (traits, traitFiles) = (usage ?? DatabaseUsage()).traits(forFiles: scopeFiles)
        let destructive = !traits.isEmpty
        let isSQLite = db.connection?.value == "sqlite"
        let hostKind: Verdict.HostKind = isSQLite ? .none : classify(host: db.host?.value, composeServices: report.docker.services)
        let dbName = db.database?.value ?? "?"
        let erase = destructive ? tr(" Tests here use {1}: they drop or empty its tables.", "\(traits.joined(separator: ", "))") : ""

        var level = Verdict.Level.safe
        var reasons: [String] = []
        func raise(_ l: Verdict.Level, _ reason: String) {
            level = max(level, l)
            reasons.append(reason)
        }

        if db.sharesDevelopmentDatabase {
            raise(.danger, tr("Tests would use your development database “{1}” (same connection, name and host as .env).{2}", "\(dbName)", "\(erase)"))
        } else if db.database?.source == ".env" {
            raise(.warning,
                  tr("The test database name “{1}” comes from your development .env.{2}", "\(dbName)", "\(destructive ? erase : "")"))
        }
        if let env = appEnv?.value.lowercased(), ["production", "prod"].contains(env) {
            raise(.danger, tr("APP_ENV is “{1}” for this run ({2}).", "\(appEnv!.value)", "\(appEnv!.source)"))
        } else if destructive, let env = appEnv?.value, env.lowercased() != "testing" {
            raise(.warning, tr("APP_ENV is “{1}”, not “testing”, while tests reset the database.", "\(env)"))
        }
        let lowered = dbName.lowercased()
        if ["prod", "production", "live"].contains(where: { word in lowered.split(whereSeparator: { !$0.isLetter }).contains { $0 == word } }) {
            raise(.danger, tr("The database name “{1}” looks like a production database.", "\(dbName)"))
        }
        switch hostKind {
        case .external:
            raise(destructive ? .danger : .warning,
                  tr("The database host “{1}” is not on this Mac nor a service of the project's Docker Compose.{2}", "\(db.host?.value ?? "")", "\(erase)"))
        case .privateNetwork:
            raise(.warning, tr("The database host “{1}” is on the local network, not on this Mac.{2}", "\(db.host?.value ?? "")", "\(erase)"))
        default:
            break
        }

        let settings: [Verdict.Setting] = [
            .init(key: "DB_CONNECTION", value: db.connection?.value, source: db.connection?.source),
            .init(key: "DB_DATABASE", value: db.database?.value, source: db.database?.source),
            .init(key: "DB_HOST", value: isSQLite ? nil : db.host?.value, source: isSQLite ? nil : db.host?.source),
            .init(key: "DB_PORT", value: isSQLite ? nil : db.port?.value, source: isSQLite ? nil : db.port?.source),
            .init(key: "APP_ENV", value: appEnv?.value, source: appEnv?.source),
        ]
        let fingerprint = [db.connection?.value, db.database?.value, db.host?.value, appEnv?.value, profile.id.map(String.init),
                           traits.joined(separator: ",")]
            .map { $0 ?? "-" }.joined(separator: "|")
        return Verdict(level: level, reasons: reasons, connection: db.connection?.value, database: db.database?.value,
                       host: db.host?.value, appEnv: appEnv?.value, hostKind: hostKind, settings: settings,
                       destructiveTraits: traits, destructiveFiles: traitFiles, fingerprint: fingerprint)
    }

    /// Where a DB host is: on this Mac, a service of the project's compose, a private network
    /// address, or anything else (external).
    static func classify(host: String?, composeServices: [String]) -> Verdict.HostKind {
        guard let raw = host?.trimmingCharacters(in: .whitespaces).lowercased(), !raw.isEmpty else { return .local }
        if ["localhost", "127.0.0.1", "::1", "0.0.0.0", "host.docker.internal", "docker.for.mac.localhost"].contains(raw)
            || raw.hasPrefix("127.") || raw.hasSuffix(".localhost") { return .local }
        if composeServices.map({ $0.lowercased() }).contains(raw) { return .container }
        let octets = raw.split(separator: ".").compactMap { Int($0) }
        if octets.count == 4 {
            if octets[0] == 10 || (octets[0] == 192 && octets[1] == 168) || (octets[0] == 172 && (16...31).contains(octets[1])) {
                return .privateNetwork
            }
            return .external
        }
        // A bare name (no dots) that is not a compose service: likely another container or an
        // /etc/hosts alias; treat names with dots (db.example.com) as external.
        return raw.contains(".") ? .external : .container
    }
}
