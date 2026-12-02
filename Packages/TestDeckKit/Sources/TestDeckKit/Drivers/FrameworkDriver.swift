import Foundation

/// What a driver can do. The UI only shows actions a driver declares, and a capability is
/// declared only once it is implemented (step by step: discovery now, execution in step 8).
public struct DriverCapabilities: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let staticDiscovery = DriverCapabilities(rawValue: 1 << 0)
    public static let runtimeDiscovery = DriverCapabilities(rawValue: 1 << 1)
    public static let liveEvents = DriverCapabilities(rawValue: 1 << 2)
    public static let junitReport = DriverCapabilities(rawValue: 1 << 3)
    public static let filterByName = DriverCapabilities(rawValue: 1 << 4)
    public static let runFile = DriverCapabilities(rawValue: 1 << 5)
    public static let runSuite = DriverCapabilities(rawValue: 1 << 6)
    public static let parallel = DriverCapabilities(rawValue: 1 << 7)
    public static let coverageClover = DriverCapabilities(rawValue: 1 << 8)
    public static let datasets = DriverCapabilities(rawValue: 1 << 9)
    public static let groups = DriverCapabilities(rawValue: 1 << 10)
    public static let stopOnFailure = DriverCapabilities(rawValue: 1 << 11)
    public static let randomOrder = DriverCapabilities(rawValue: 1 << 12)
    public static let rerunFailed = DriverCapabilities(rawValue: 1 << 13)
}

/// A framework integration. The protocol grows with the roadmap: execution, parsing and
/// coverage requirements are added when those steps are implemented (FRAMEWORK_DRIVERS.md).
public protocol FrameworkDriver: Sendable {
    var kind: FrameworkKind { get }
    var capabilities: DriverCapabilities { get }

    /// Tests declared in one source file (static: the file is read, never executed).
    func discoverTests(inSource source: String, file: String) -> [DiscoveredTest]
}

public struct PHPUnitDriver: FrameworkDriver {
    public init() {}
    public var kind: FrameworkKind { .phpunit }
    public var capabilities: DriverCapabilities { [.staticDiscovery, .datasets, .groups, .runFile, .runSuite, .filterByName] }

    public func discoverTests(inSource source: String, file: String) -> [DiscoveredTest] {
        PHPTestParser.phpunitTests(in: source, file: file)
    }
}

/// Pest runs both its own `test()` / `it()` files and PHPUnit-style classes.
public struct PestDriver: FrameworkDriver {
    public init() {}
    public var kind: FrameworkKind { .pest }
    public var capabilities: DriverCapabilities { [.staticDiscovery, .datasets, .groups, .runFile, .runSuite, .filterByName] }

    public func discoverTests(inSource source: String, file: String) -> [DiscoveredTest] {
        PHPTestParser.pestTests(in: source, file: file) + PHPTestParser.phpunitTests(in: source, file: file)
    }
}

/// Picks the driver that runs a project's PHP tests: Pest when installed (it also runs
/// PHPUnit classes), otherwise PHPUnit. JavaScript drivers join in phase 2.
public enum FrameworkRegistry {
    public static let drivers: [any FrameworkDriver] = [PestDriver(), PHPUnitDriver()]

    public static func driver(for kind: FrameworkKind) -> (any FrameworkDriver)? {
        drivers.first { $0.kind == kind }
    }

    public static func phpRunner(for report: DiscoveryReport) -> (any FrameworkDriver)? {
        if report.framework(.pest) != nil { return PestDriver() }
        if report.framework(.phpunit) != nil { return PHPUnitDriver() }
        return nil
    }
}
