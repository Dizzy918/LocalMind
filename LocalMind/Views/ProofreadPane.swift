import AppKit
import SwiftUI

/// A text to write in, with what could be changed underlined. A TextEditor
/// has no way to say which words are meant.
struct ProofreadPane: NSViewRepresentable {
    @Binding var text: String
    let edits: [Proofreading.Edit]
    @Binding var selected: UUID?
    let isEditable: Bool
    let takesFocus: Bool

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        let view = ProofreadTextView(frame: .zero)
        view.isVerticallyResizable = true
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        scroll.documentView = view
        let coordinator = context.coordinator
        // What's underlined is drawn by its layout manager.
        _ = view.layoutManager
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 5
        view.defaultParagraphStyle = style
        view.typingAttributes = [.font: NSFont.systemFont(ofSize: 16), .foregroundColor: NSColor.labelColor, .paragraphStyle: style]
        view.font = .systemFont(ofSize: 16)
        view.textColor = .labelColor
        view.drawsBackground = false
        view.isRichText = false
        view.allowsUndo = true
        view.usesFindBar = true
        // The Mac's own red lines would be under the same words.
        view.isContinuousSpellCheckingEnabled = false
        view.isGrammarCheckingEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.textContainerInset = NSSize(width: 18, height: 18)
        view.delegate = coordinator
        view.setAccessibilityLabel("Text to proofread")
        coordinator.view = view
        if takesFocus {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak view] in view?.window?.makeFirstResponder(view) }
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.pane = self
        context.coordinator.show()
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var pane: ProofreadPane
        weak var view: NSTextView?
        private var painted: (edits: [Proofreading.Edit], selected: UUID?)?
        private var isSetting = false

        init(_ pane: ProofreadPane) { self.pane = pane }

        func show() {
            guard let view else { return }
            view.isEditable = pane.isEditable
            if view.string != pane.text { change(view, to: pane.text) }
            guard painted?.edits != pane.edits || painted?.selected != pane.selected else { return }
            let isNew = painted?.selected != pane.selected
            painted = (pane.edits, pane.selected)
            paint()
            if isNew, let edit = pane.edits.first(where: { $0.id == pane.selected }), NSMaxRange(edit.range) <= (view.string as NSString).length {
                view.scrollRangeToVisible(edit.range)
            }
        }

        /// Only what's different, as if it had been typed, so that ⌘Z takes a
        /// correction back and the rest stays where it was.
        private func change(_ view: NSTextView, to text: String) {
            let old = Array(view.string.utf16), new = Array(text.utf16)
            var start = 0
            while start < old.count, start < new.count, old[start] == new[start] { start += 1 }
            var end = 0
            while end < old.count - start, end < new.count - start, old[old.count - 1 - end] == new[new.count - 1 - end] { end += 1 }
            // Not through the middle of an emoji.
            while start > 0, UTF16.isTrailSurrogate(start < old.count ? old[start] : 0) || UTF16.isTrailSurrogate(start < new.count ? new[start] : 0) { start -= 1 }
            while end > 0, UTF16.isTrailSurrogate(old[old.count - end]) { end -= 1 }
            let range = NSRange(location: start, length: old.count - end - start)
            let words = (text as NSString).substring(with: NSRange(location: start, length: new.count - end - start))
            isSetting = true
            defer { isSetting = false }
            view.breakUndoCoalescing()
            if view.shouldChangeText(in: range, replacementString: words) {
                view.textStorage?.replaceCharacters(in: range, with: NSAttributedString(string: words, attributes: view.typingAttributes))
                view.didChangeText()
            }
            view.breakUndoCoalescing()
            painted = nil
        }

        private func paint() {
            guard let view, let layout = view.layoutManager else { return }
            let length = (view.string as NSString).length
            let whole = NSRange(location: 0, length: length)
            for key in [NSAttributedString.Key.underlineStyle, .underlineColor, .backgroundColor] {
                layout.removeTemporaryAttribute(key, forCharacterRange: whole)
            }
            for edit in pane.edits where NSMaxRange(edit.range) <= length {
                let color = NSColor(ProofreadView.look(of: ProofreadDesk.kind(of: edit)).color)
                layout.addTemporaryAttributes([
                    .underlineStyle: NSUnderlineStyle.thick.rawValue, .underlineColor: color,
                    .backgroundColor: color.withAlphaComponent(edit.id == pane.selected ? 0.25 : 0.07)
                ], forCharacterRange: edit.range)
            }
        }

        func textDidChange(_ notification: Notification) {
            guard let view else { return }
            painted = nil
            if !isSetting { pane.text = view.string }
        }

        /// A click on an underlined word shows what's said about it.
        func textViewDidChangeSelection(_ notification: Notification) {
            guard let view, !isSetting else { return }
            let place = view.selectedRange()
            guard place.length == 0, view.string == pane.text,
                  let edit = pane.edits.first(where: { $0.range.location <= place.location && place.location < NSMaxRange($0.range) }),
                  edit.id != pane.selected else { return }
            DispatchQueue.main.async { self.pane.selected = edit.id }
        }
    }
}

/// Leaves files dropped on it to the window, which reads them: they were
/// written into the text as a path.
private final class ProofreadTextView: NSTextView {
    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        super.acceptableDragTypes.filter { $0 != .fileURL && $0.rawValue != "NSFilenamesPboardType" && $0 != .URL }
    }
}
