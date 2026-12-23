//
//  DocumentTextView.swift
//  LocalMind
//
//  The text LocalMind read in a document. A scan read badly, or a page saved
//  with only its menu, gave poor answers with nothing to show why.
//

import AppKit
import SwiftUI

struct DocumentTextView: View {
    let document: KnowledgeDocument
    let text: String
    /// Words to come to at once.
    var finding = ""
    let onClose: () -> Void

    @State private var search = ""
    @State private var matches: [NSRange] = []
    @State private var current = 0

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(document.name)
                        .font(AppTheme.Typography.headline)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("What LocalMind read in it: \(Self.wordCount(text).formatted()) words")
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if !search.isEmpty {
                    Text(matches.isEmpty ? "Not found" : "\(current + 1) of \(matches.count)")
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                TextField("Find in text", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 180)
                    .onSubmit { if !matches.isEmpty { current = (current + 1) % matches.count } }
                    .help("Return goes to the next match")
            }
            PlainTextPane(text: text, shown: matches.indices.contains(current) ? matches[current] : nil)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            HStack {
                Button("Copy All") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
                Spacer()
                Button("Done", action: onClose)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(AppTheme.Spacing.lg)
        .frame(width: 680, height: 560)
        .onAppear { search = finding }
        .onChange(of: search) {
            matches = Self.matches(of: search, in: text)
            current = 0
        }
    }

    nonisolated static func wordCount(_ text: String) -> Int {
        var count = 0
        // Chinese and Japanese don't put spaces between theirs.
        text.enumerateSubstrings(in: text.startIndex..., options: [.byWords, .substringNotRequired]) { _, _, _, _ in count += 1 }
        return count
    }

    /// Where `search` is, whatever its case and accents; the first thousand.
    nonisolated static func matches(of search: String, in text: String) -> [NSRange] {
        guard !search.isEmpty else { return [] }
        let text = text as NSString
        var found: [NSRange] = []
        var rest = NSRange(location: 0, length: text.length)
        while found.count < 1000 {
            let match = text.range(of: search, options: [.caseInsensitive, .diacriticInsensitive], range: rest)
            guard match.location != NSNotFound, match.length > 0 else { break }
            found.append(match)
            rest = NSRange(location: NSMaxRange(match), length: text.length - NSMaxRange(match))
        }
        return found
    }
}

/// Text to read, select and copy. A SwiftUI Text of a whole book takes
/// seconds to lay out.
private struct PlainTextPane: NSViewRepresentable {
    let text: String
    let shown: NSRange?

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        if let view = scroll.documentView as? NSTextView {
            view.isEditable = false
            view.font = .systemFont(ofSize: 13)
            view.textColor = .labelColor
            view.textContainerInset = NSSize(width: 10, height: 10)
            view.string = text
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView else { return }
        if view.string != text { view.string = text }
        guard shown != context.coordinator.shown else { return }
        context.coordinator.shown = shown
        guard let shown, NSMaxRange(shown) <= (view.string as NSString).length else { return }
        view.setSelectedRange(shown)
        view.scrollRangeToVisible(shown)
        view.showFindIndicator(for: shown)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var shown: NSRange?
    }
}
