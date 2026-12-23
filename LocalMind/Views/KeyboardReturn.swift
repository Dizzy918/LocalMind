//
//  KeyboardReturn.swift
//  LocalMind
//
//  Brings the keyboard back to the message box when what had it has closed.
//  After renaming a chat, cancelling ⌘T, closing the sidebar's search or
//  closing another window, nothing had it, and what was typed next was lost with a beep.
//

import AppKit
import SwiftUI

extension Notification.Name {
    /// Posted when a field that had the keyboard is gone from the key window.
    static let keyboardIsFree = Notification.Name("LocalMind.keyboardIsFree")
}

struct KeyboardReturn: ViewModifier {
    let focusMessageBox: () -> Void
    @State private var place = WindowPlace()

    func body(content: Content) -> some View {
        content
            .background { WindowPlaceView(place: place).accessibilityHidden(true) }
            // Alerts are sheets too.
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEndSheetNotification)) { note in
                takeBack(in: note.object as? NSWindow)
            }
            .onReceive(NotificationCenter.default.publisher(for: .keyboardIsFree)) { _ in
                takeBack(in: NSApp.keyWindow)
            }
            // With a second window closed, the one under it is in front with
            // nothing to type in. Menus, tips and panels are left out.
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
                guard let closing = note.object as? NSWindow, closing.canBecomeMain,
                      closing !== place.view?.window else { return }
                Task {
                    // The next window comes to the front only once it's gone.
                    try? await Task.sleep(for: .milliseconds(100))
                    takeBack(in: NSApp.keyWindow)
                }
            }
    }

    private func takeBack(in closed: NSWindow?) {
        // Every window's chat hears of it.
        guard let closed, place.view?.window === closed else { return }
        Task {
            // What closed may hand the keyboard on itself, or open another.
            try? await Task.sleep(for: .milliseconds(200))
            guard closed.isKeyWindow, closed.attachedSheet == nil, Self.isFree(closed.firstResponder, in: closed) else { return }
            focusMessageBox()
        }
    }

    /// Whether nothing is being typed in. For someone who moves through
    /// buttons and lists with Tab, only when nothing at all is chosen.
    static func isFree(_ responder: NSResponder?, in window: NSWindow, choosesWithTab: Bool = false) -> Bool {
        guard let responder, responder !== window else { return true }
        if responder is NSText || responder is NSTextField { return false }
        return !(choosesWithTab || NSApp.isFullKeyboardAccessEnabled)
    }
}

/// Which window a view is in.
@MainActor
final class WindowPlace {
    weak var view: NSView?
}

private struct WindowPlaceView: NSViewRepresentable {
    let place: WindowPlace

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        place.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) { place.view = view }
}
