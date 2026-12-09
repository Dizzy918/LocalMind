//
//  MemoryPressureMonitor.swift
//  LocalMind
//

import Foundation
import UserNotifications

@Observable
final class MemoryPressureMonitor {
    static let shared = MemoryPressureMonitor()

    nonisolated enum Level: Int, Comparable, Sendable {
        case normal, warning, critical
        static func < (lhs: Level, rhs: Level) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    private(set) var level: Level = .normal
    /// Called when memory turns critically low; true when it freed memory
    /// (asked Ollama to unload its models), which the notice then says.
    @ObservationIgnored var onCriticalPressure: (() -> Bool)?
    var isUnderPressure: Bool { level != .normal }
    private var source: DispatchSourceMemoryPressure?

    private init() {
        requestNotificationPermission()
        startMonitoring()
    }

    private func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// The level after a pressure event, and whether it's worth telling the
    /// user. The source wasn't listening for `.normal`, so once memory got
    /// tight the app stayed "under pressure" — background polling paused —
    /// until it was relaunched; and every repeat event sent another
    /// notification. Only a rise is announced now.
    nonisolated static func transition(
        from current: Level,
        event: DispatchSource.MemoryPressureEvent
    ) -> (level: Level, announce: Bool) {
        let next: Level
        if event.contains(.critical) {
            next = .critical
        } else if event.contains(.warning) {
            next = .warning
        } else if event.contains(.normal) {
            next = .normal
        } else {
            return (current, false)
        }
        return (next, next > current)
    }

    private func startMonitoring() {
        source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.normal, .warning, .critical],
            queue: .main
        )

        source?.setEventHandler { [weak self] in
            guard let self else { return }
            let event = self.source?.data ?? []
            let (next, announce) = Self.transition(from: self.level, event: event)
            self.level = next
            guard announce else { return }
            switch next {
            case .critical:
                let freed = self.onCriticalPressure?() ?? false
                self.sendNotification(
                    title: "LocalMind — High Memory Usage",
                    body: freed
                        ? "System memory is critically low. LocalMind asked Ollama to free its model's memory and paused background AI polling. The next message loads the model again."
                        : "System memory is critically low. Background AI polling has been paused to reduce resource usage."
                )
            case .warning:
                self.sendNotification(
                    title: "LocalMind — Memory Warning",
                    body: "System memory is getting low. Background AI polling is paused until it recovers."
                )
            case .normal:
                break
            }
        }

        source?.setCancelHandler { [weak self] in
            self?.level = .normal
        }

        source?.resume()
    }

    private func sendNotification(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: "memory-pressure-\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }

    deinit {
        source?.cancel()
    }
}
