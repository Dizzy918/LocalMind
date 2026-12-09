//
//  SaveFailureReporter.swift
//  LocalMind
//
//  Saves happen in the background. One that failed (the disk full, the data
//  folder not writable) used to go only to the log, and the user found out
//  when a chat was missing after a relaunch. Now the first failure in a
//  while is shown in an alert.
//

import AppKit

@MainActor
final class SaveFailureReporter {
    static let shared = SaveFailureReporter()

    /// One alert at most in this long, so a run of failing saves is one alert.
    nonisolated static let quietPeriod: TimeInterval = 600

    private var lastShown: Date?

    /// Safe from any thread or queue.
    nonisolated static func report(_ error: Error) {
        let message = error.localizedDescription
        Task { @MainActor in shared.present(message) }
    }

    nonisolated static func shouldShow(lastShown: Date?, now: Date) -> Bool {
        guard let lastShown else { return true }
        return now.timeIntervalSince(lastShown) >= quietPeriod
    }

    private func present(_ message: String, now: Date = Date()) {
        guard Self.shouldShow(lastShown: lastShown, now: now) else { return }
        lastShown = now
        // Tests make saves fail on purpose; a modal alert would hang them.
        guard NSClassFromString("XCTestCase") == nil else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "LocalMind couldn\u{2019}t save your changes"
        alert.informativeText = """
            \(message)

            Changes since then may be lost when LocalMind quits. Free up space on your Mac; \
            Settings \u{2192} Data shows where LocalMind keeps its files.
            """
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}
