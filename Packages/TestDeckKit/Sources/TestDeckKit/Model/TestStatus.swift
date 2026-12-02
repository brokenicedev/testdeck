import Foundation

/// State of a test or of a run, independent of the framework that produced it.
/// Raw values match `DeckDesign.RunStatus`, which provides color, symbol and label.
public enum TestStatus: String, Codable, Sendable, CaseIterable {
    case notRun, queued, running, passed, failed, error, skipped, incomplete, risky, cancelled

    /// A result that can be stored in the history. `notRun`, `queued` and `running`
    /// only exist in memory while a run is in progress.
    public var isFinal: Bool {
        switch self {
        case .notRun, .queued, .running: false
        default: true
        }
    }

    /// Counts as a failure for "Run Failed" and for quality gates.
    public var isFailure: Bool { self == .failed || self == .error }
}
