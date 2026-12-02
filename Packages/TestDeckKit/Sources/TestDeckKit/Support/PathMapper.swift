import Foundation

/// Maps file paths reported by a test process back to paths relative to the project.
///
/// Reported paths can be: under the root as the process saw it (local root or container
/// path), or *real* paths of packages linked into vendor/ (Composer "path" repositories),
/// which PHP reports after resolving the symlink — e.g. `/Users/me/Works/pkg/src/X.php`
/// locally, or `/var/www/pkg/src/X.php` in a container that mounts the same folder elsewhere.
/// Those become `vendor/acme/pkg/src/X.php`, the path discovery uses.
public struct PathMapper: Sendable, Equatable {
    public struct Link: Sendable, Equatable {
        /// Relative path of the symlink in the project, e.g. "vendor/brokenice/pulse".
        public var relative: String
        /// Real local path it points to, e.g. "/Users/dev/Works/nitrogen-packages/pulse".
        public var target: String
        public init(relative: String, target: String) {
            self.relative = relative
            self.target = target
        }
    }

    public let processRoot: String
    public let localRoot: String
    public let links: [Link]

    public init(processRoot: String, localRoot: String? = nil, links: [Link] = []) {
        self.processRoot = Self.trim(processRoot)
        self.localRoot = Self.trim(localRoot ?? processRoot)
        self.links = links
    }

    /// Project-relative path, or nil when the path cannot be tied to the project.
    public func relative(_ path: String) -> String? {
        if !path.hasPrefix("/") { return path }
        for root in [processRoot, localRoot] where path.hasPrefix(root + "/") {
            return String(path.dropFirst(root.count + 1))
        }
        // Local runs: the package's real path.
        for link in links where path.hasPrefix(link.target + "/") {
            return link.relative + "/" + path.dropFirst(link.target.count + 1)
        }
        // Containers: the same folder mounted elsewhere; match its last two path components
        // ("nitrogen-packages/pulse") to tell packages apart reliably.
        for link in links {
            let tail = link.target.split(separator: "/").suffix(2).joined(separator: "/")
            guard !tail.isEmpty, let r = path.range(of: "/" + tail + "/") else { continue }
            return link.relative + "/" + path[r.upperBound...]
        }
        return nil
    }

    /// Symlinked packages in vendor/ (vendor/<vendor>/<package> → real path). Read-only.
    public static func vendorLinks(in root: URL) -> [Link] {
        let fm = FileManager.default
        let vendor = root.appendingPathComponent("vendor")
        var links: [Link] = []
        for org in (try? fm.contentsOfDirectory(atPath: vendor.path)) ?? [] where !org.hasPrefix(".") && org != "bin" {
            for pkg in (try? fm.contentsOfDirectory(atPath: vendor.appendingPathComponent(org).path)) ?? [] {
                let path = vendor.appendingPathComponent(org).appendingPathComponent(pkg).path
                guard (try? fm.destinationOfSymbolicLink(atPath: path)) != nil,
                      let real = realpath(path, nil) else { continue }
                defer { free(real) }
                links.append(Link(relative: "vendor/\(org)/\(pkg)", target: String(cString: real)))
            }
        }
        return links.sorted { $0.target.count > $1.target.count }
    }

    private static func trim(_ p: String) -> String { p.count > 1 && p.hasSuffix("/") ? String(p.dropLast()) : p }
}
