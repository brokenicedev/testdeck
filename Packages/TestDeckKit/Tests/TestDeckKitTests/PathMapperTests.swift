import Foundation
import Testing
@testable import TestDeckKit

@Suite struct PathMapperTests {
    let mapper = PathMapper(processRoot: "/var/www/html", localRoot: "/Users/dev/Works/testpulse-laravel13",
                            links: [.init(relative: "vendor/brokenice/pulse", target: "/Users/dev/Works/nitrogen-packages/pulse")])

    @Test func mapsRootsAndLinkedPackages() {
        #expect(mapper.relative("/var/www/html/app/Models/User.php") == "app/Models/User.php")
        #expect(mapper.relative("/Users/dev/Works/testpulse-laravel13/app/X.php") == "app/X.php")
        // Local run: PHP reports the package's real path.
        #expect(mapper.relative("/Users/dev/Works/nitrogen-packages/pulse/src/Http/A.php") == "vendor/brokenice/pulse/src/Http/A.php")
        // Sail: the same folder mounted at /var/www/nitrogen-packages/pulse.
        #expect(mapper.relative("/var/www/nitrogen-packages/pulse/src/Http/A.php") == "vendor/brokenice/pulse/src/Http/A.php")
        #expect(mapper.relative("tests/Unit/A.php") == "tests/Unit/A.php")
        #expect(mapper.relative("/usr/share/php/Other.php") == nil)
        #expect(mapper.relative("/var/www/other-packages/pulse-extra/x.php") == nil)
    }

    @Test func coverageAndStackUseIt() throws {
        let xml = """
        <?xml version="1.0"?>
        <coverage generated="1"><project><file name="/var/www/nitrogen-packages/pulse/src/A.php">
          <line num="3" type="stmt" count="1"/><metrics statements="1" coveredstatements="1" methods="0" coveredmethods="0" conditionals="0" coveredconditionals="0"/>
        </file></project></coverage>
        """
        #expect(try CoverageParser.parse(xml, paths: mapper).files.map(\.path) == ["vendor/brokenice/pulse/src/A.php"])
        let frames = StackTrace.frames(in: "/var/www/nitrogen-packages/pulse/tests/Unit/ATest.php:12", paths: mapper,
                                       localRoot: URL(fileURLWithPath: "/nonexistent"))
        #expect(frames.first?.relativePath == "vendor/brokenice/pulse/tests/Unit/ATest.php")
    }

    @Test func findsVendorSymlinks() throws {
        let dir = try TempDir()
        let pkg = try dir.folder("packages/pulse")
        let project = try dir.folder("app")
        try FileManager.default.createDirectory(at: project.appendingPathComponent("vendor/acme"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: project.appendingPathComponent("vendor/acme/pulse").path, withDestinationPath: "../../../packages/pulse")
        try FileManager.default.createDirectory(at: project.appendingPathComponent("vendor/acme/regular"), withIntermediateDirectories: true)
        let links = PathMapper.vendorLinks(in: project)
        #expect(links.map(\.relative) == ["vendor/acme/pulse"])
        #expect(links.first?.target == String(cString: realpath(pkg.path, nil)))
    }
}
