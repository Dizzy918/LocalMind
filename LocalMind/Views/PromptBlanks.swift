//
//  PromptBlanks.swift
//  LocalMind
//
//  A saved prompt can leave blanks, "Translate this into {{language}}: …".
//  They used to arrive as plain text to find and select by hand. Now the
//  first is selected when the prompt goes in, so typing fills it, and Tab
//  goes on to the next.
//

import SwiftUI

nonisolated enum PromptBlanks {

    /// The first blank at or after `location`, or from the start again when
    /// there's none after it. In UTF-16, as text views count.
    static func next(in text: String, from location: Int = 0) -> NSRange? {
        guard text.contains("{{"),
              let pattern = try? NSRegularExpression(pattern: #"\{\{[^{}\n]{1,60}\}\}"#) else { return nil }
        let whole = NSRange(location: 0, length: (text as NSString).length)
        let blanks = pattern.matches(in: text, range: whole).map(\.range)
        return blanks.first { $0.location >= location } ?? blanks.first
    }

    /// Selects the next blank of the message box being typed in. False when
    /// it has none.
    @MainActor
    static func selectNext() -> Bool {
        guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView,
              let blank = next(in: editor.string, from: NSMaxRange(editor.selectedRange())) else { return false }
        select(blank, in: editor)
        return true
    }

    /// Selects the first blank of a prompt just put in a message box. The box
    /// has neither the text nor the keyboard yet, so this waits for both.
    @MainActor
    static func selectFirst(of prompt: String) {
        guard next(in: prompt) != nil else { return }
        Task {
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(50))
                guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView,
                      editor.string.hasSuffix(prompt) else { continue }
                // What was typed before the prompt may have blanks of its own.
                let start = (editor.string as NSString).length - (prompt as NSString).length
                if let blank = next(in: editor.string, from: start) { select(blank, in: editor) }
                return
            }
        }
    }

    /// Puts the cursor behind what's in a message box that has just got the
    /// keyboard. macOS selects all of it, so the first letter typed after
    /// Quote in Reply, a suggestion or a draft come back to replaced it.
    @MainActor
    static func moveCursorToEnd() async {
        for _ in 0..<8 {
            if let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.isEditable {
                let length = (editor.string as NSString).length
                if length > 0, editor.selectedRange() == NSRange(location: 0, length: length),
                   next(in: editor.string)?.length != length {
                    let end = NSRange(location: length, length: 0)
                    editor.setSelectedRange(end)
                    editor.scrollRangeToVisible(end)
                    return
                }
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    @MainActor
    private static func select(_ blank: NSRange, in editor: NSTextView) {
        editor.setSelectedRange(blank)
        editor.scrollRangeToVisible(blank)
    }
}

/// Tab in a message box goes to the prompt's next blank, while it has one.
/// Given the keyboard, the box is ready to go on typing in.
struct PromptBlankKeys: ViewModifier {
    let text: String
    let isFocused: Bool

    func body(content: Content) -> some View {
        content.onKeyPress(.tab) {
            guard PromptBlanks.next(in: text) != nil, PromptBlanks.selectNext() else { return .ignored }
            return .handled
        }
        .onChange(of: isFocused) {
            if isFocused { Task { await PromptBlanks.moveCursorToEnd() } }
        }
    }
}
