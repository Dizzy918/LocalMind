//
//  AnswerInserter.swift
//  LocalMind
//
//  Puts the bubble's answer where the user was typing, in whichever app
//  that is: the reply in the mail it's for, without copying and going back.
//

import AppKit

@MainActor
enum AnswerInserter {
    /// The app the bubble was opened over.
    private static var opened: NSRunningApplication?

    private static let own = ProcessInfo.processInfo.processIdentifier

    /// Called as the bubble opens.
    static func noteApp() {
        guard let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != own else { return }
        opened = front
    }

    /// The one in front. The bubble comes up without bringing LocalMind
    /// forward, so that's the user's, unless they've been picking files.
    static var app: NSRunningApplication? {
        noteApp()
        return opened?.isTerminated == true ? nil : opened
    }

    /// Whether macOS lets LocalMind press ⌘V in other apps. Asks for it the
    /// first time.
    static func isAllowed() -> Bool {
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    /// Pastes `text` in `app`, and puts back what had been copied.
    static func insert(_ text: String, in app: NSRunningApplication) async {
        let board = NSPasteboard.general
        let before = contents(of: board)
        board.clearContents()
        board.setString(text, forType: .string)
        let ours = board.changeCount
        app.activate()
        // For its window to have the keyboard again, and the keys the button
        // was pressed with to be let go of.
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(50))
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier,
               NSEvent.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]) { break }
        }
        try? await Task.sleep(for: .milliseconds(100))
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else { return }
        let source = CGEventSource(stateID: .combinedSessionState)
        for isDown in [true, false] {
            // 9 is the V key.
            let event = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: isDown)
            event?.flags = .maskCommand
            event?.post(tap: .cghidEventTap)
        }
        // The app reads it in its own time. Something copied meanwhile stays.
        try? await Task.sleep(for: .seconds(1))
        guard board.changeCount == ours, !before.isEmpty else { return }
        board.clearContents()
        board.writeObjects(before)
    }

    /// Copies of what's there, which is gone once the pasteboard is cleared.
    static func contents(of board: NSPasteboard) -> [NSPasteboardItem] {
        (board.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) { copy.setData(data, forType: type) }
            }
            return copy
        }
    }
}
