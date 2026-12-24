//
//  SourcePassages.swift
//  LocalMind
//
//  A source under an answer, and what was used of it. Only pointing at one
//  showed how the passage began, and the document itself couldn't be opened
//  from there: whether an answer said what the document does was hard to check.
//

import AppKit
import SwiftUI

/// An answer outside the chat window, with its sources under it. The bubble,
/// agent teams and pipelines searched the documents too, and never said what
/// they found: it showed only once the answer was opened as a chat.
struct SourcedAnswer: View {
    let text: String
    let sources: [MessageSource]

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            MessageMarkdownView(text: CitationLinks.linking(text, count: sources.count))
                .environment(\.citedSources, sources)
            if !sources.isEmpty, !text.isEmpty { SourcesRow(sources: sources, answer: text) }
        }
    }
}

/// The documents an answer was grounded in.
struct SourcesRow: View {
    let sources: [MessageSource]
    let answer: String

    var body: some View {
        WrappingRow(spacing: 6) {
            Image(systemName: "doc.text.magnifyingglass")
                .accessibilityHidden(true)
                .font(.system(size: 10))
                .foregroundStyle(AppTheme.Colors.textTertiary)
            ForEach(CitedDocument.documents(in: sources, for: answer)) { SourceChip(document: $0) }
        }
    }
}

/// Names a document an answer drew on; a click shows the passages.
struct SourceChip: View {
    let document: CitedDocument

    @State private var isOpen = false

    var body: some View {
        Button { isOpen.toggle() } label: {
            HStack(spacing: 4) {
                if document.isNumbered {
                    Text(document.numbers)
                        .foregroundStyle(AppTheme.Colors.textTertiary)
                }
                Text(document.documentName)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if !document.pages.isEmpty {
                    Text(document.pageNote.dropFirst(2))
                        .foregroundStyle(AppTheme.Colors.textTertiary)
                        .layoutPriority(1)
                }
            }
            .font(.system(size: 10, weight: .medium))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(AppTheme.Colors.backgroundSecondary))
            .foregroundStyle(AppTheme.Colors.textSecondary)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("Show what was used of it")
        .accessibilityLabel("Source: \(document.documentName)\(document.pageNote)")
        .accessibilityHint("Shows the passages the answer drew on")
        .popover(isPresented: $isOpen, arrowEdge: .bottom) {
            SourcePassages(document: document) { isOpen = false }
        }
    }
}

/// The passage a "[2]" in an answer stands for, shown where it was clicked:
/// the sources are at the end of the answer, perhaps far below.
@MainActor
enum PassagePopover {
    static func show(_ number: Int, of sources: [MessageSource]) {
        guard sources.indices.contains(number - 1),
              let window = NSApp.currentEvent?.window ?? NSApp.keyWindow, let view = window.contentView else { return }
        let source = sources[number - 1]
        let document = CitedDocument(
            documentName: source.documentName, webAddress: source.webAddress,
            passages: [.init(number: number, source: source)]
        )
        let popover = NSPopover()
        popover.behavior = .transient
        let content = NSHostingController(rootView: SourcePassages(document: document) { [weak popover] in popover?.close() })
        content.sizingOptions = .preferredContentSize
        popover.contentViewController = content
        var place = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        // Opened from the keyboard or by VoiceOver, the pointer is anywhere.
        if !view.bounds.contains(place) { place = NSPoint(x: view.bounds.midX, y: view.bounds.midY) }
        popover.show(
            relativeTo: NSRect(x: place.x - 6, y: place.y - 8, width: 12, height: 16), of: view,
            preferredEdge: view.isFlipped ? .maxY : .minY
        )
    }
}

private struct SourcePassages: View {
    let document: CitedDocument
    let close: () -> Void

    /// The document as it is now, if it's still there.
    private var stored: KnowledgeDocument? {
        document.passages.first.flatMap { KnowledgeBaseStore.shared.document(for: $0.source) }
    }

    var body: some View {
        let file = stored?.file
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            Text(document.documentName)
                .font(AppTheme.Typography.headline)
                .lineLimit(2)
                .truncationMode(.middle)
            FittingScrollView(maxHeight: 300) {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                    ForEach(document.passages) { passage in
                        row(for: passage, file: file)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let address = ConversationExport.webLink(of: document), let url = URL(string: address) {
                Button("Open Web Page") {
                    NSWorkspace.shared.open(url)
                    close()
                }
                .help(address)
            } else if let note = stored?.noteID {
                // One of the notes had no way to it from here.
                Button("Open Note") {
                    NotificationCenter.default.post(name: .openNote, object: note)
                    close()
                }
            } else if let file {
                HStack {
                    Button("Open File") {
                        NSWorkspace.shared.open(file)
                        close()
                    }
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([file])
                        close()
                    }
                }
            } else if stored == nil {
                Text("It isn’t among your documents any more.")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .controlSize(.small)
        .padding(AppTheme.Spacing.lg)
        .frame(width: 400)
    }

    private func row(for passage: CitedDocument.Passage, file: URL?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(passage.source.page.map { "Passage \(passage.number), \(DocumentPages.word(for: document.documentName)) \($0)" } ?? "Passage \(passage.number)")
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(.secondary)
                Spacer()
                if let page = passage.source.page, let file, file.pathExtension.lowercased() == "pdf" {
                    Button("Show in PDF") {
                        DocumentPageWindow.show(file, page: page, passage: passage.source.passage ?? passage.source.snippet)
                        close()
                    }
                    .accessibilityLabel("Show page \(page) of the PDF")
                }
            }
            // Answers from before whole passages were kept have their start.
            Text(passage.source.passage ?? passage.source.snippet + "…")
                .font(.system(size: 12))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(AppTheme.Spacing.sm)
                .background(RoundedRectangle(cornerRadius: 6).fill(AppTheme.Colors.backgroundSecondary.opacity(0.6)))
        }
    }
}
