import AppKit
import SwiftUI

/// A chapter set like a page of a book. A SwiftUI Text can't say where it is
/// scrolled to or what's selected in it.
struct ReadingPane: NSViewRepresentable {
    let chapter: BookText.Chapter
    let text: NSString
    let headings: [ReadingBook.Heading]
    let marks: [ReadingBook.Mark]
    let jump: (place: Int, id: UUID)?
    let size: CGFloat
    /// The word being read aloud.
    let spoken: NSRange?
    /// The first and last letters shown, counted from the book's first.
    /// Every place of the word being looked for, and the one shown.
    let found: [NSRange]
    let foundNow: NSRange?
    /// The search field keeps the keyboard when the chapter changes.
    let isFinding: Bool
    let moved: (Int, Int) -> Void
    let selected: (NSRange?) -> Void
    /// Space at the end of a chapter, and Shift-Space at its start.
    let turn: (Int) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let coordinator = context.coordinator
        let layout = NSLayoutManager()
        coordinator.storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layout.addTextContainer(container)
        let view = PageTextView(frame: .zero, textContainer: container)
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.isVerticallyResizable = true
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        view.autoresizingMask = [.width]
        view.textContainerInset = NSSize(width: 32, height: 36)
        view.delegate = coordinator
        view.setAccessibilityLabel("Text of the book")
        view.resized = { [weak coordinator] in coordinator?.restore() }
        view.turn = { [weak coordinator] in coordinator?.pane?.turn($0) }

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.documentView = view
        scroll.contentView.postsBoundsChangedNotifications = true
        coordinator.view = view
        coordinator.observer = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main
        ) { [weak coordinator] _ in
            MainActor.assumeIsolated { coordinator?.scrolled() }
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.pane = self
        coordinator.show(self)
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        if let observer = coordinator.observer { NotificationCenter.default.removeObserver(observer) }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        /// The text view doesn't keep it.
        let storage = NSTextStorage()
        var pane: ReadingPane?
        weak var view: PageTextView?
        var observer: (any NSObjectProtocol)?
        private var shown: (chapter: BookText.Chapter, size: CGFloat)?
        private var shownMarks: [ReadingBook.Mark]?
        private var shownFinds: [NSRange] = []
        private var shownFind: NSRange?
        private var shownWord: NSRange?
        private var lastJump: UUID?
        /// The letter to keep at the top when lines break anew.
        private var anchor = 0
        private var isRestoring = false
        private var takesKeyboard = false

        func show(_ pane: ReadingPane) {
            let isNew = shown?.chapter != pane.chapter || shown?.size != pane.size
            if isNew {
                takesKeyboard = !pane.isFinding
                shown = (pane.chapter, pane.size)
                shownMarks = nil
                isRestoring = true
                storage.setAttributedString(Self.page(pane))
                view?.setSelectedRange(NSRange(location: 0, length: 0))
            }
            if shownMarks != pane.marks || shownFinds != pane.found || shownFind != pane.foundNow {
                shownMarks = pane.marks
                shownFinds = pane.found
                shownFind = pane.foundNow
                paint(pane)
            }
            if isNew || shownWord != pane.spoken {
                let last = shownWord
                shownWord = pane.spoken
                follow(pane, after: last)
            }
            if let jump = pane.jump, jump.id != lastJump {
                lastJump = jump.id
                anchor = max(0, jump.place - pane.chapter.range.location)
                restore()
            } else if isNew {
                restore()
            }
        }

        private static func page(_ pane: ReadingPane) -> NSAttributedString {
            func serif(_ size: CGFloat, _ weight: NSFont.Weight) -> NSFont {
                let font = NSFont.systemFont(ofSize: size, weight: weight)
                return font.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: size) } ?? font
            }
            let style = NSMutableParagraphStyle()
            style.lineSpacing = pane.size * 0.35
            style.paragraphSpacing = pane.size * 0.7
            style.hyphenationFactor = 0.4
            let page = NSMutableAttributedString(string: pane.text.substring(with: pane.chapter.range), attributes: [
                .font: serif(pane.size, .regular), .foregroundColor: NSColor.labelColor, .paragraphStyle: style,
            ])
            let words = page.string as NSString
            for heading in pane.headings where NSLocationInRange(heading.start, pane.chapter.range) {
                let style = NSMutableParagraphStyle()
                style.paragraphSpacingBefore = pane.size * 0.8
                style.paragraphSpacing = pane.size
                let line = words.lineRange(for: NSRange(location: heading.start - pane.chapter.range.location, length: 0))
                page.addAttributes([.font: serif(pane.size * (heading.level < 3 ? 1.6 : 1.25), .bold), .paragraphStyle: style], range: line)
            }
            return page
        }

        /// Without setting the page anew.
        private func paint(_ pane: ReadingPane) {
            guard let layout = view?.layoutManager else { return }
            let whole = NSRange(location: 0, length: storage.length)
            layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: whole)
            for mark in pane.marks where mark.length > 0 {
                let part = NSIntersectionRange(mark.range, pane.chapter.range)
                guard part.length > 0 else { continue }
                let color = mark.kind == .highlight ? NSColor.systemYellow.withAlphaComponent(0.38) : NSColor(AppTheme.Colors.accentPrimary).withAlphaComponent(0.16)
                layout.addTemporaryAttribute(
                    .backgroundColor, value: color, forCharacterRange: NSRange(location: part.location - pane.chapter.range.location, length: part.length)
                )
            }
            for range in pane.found {
                let part = NSIntersectionRange(range, pane.chapter.range)
                guard part.length > 0 else { continue }
                layout.addTemporaryAttribute(
                    .backgroundColor, value: NSColor.systemOrange.withAlphaComponent(range == pane.foundNow ? 0.7 : 0.28),
                    forCharacterRange: NSRange(location: part.location - pane.chapter.range.location, length: part.length)
                )
            }
        }

        /// Underlines the word being said, and turns the page when it's off
        /// the screen.
        private func follow(_ pane: ReadingPane, after last: NSRange?) {
            guard let view, let layout = view.layoutManager, let container = view.textContainer, let scroll = view.enclosingScrollView else { return }
            let whole = NSRange(location: 0, length: storage.length)
            layout.removeTemporaryAttribute(.underlineStyle, forCharacterRange: whole)
            layout.removeTemporaryAttribute(.underlineColor, forCharacterRange: whole)
            guard let spoken = pane.spoken else { return }
            let word = NSRange(location: spoken.location - pane.chapter.range.location, length: spoken.length)
            guard word.location >= 0, NSMaxRange(word) <= storage.length else { return }
            layout.addTemporaryAttributes([
                .underlineStyle: NSUnderlineStyle.thick.rawValue, .underlineColor: NSColor(AppTheme.Colors.accentPrimary),
            ], forCharacterRange: word)
            guard !isRestoring else { return }
            func rect(_ range: NSRange) -> NSRect {
                layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil), in: container)
                    .offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)
            }
            let place = rect(word)
            let visible = scroll.contentView.bounds
            // Someone looking something up elsewhere isn't pulled back.
            if let last, last.location >= pane.chapter.range.location, NSMaxRange(last) <= pane.chapter.end,
               !rect(NSRange(location: last.location - pane.chapter.range.location, length: last.length)).intersects(visible) { return }
            guard place.maxY > visible.maxY - 20 || place.minY < visible.minY else { return }
            let most = max(0, view.frame.height - visible.height)
            scroll.contentView.scroll(to: NSPoint(x: 0, y: min(max(0, place.minY - 40), most)))
            scroll.reflectScrolledClipView(scroll.contentView)
        }

        /// Back to the letter that was at the top, once there's a width to
        /// break the lines at.
        func restore() {
            isRestoring = true
            DispatchQueue.main.async { [weak self] in
                guard let self, let view, let layout = view.layoutManager, let container = view.textContainer,
                      let scroll = view.enclosingScrollView, scroll.contentView.bounds.width > 100 else { return }
                layout.ensureLayout(for: container)
                view.sizeToFit()
                var top: CGFloat = 0
                if anchor > 0, storage.length > 0 {
                    let glyphs = layout.glyphRange(forCharacterRange: NSRange(location: min(anchor, storage.length - 1), length: 1), actualCharacterRange: nil)
                    top = layout.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil).minY + view.textContainerOrigin.y - 8
                    // With the lines before it.
                    if let pane, pane.foundNow?.location == anchor + pane.chapter.range.location { top -= scroll.contentView.bounds.height / 3 }
                }
                let most = max(0, view.frame.height - scroll.contentView.bounds.height)
                scroll.contentView.scroll(to: NSPoint(x: 0, y: min(max(0, top), most)))
                scroll.reflectScrolledClipView(scroll.contentView)
                isRestoring = false
                // For Space and the arrow keys.
                if takesKeyboard {
                    takesKeyboard = false
                    view.window?.makeFirstResponder(view)
                }
                scrolled(keepingAnchor: true)
            }
        }

        func scrolled(keepingAnchor: Bool = false) {
            guard !isRestoring, let pane, let view, let layout = view.layoutManager, let container = view.textContainer, storage.length > 0 else { return }
            let visible = view.visibleRect
            guard visible.height > 0 else { return }
            func letter(at y: CGFloat) -> Int {
                layout.characterIndexForGlyph(at: layout.glyphIndex(for: NSPoint(x: 4, y: y - view.textContainerOrigin.y), in: container))
            }
            let first = visible.minY <= view.textContainerInset.height ? 0 : letter(at: visible.minY + 10)
            let isAtEnd = visible.maxY >= view.frame.height - view.textContainerInset.height
            let last = isAtEnd ? storage.length : letter(at: visible.maxY - 10)
            if !keepingAnchor { anchor = first }
            pane.moved(pane.chapter.range.location + (keepingAnchor ? anchor : first), pane.chapter.range.location + last)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let pane, let view else { return }
            let range = view.selectedRange()
            // After the update that may have caused it.
            DispatchQueue.main.async {
                pane.selected(range.length > 0 ? NSRange(location: range.location + pane.chapter.range.location, length: range.length) : nil)
            }
        }
    }
}

/// Keeps a line short enough to read, however wide the window.
final class PageTextView: NSTextView {
    static let widest: CGFloat = 680
    var resized: () -> Void = {}
    var turn: (Int) -> Void = { _ in }

    override func setFrameSize(_ size: NSSize) {
        let isWider = abs(size.width - frame.width) > 0.5
        super.setFrameSize(size)
        guard isWider else { return }
        let side = max(28, ((size.width - Self.widest) / 2).rounded())
        if abs(side - textContainerInset.width) > 0.5 { textContainerInset = NSSize(width: side, height: textContainerInset.height) }
        resized()
    }

    override func keyDown(with event: NSEvent) {
        guard event.charactersIgnoringModifiers == " ", let scroll = enclosingScrollView else { return super.keyDown(with: event) }
        let isBack = event.modifierFlags.contains(.shift)
        let visible = scroll.contentView.bounds
        if isBack {
            if visible.minY <= 1 { turn(-1) } else { scrollPageUp(nil) }
        } else {
            if visible.maxY >= frame.height - 1 { turn(1) } else { scrollPageDown(nil) }
        }
    }
}
