//
//  SelectedText.swift
//  LocalMind
//
//  The words selected in an answer, for replying to just those. Quote in
//  Reply took the whole message, however long, when the question was about
//  one sentence of it.
//

import AppKit
import SwiftUI

@MainActor
enum SelectedText {
    /// What's selected in text that is only read; nil for nothing, and for
    /// the message box.
    static func current() -> String? { current(in: NSApp.keyWindow) }

    static func current(in window: NSWindow?) -> String? {
        guard let view = window?.firstResponder as? NSTextView, !view.isEditable else { return nil }
        let range = view.selectedRange()
        guard range.length > 0, NSMaxRange(range) <= (view.string as NSString).length else { return nil }
        let text = (view.string as NSString).substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// `selection` when it's from `message`, as it reads on screen.
    nonisolated static func part(_ selection: String?, of message: ChatMessage) -> String? {
        guard let selection else { return nil }
        // Bullets and line breaks differ between the screen and the source.
        func words(_ text: String) -> String {
            text.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
        }
        let wanted = words(selection)
        guard !wanted.isEmpty, words(ConversationExport.plainText(of: message)).contains(wanted) else { return nil }
        return selection
    }
}

/// Chat → Quote Selection, in the window it was chosen in.
struct QuoteSelectionReceiver: ViewModifier {
    let quote: (String) -> Void
    @Environment(\.controlActiveState) private var controlActiveState

    func body(content: Content) -> some View {
        content.onReceive(NotificationCenter.default.publisher(for: .quoteSelection)) { _ in
            guard controlActiveState == .key else { return }
            guard let text = SelectedText.current() else {
                NSSound.beep()
                return
            }
            quote(text)
        }
    }
}
