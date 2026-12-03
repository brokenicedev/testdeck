import AppKit
import TestDeckKit
import UserNotifications

/// macOS notification when a run ends while TestDeck is in the background (Watch Mode, long
/// runs). Settings › General can turn it off.
enum RunNotifier {
    static let enabledKey = "notifyRunFinished"

    static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    static func requestAuthorization(then action: (@Sendable () -> Void)? = nil) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            if granted { action?() }
        }
    }

    static func runEnded(_ run: TestRunState, project: String) {
        guard isEnabled, !NSApp.isActive, let body = message(for: run) else { return }
        let id = run.id.uuidString, subtitle = run.title, failed = !run.results.failures.isEmpty
        requestAuthorization {
            let content = UNMutableNotificationContent()
            content.title = project
            content.subtitle = subtitle
            content.body = body
            if failed { content.sound = .default }
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
        }
    }

    static func cypressEnded(_ run: CypressRunState, status: E2ERun.Status, outcomes: [CypressOutcome], project: String) {
        guard isEnabled, !NSApp.isActive, status != .cancelled else { return }
        let passed = outcomes.filter { $0.status == .passed }.count
        let failed = outcomes.filter { $0.status == .failed }.count
        let body: String = switch status {
        case .passed: "✓ \(passed) E2E tests passed"
        case .failed: "✗ \(failed) failed, \(passed) passed"
        default: "Cypress could not run: \(run.detail ?? "see the output")"
        }
        let id = run.id.uuidString, subtitle = "Cypress · " + run.title, sound = status != .passed
        requestAuthorization {
            let content = UNMutableNotificationContent()
            content.title = project
            content.subtitle = subtitle
            content.body = body
            if sound { content.sound = .default }
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
        }
    }

    static func playwrightEnded(_ run: PlaywrightRunState, status: E2ERun.Status, project: String) {
        guard isEnabled, !NSApp.isActive, status != .cancelled else { return }
        let passed = run.outcomes.filter { $0.status == .passed }.count
        let failed = run.outcomes.filter { $0.status == .failed }.count
        let body: String = switch status {
        case .passed: "✓ \(passed) E2E tests passed"
        case .failed: "✗ \(failed) failed, \(passed) passed"
        default: "Playwright could not run: \(run.detail ?? "see the output")"
        }
        let id = run.id.uuidString, subtitle = "Playwright · " + run.title, sound = status != .passed
        requestAuthorization {
            let content = UNMutableNotificationContent()
            content.title = project
            content.subtitle = subtitle
            content.body = body
            if sound { content.sound = .default }
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
        }
    }

    static func jsUnitEnded(_ run: JSUnitRunState, status: E2ERun.Status, project: String) {
        guard isEnabled, !NSApp.isActive, status != .cancelled else { return }
        let passed = run.outcomes.filter { $0.status == .passed }.count
        let failed = run.outcomes.filter { $0.status == .failed }.count
        let body: String = switch status {
        case .passed: "✓ \(passed) tests passed"
        case .failed: failed == 0 ? "✗ \(run.detail ?? "The run failed")" : "✗ \(failed) failed, \(passed) passed"
        default: "\(run.framework.displayName) could not run: \(run.detail ?? "see the output")"
        }
        let id = run.id.uuidString, subtitle = run.framework.displayName + " · " + run.title, sound = status != .passed
        requestAuthorization {
            let content = UNMutableNotificationContent()
            content.title = project
            content.subtitle = subtitle
            content.body = body
            if sound { content.sound = .default }
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
        }
    }

    /// Text of the notification, nil when there is nothing to say (cancelled by the user).
    static func message(for run: TestRunState) -> String? {
        let passed = run.results.count(.passed)
        let failed = run.results.failures.count
        let time = run.duration.map { " in " + $0.formatted(.units(allowed: [.minutes, .seconds], width: .narrow)) } ?? ""
        switch run.status {
        case .passed: return "✓ \(passed) passed\(time)"
        case .failed: return "✗ \(failed) failed, \(passed) passed\(time)"
        case .runnerError(let code): return "The test runner failed (exit code \(code))"
        case .timedOut: return "The run timed out"
        case .couldNotRun(let reason): return "Could not run: \(reason)"
        case .cancelled, .queued, .running: return nil
        }
    }
}
