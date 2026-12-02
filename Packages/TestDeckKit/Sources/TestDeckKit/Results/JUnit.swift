import Foundation

/// One `<testcase>` of a JUnit report (PHPUnit / Pest flavour).
public struct JUnitCase: Sendable, Equatable {
    public enum Result: Sendable, Equatable {
        case passed
        case failure(type: String?, text: String)
        case error(type: String?, text: String)
        case skipped
    }

    public var name: String
    /// PHPUnit: absolute path. Pest: "relative/path.php::description".
    public var file: String?
    public var line: Int?
    public var className: String?
    public var assertions: Int?
    public var time: Double?
    public var result: Result
}

public enum JUnitParser {
    public enum ParseError: Error, Equatable { case invalid(String) }

    public static func parse(_ xml: String) throws -> [JUnitCase] {
        let doc: XMLDocument
        do {
            doc = try XMLDocument(xmlString: xml, options: [])
        } catch {
            throw ParseError.invalid(error.localizedDescription)
        }
        let nodes = (try? doc.nodes(forXPath: "//testcase")) ?? []
        return nodes.compactMap { node in
            guard let e = node as? XMLElement else { return nil }
            func attr(_ name: String) -> String? { e.attribute(forName: name)?.stringValue }
            var result = JUnitCase.Result.passed
            for child in e.children ?? [] {
                guard let c = child as? XMLElement else { continue }
                let type = c.attribute(forName: "type")?.stringValue
                let text = c.stringValue ?? ""
                switch c.name {
                case "failure": result = .failure(type: type, text: text)
                case "error": result = .error(type: type, text: text)
                case "skipped": result = .skipped
                default: break
                }
            }
            return JUnitCase(name: attr("name") ?? "", file: attr("file"), line: attr("line").flatMap(Int.init),
                             className: attr("class"), assertions: attr("assertions").flatMap(Int.init),
                             time: attr("time").flatMap(Double.init), result: result)
        }
    }
}
