//
//  AppLifecycle.swift
//  LocalMind
//
//  How the app opens and closes, beyond what SwiftUI does on its own.
//

import AppKit

/// Remembers the main window's size and place across launches.
///
/// SwiftUI only restores a window's frame as part of state restoration, which
/// the app turns off (`NSQuitAlwaysKeepsWindows`, see LocalMindApp.init) so a
/// launch always produces a window. With it off, every launch opened at the
/// default size in the middle of the screen — and SwiftUI then saved that
/// default over its own record of the last frame. An AppKit autosave name
/// doesn't help: SwiftUI gives the window its own and places it after the
/// view attaches. So the frame is kept here: saved whenever the window moves,
/// resizes or closes, and put back once, after SwiftUI's placement.
@MainActor
enum MainWindowFrame {
    static let defaultsKey = "mainWindowFrame"

    /// The window whose frame is being remembered. One at a time: a second
    /// main window (⇧⌘N) opens where AppKit puts it.
    private static weak var tracked: NSWindow?
    private static var observers: [NSObjectProtocol] = []

    static func adopt(_ window: NSWindow, defaults: UserDefaults = .standard) {
        if let tracked, tracked === window || tracked.isVisible { return }
        stopTracking()
        tracked = window

        // After SwiftUI has placed the window, or its placement wins.
        DispatchQueue.main.async {
            guard tracked === window else { return }
            if let saved = defaults.string(forKey: defaultsKey) {
                window.setFrame(from: saved)
            }
            let center = NotificationCenter.default
            let save: @Sendable (Notification) -> Void = { _ in
                MainActor.assumeIsolated { saveFrame(to: defaults) }
            }
            observers = [NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.willCloseNotification]
                .map { center.addObserver(forName: $0, object: window, queue: .main, using: save) }
            // Quitting closes no windows, so it gets its own save.
            observers.append(center.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main, using: save))
        }
    }

    private static func saveFrame(to defaults: UserDefaults) {
        // A full-screen frame isn't one to come back to.
        guard let window = tracked, !window.styleMask.contains(.fullScreen) else { return }
        defaults.set(window.frameDescriptor, forKey: defaultsKey)
    }

    /// Lets go of the tracked window. Tests use it: the app hosting the suite
    /// already tracks its own main window.
    static func stopTracking() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        tracked = nil
    }
}

/// Turns SIGTERM into an ordinary quit.
///
/// `kill`, `killall`, launchd and some launchers end a process with SIGTERM,
/// whose default action exits at once — skipping `willTerminate`, so queued
/// conversation, memory and knowledge-base saves never reached the disk, the
/// MCP servers the app spawned kept running, and a half-written answer was
/// lost instead of kept as stopped. Routed through `NSApp.terminate`, it
/// takes the same path as ⌘Q.
enum TerminationSignal {
    nonisolated(unsafe) private static var source: DispatchSourceSignal?

    static func install() {
        guard source == nil else { return }
        signal(SIGTERM, SIG_IGN)
        let signalSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        signalSource.setEventHandler {
            // If something holds the quit up (a modal sheet that never
            // answers), still go: the sender asked for the process to end.
            DispatchQueue.global().asyncAfter(deadline: .now() + 10) { exit(0) }
            MainActor.assumeIsolated { NSApp.terminate(nil) }
        }
        signalSource.resume()
        source = signalSource
    }
}
