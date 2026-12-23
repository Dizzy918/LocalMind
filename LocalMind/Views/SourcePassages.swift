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

/// Names a document an answer drew on; a click shows the passages.
struct SourceChip: View {
    let document: CitedDocument
    /// Whether the answer names its passages by number, "[2]".
    let isNumbered: Bool

    @State private var isOpen = false

    var body: some View {
        Button { isOpen.toggle() } label: {
            HStack(spacing: 4) {
                if isNumbered {
                    Text(document.passages.map { "\($0.number)" }.joined(separator: ", "))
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
        .accessibilityLabel("Source: \(document.label)")
        .accessibilityHint("Shows the passages the answer drew on")
        .popover(isPresented: $isOpen, arrowEdge: .bottom) {
            SourcePassages(document: document) { isOpen = false }
        }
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
                Text(passage.source.page.map { "Passage \(passage.number), page \($0)" } ?? "Passage \(passage.number)")
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(.secondary)
                Spacer()
                if let page = passage.source.page, let file {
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
