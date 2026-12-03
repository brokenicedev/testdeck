import Foundation
import Observation
@preconcurrency import Sparkle

/// Sparkle 2 updater, as in AgentDeck. The feed (`SUFeedURL`: the appcast.xml attached to the
/// latest GitHub Release) and the public key (`SUPublicEDKey`) are in Resources/Info.plist;
/// releases are published by scripts/release-dmg.sh.
@MainActor
@Observable
final class AppUpdater {
    static let shared = AppUpdater()

    @ObservationIgnored private let controller: SPUStandardUpdaterController
    @ObservationIgnored private var observation: NSKeyValueObservation?

    /// False while a check is already running.
    private(set) var canCheckForUpdates = false

    var automaticallyChecksForUpdates: Bool {
        get {
            access(keyPath: \.automaticallyChecksForUpdates)
            return controller.updater.automaticallyChecksForUpdates
        }
        set {
            withMutation(keyPath: \.automaticallyChecksForUpdates) {
                controller.updater.automaticallyChecksForUpdates = newValue
            }
        }
    }

    var lastCheck: Date? { controller.updater.lastUpdateCheckDate }

    var currentVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    private init() {
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
        canCheckForUpdates = controller.updater.canCheckForUpdates
        // KVO may call back on any thread: hop to the main actor (the updater is a singleton).
        observation = controller.updater.observe(\.canCheckForUpdates, options: [.new]) { _, _ in
            Task { @MainActor in
                let shared = AppUpdater.shared
                shared.canCheckForUpdates = shared.controller.updater.canCheckForUpdates
            }
        }
    }

    func checkForUpdates() {
        controller.checkForUpdates(nil)
    }
}
