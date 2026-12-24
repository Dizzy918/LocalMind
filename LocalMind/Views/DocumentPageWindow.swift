//
//  DocumentPageWindow.swift
//  LocalMind
//
//  A PDF opened at the page a passage is on, with the passage marked.
//  Preview can't be told which page to open.
//

import AppKit
import PDFKit

@MainActor
final class DocumentPageWindow: NSObject, NSWindowDelegate {
    private static var open: [URL: DocumentPageWindow] = [:]

    private let file: URL
    private let window: NSWindow
    private let view = PDFView()
    /// Only in the window; the file isn't changed.
    private var marks: [(PDFPage, PDFAnnotation)] = []
    /// The file's date when it was opened.
    private var modified: Date?

    /// Shows the page, in the PDF's window when it's already open.
    static func show(_ file: URL, page: Int, passage: String) {
        guard let shown = open[file] ?? DocumentPageWindow(file) else {
            // Locked since, or not a PDF any more.
            NSWorkspace.shared.open(file)
            return
        }
        open[file] = shown
        shown.readAgainIfChanged()
        shown.window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        // Once it has its size: before that it scrolls to somewhere else.
        DispatchQueue.main.async { shown.mark(passage, near: page) }
    }

    private init?(_ file: URL) {
        guard let document = PDFDocument(url: file), !document.isLocked else { return nil }
        self.file = file
        modified = DocumentImporter.modified(file.path)
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: min(820, (NSScreen.main?.visibleFrame.height ?? 820) - 60)),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false
        )
        super.init()
        view.document = document
        view.displayMode = .singlePageContinuous
        view.autoScales = true
        window.title = file.lastPathComponent
        window.representedURL = file
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.minSize = NSSize(width: 360, height: 300)
        window.delegate = self
        window.contentView = view
        window.center()
    }

    /// Left open, it went on showing the file as it was, where a passage of
    /// the new version isn't found.
    private func readAgainIfChanged() {
        let now = DocumentImporter.modified(file.path)
        guard now != modified, let document = PDFDocument(url: file), !document.isLocked else { return }
        marks = []
        view.document = document
        modified = now
    }

    private func mark(_ passage: String, near page: Int) {
        guard let document = view.document else { return }
        for (page, annotation) in marks { page.removeAnnotation(annotation) }
        marks = []
        let places = Self.places(of: passage, near: page, in: document)
        for place in places {
            for line in place.lines {
                let annotation = PDFAnnotation(bounds: line, forType: .highlight, withProperties: nil)
                annotation.color = .systemYellow.withAlphaComponent(0.45)
                place.page.addAnnotation(annotation)
                marks.append((place.page, annotation))
            }
        }
        if let first = places.first, let line = first.lines.first {
            // With a little of what comes before it.
            view.go(to: line.insetBy(dx: 0, dy: -60), on: first.page)
        } else if let page = document.page(at: min(page, document.pageCount) - 1) {
            // A scan has no words of its own to mark.
            view.go(to: page)
        }
    }

    /// The lines of the passage on `page`, counted from 1, and on the pages
    /// beside it when it runs over.
    static func places(of passage: String, near page: Int, in document: PDFDocument) -> [(page: PDFPage, lines: [CGRect])] {
        let found = (page - 2...page).compactMap { index -> (page: PDFPage, lines: [CGRect], isWhole: Bool)? in
            guard index >= 0, index < document.pageCount, let page = document.page(at: index),
                  let text = page.string,
                  let place = DocumentPages.range(of: passage, onPage: text) else { return nil }
            let lines = lines(of: place.range, on: page)
            return lines.isEmpty ? nil : (page, lines, place.isWhole)
        }
        let whole = found.filter(\.isWhole).prefix(1)
        return (whole.isEmpty ? found[...] : whole).map { ($0.page, $0.lines) }
    }

    /// The letters' own places, put together line by line. A `PDFSelection`
    /// marks the whole paragraph its words are in, which can be all of a page.
    nonisolated static func lines(of range: NSRange, on page: PDFPage) -> [CGRect] {
        guard let text = page.string as NSString?, NSMaxRange(range) <= text.length else { return [] }
        func isBreak(_ index: Int) -> Bool { [10, 13].contains(text.character(at: index)) }
        // PDFKit gives places to the letters without counting the line breaks
        // in its own text, so a passage was marked further along with every
        // line above it. Where the first break is tells whether it does here:
        // the letter after it is on another line, a break itself is nowhere.
        var skipsBreaks = false
        if let first = (1..<max(1, text.length)).first(where: isBreak) {
            let before = page.characterBounds(at: first - 1), at = page.characterBounds(at: first)
            skipsBreaks = at.height > 0 && abs(at.midY - before.midY) > max(at.height, before.height) / 2
        }
        var breaks = skipsBreaks ? (0..<range.location).filter(isBreak).count : 0

        var lines: [CGRect] = []
        var missing = 0
        for index in range.location..<NSMaxRange(range) {
            if isBreak(index) {
                if skipsBreaks { breaks += 1 }
                continue
            }
            let letter = page.characterBounds(at: index - breaks)
            // The first letters of a line can come with the way back from the
            // end of the last one, as wide as the page.
            guard letter.size.height > 0, letter.size.width > 0, letter.width < letter.height * 4 else {
                if missing > 0 || text.character(at: index) != 32 { missing += 1 }
                continue
            }
            if let line = lines.last, abs(line.midY - letter.midY) < max(line.height, letter.height) / 2 {
                lines[lines.count - 1] = line.union(letter)
            } else {
                // They have a place in front of the first one that's right.
                let room = min(letter.width * CGFloat(min(missing, 12)), max(0, letter.minX - page.bounds(for: .cropBox).minX))
                lines.append(CGRect(x: letter.minX - room, y: letter.minY, width: letter.width + room, height: letter.height))
            }
            missing = 0
        }
        return lines.map { $0.insetBy(dx: -1, dy: 0) }
    }

    func windowWillClose(_ notification: Notification) {
        // Once it's done closing.
        DispatchQueue.main.async { Self.open[self.file] = nil }
    }
}
