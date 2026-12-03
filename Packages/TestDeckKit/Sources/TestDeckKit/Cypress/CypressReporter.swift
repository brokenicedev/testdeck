import Foundation

/// TestDeck's own Cypress (mocha) reporter: a line on stdout as soon as a test ends, and the
/// results of every spec in a JSON file. Cypress's JUnit reporter writes only when a spec ends,
/// so a long spec showed nothing until the very end.
public enum CypressReporter {
    public static let fileName = "testdeck-reporter.js"
    public static let prefix = "##testdeck "

    /// One event printed by the reporter.
    public struct Event: Decodable, Sendable, Equatable {
        public enum Kind: String, Decodable, Sendable { case spec, test, specEnd }
        public var event: Kind
        public var file: String?
        public var fullTitle: String?
        public var state: String?
        public var durationMs: Double?
        public var error: ErrorInfo?
    }

    public struct ErrorInfo: Codable, Sendable, Equatable {
        public var message: String?
        public var stack: String?
    }

    struct SpecFile: Decodable {
        struct Test: Decodable {
            var fullTitle: String
            var state: String
            var durationMs: Double?
            var error: ErrorInfo?
        }
        var file: String
        var tests: [Test]
    }

    /// The event of an output line, nil for any other line.
    public static func event(line: Substring) -> Event? {
        let text = line.drop { $0 == " " || $0 == "\t" }
        guard text.hasPrefix(prefix) else { return nil }
        return try? JSONDecoder().decode(Event.self, from: Data(text.dropFirst(prefix.count).utf8))
    }

    /// A test event as a one-test spec result, for `CypressResults.outcomes`.
    public static func result(of event: Event) -> CypressJUnit.SpecResult? {
        guard event.event == .test, let file = event.file, let title = event.fullTitle, let state = event.state else { return nil }
        return CypressJUnit.SpecResult(file: file, cases: [testCase(title: title, state: state, duration: event.durationMs, error: event.error)])
    }

    /// The line the console shows for an event, nil when it shows nothing.
    public static func consoleLine(_ event: Event) -> String? {
        guard event.event == .test, let title = event.fullTitle else { return nil }
        let duration = event.durationMs.map { " (\(Int($0)) ms)" } ?? ""
        switch event.state {
        case "passed": return "  ✓ \(title)\(duration)"
        case "failed":
            let message = event.error?.message?.split(separator: "\n").first.map { "\n      " + $0 } ?? ""
            return "  ✗ \(title)\(duration)\(message)"
        default: return "  - \(title) (skipped)"
        }
    }

    /// Every results-*.json in `directory`, in the order they were written.
    public static func load(directory: URL) -> [CypressJUnit.SpecResult] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" && $0.lastPathComponent.hasPrefix("results-") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .compactMap { (try? Data(contentsOf: $0)).flatMap(parse) }
    }

    public static func parse(_ data: Data) -> CypressJUnit.SpecResult? {
        guard let spec = try? JSONDecoder().decode(SpecFile.self, from: data) else { return nil }
        return CypressJUnit.SpecResult(file: spec.file, cases: spec.tests.map {
            testCase(title: $0.fullTitle, state: $0.state, duration: $0.durationMs, error: $0.error)
        })
    }

    static func testCase(title: String, state: String, duration: Double?, error: ErrorInfo?) -> CypressJUnit.Case {
        let status: CypressOutcome.Status = switch state {
        case "passed": .passed
        case "failed": .failed
        default: .pending
        }
        let message = error?.message.map { $0.split(separator: "\n").first.map(String.init) ?? $0 }
        return CypressJUnit.Case(fullTitle: title, status: status, durationMs: duration, message: message,
                                 details: error?.stack ?? error?.message)
    }

    /// Writes the reporter into `directory` and returns its path.
    public static func install(in directory: URL) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(fileName)
        try script.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// Runs inside Cypress's own Node: no dependencies.
    public static let script = #"""
    // TestDeck's Cypress reporter: one line per test as soon as it ends, and the results of
    // every spec in a JSON file. Written by TestDeck for each run; no dependencies.
    'use strict'
    const fs = require('fs')
    const path = require('path')

    const PREFIX = '##testdeck '

    function TestDeckReporter(runner, options) {
      const dir = (options && options.reporterOptions && options.reporterOptions.output) || process.cwd()
      const emit = (event) => process.stdout.write(PREFIX + JSON.stringify(event) + '\n')
      const fileOf = () => (runner.suite && runner.suite.file) || ''
      const fullTitle = (t) => typeof t.fullTitle === 'function' ? t.fullTitle() : t.title
      const error = (err) => err ? { message: String(err.message || err), stack: err.stack ? String(err.stack) : undefined } : undefined
      const record = (test, state, err) => ({
        file: fileOf(), fullTitle: fullTitle(test), state,
        durationMs: typeof test.duration === 'number' ? test.duration : undefined, error: error(err),
      })
      const done = new Map()
      const hookFailures = new Map()
      const report = (test, state, err) => {
        const r = record(test, state, err)
        done.set(r.fullTitle, r)
        emit(Object.assign({ event: 'test' }, r))
      }

      runner.on('start', () => emit({ event: 'spec', file: fileOf() }))
      runner.on('pass', (test) => report(test, 'passed'))
      runner.on('pending', (test) => report(test, 'pending'))
      runner.on('fail', (runnable, err) => {
        const isHook = runnable.type === 'hook' || /^"(before|after) (all|each)" hook/.test(String(runnable.title || ''))
        if (!isHook) return report(runnable, 'failed', err)
        // A hook failed: the test it ran for fails, the rest of its suite does not run.
        const hook = String(runnable.title || 'hook').replace(/ for ".*"$/, '')
        const message = hook + ' failed: ' + (err && err.message ? err.message : String(err))
        const failure = { message, stack: err && err.stack ? String(err.stack) : undefined }
        const suite = runnable.parent
        if (suite) hookFailures.set(suite, hook)
        const named = /for "(.*)"$/.exec(String(runnable.title || ''))
        const tests = (suite && suite.tests) || []
        const current = runnable.ctx && runnable.ctx.currentTest
        const target = (named && tests.find((t) => t.title === named[1])) ||
          (current && current !== runnable && current.title !== runnable.title ? current : undefined)
        if (target) report(target, 'failed', failure)
      })
      runner.on('end', () => {
        const results = []
        const walk = (suite, failedHook) => {
          const hook = hookFailures.get(suite) || failedHook
          for (const t of suite.tests || []) {
            const r = done.get(fullTitle(t))
            results.push(r || record(t, 'skipped', hook ? { message: 'Not run: ' + hook + ' failed' } : undefined))
          }
          for (const s of suite.suites || []) walk(s, hook)
        }
        if (runner.suite) walk(runner.suite, undefined)
        try {
          fs.mkdirSync(dir, { recursive: true })
          const name = 'results-' + String(Date.now()).padStart(15, '0') + '-' + Math.random().toString(36).slice(2, 8) + '.json'
          fs.writeFileSync(path.join(dir, name), JSON.stringify({ file: fileOf(), tests: results }))
        } catch (e) {
          process.stderr.write('TestDeck reporter: ' + e.message + '\n')
        }
        emit({ event: 'specEnd', file: fileOf() })
      })
    }

    module.exports = TestDeckReporter

    """#
}
