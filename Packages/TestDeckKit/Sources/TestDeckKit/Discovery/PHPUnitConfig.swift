import Foundation

/// The parts of `phpunit.xml` TestDeck needs: suites, `<php>` variables, bootstrap, source.
public struct PHPUnitConfig: Sendable, Equatable {
    public struct Suite: Sendable, Equatable {
        public struct Directory: Sendable, Equatable {
            public var path: String
            /// File name suffix PHPUnit uses to pick test files (default "Test.php").
            public var suffix: String
        }

        public var name: String
        public var directoryEntries: [Directory]
        public var files: [String]
        public var excludes: [String]

        public var directories: [String] { directoryEntries.map(\.path) }
    }

    public struct Variable: Sendable, Equatable {
        public enum Kind: String, Sendable { case env, server, ini, const, `var` }
        public var kind: Kind
        public var name: String
        public var value: String
        /// `force="true"`: overrides a value already present in the environment.
        public var force: Bool
    }

    /// Path relative to the project root.
    public var file: String
    public var schemaVersion: String?
    public var bootstrap: String?
    public var suites: [Suite]
    public var variables: [Variable]
    public var sourceIncludes: [String]

    /// `<env>` / `<server>` value for a key (env wins over server, as in Laravel's env()).
    public func environmentValue(_ name: String) -> String? {
        variables.first { $0.kind == .env && $0.name == name }?.value
            ?? variables.first { $0.kind == .server && $0.name == name }?.value
    }

    /// Candidate file names, in PHPUnit's lookup order.
    public static let fileNames = ["phpunit.xml", "phpunit.xml.dist", "phpunit.dist.xml"]

    public static func find(in root: URL) -> URL? {
        fileNames.map { root.appendingPathComponent($0) }.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    public enum ParseError: Error, Equatable { case invalidXML(String) }

    /// Parses the file. Comments are ignored (Laravel ships commented-out DB settings).
    public static func parse(_ url: URL, relativeTo root: URL) throws -> PHPUnitConfig {
        let doc: XMLDocument
        do {
            doc = try XMLDocument(contentsOf: url, options: [])
        } catch {
            throw ParseError.invalidXML(error.localizedDescription)
        }
        guard let rootElement = doc.rootElement(), rootElement.name == "phpunit" else {
            throw ParseError.invalidXML("Root element is not <phpunit>")
        }
        func attr(_ e: XMLElement, _ name: String) -> String? { e.attribute(forName: name)?.stringValue }
        func text(_ nodes: [XMLNode]?) -> [String] {
            (nodes ?? []).compactMap { $0.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }

        let suites = ((try? rootElement.nodes(forXPath: "testsuites/testsuite")) ?? []).compactMap { node -> Suite? in
            guard let e = node as? XMLElement else { return nil }
            let dirs = ((try? e.nodes(forXPath: "directory")) ?? []).compactMap { node -> Suite.Directory? in
                guard let d = node as? XMLElement,
                      let path = d.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty else { return nil }
                return Suite.Directory(path: path, suffix: attr(d, "suffix") ?? "Test.php")
            }
            return Suite(name: attr(e, "name") ?? "(unnamed)", directoryEntries: dirs,
                         files: text(try? e.nodes(forXPath: "file")),
                         excludes: text(try? e.nodes(forXPath: "exclude")))
        }
        let variables = ((try? rootElement.nodes(forXPath: "php/*")) ?? []).compactMap { node -> Variable? in
            guard let e = node as? XMLElement, let kindName = e.name, let kind = Variable.Kind(rawValue: kindName),
                  let name = attr(e, "name") else { return nil }
            return Variable(kind: kind, name: name, value: attr(e, "value") ?? "", force: attr(e, "force") == "true")
        }
        // PHPUnit 10+: <source><include>; 9: <coverage><include>
        let includes = text(try? rootElement.nodes(forXPath: "source/include/directory | coverage/include/directory"))
        let schema = attr(rootElement, "xsi:noNamespaceSchemaLocation")
            .flatMap { location in location.range(of: #"\d+\.\d+"#, options: .regularExpression).map { String(location[$0]) } }

        let rootPath = root.standardizedFileURL.path
        let filePath = url.standardizedFileURL.path
        let relative = filePath.hasPrefix(rootPath + "/") ? String(filePath.dropFirst(rootPath.count + 1)) : url.lastPathComponent
        return PHPUnitConfig(file: relative, schemaVersion: schema, bootstrap: attr(rootElement, "bootstrap"),
                             suites: suites, variables: variables, sourceIncludes: includes)
    }
}
