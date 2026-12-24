import SwiftUI

/// The questions of a chat, to go back to one. In a long chat an answer from
/// an hour ago was found by scrolling, or by a word of it one remembered.
nonisolated struct ChatOutline: Equatable, Sendable {
    struct Entry: Equatable, Identifiable, Sendable {
        /// The question's message.
        let id: UUID
        let number: Int
        let question: String
        /// How its answer begins.
        let answer: String
    }

    var entries: [Entry] = []

    /// Fewer than this are on the screen anyway.
    static let fewest = 3

    static func isWorthShowing(for messages: [ChatMessage]) -> Bool {
        var count = 0
        for message in messages where message.role == .user {
            count += 1
            if count >= fewest { return true }
        }
        return false
    }

    init(_ messages: [ChatMessage]) {
        for (index, message) in messages.enumerated() where message.role == .user {
            let parts = ComposerAttachment.split(message.content)
            let typed = Self.line(of: parts.text)
            let files = parts.attachments.map(\.name).joined(separator: ", ")
            let reply = messages[(index + 1)...].first { $0.role != .tool }
            entries.append(Entry(
                id: message.id, number: entries.count + 1,
                question: !typed.isEmpty ? typed : !files.isEmpty ? files : "Picture",
                answer: reply?.role == .assistant ? Self.line(of: reply?.content ?? "") : ""
            ))
        }
    }

    /// Those with every word of `search`, wherever in them.
    func matching(_ search: String) -> [Entry] {
        let words = search.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return entries }
        return entries.filter { entry in
            let text = entry.question + " " + entry.answer
            return words.allSatisfy { text.localizedStandardContains($0) }
        }
    }

    /// The beginning of a text in one line, without Markdown's marks.
    static func line(of text: String) -> String {
        let words = text.strippingThinkBlocks.prefix(600).components(separatedBy: .newlines)
            // A table's cells in a row say little.
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("|") }
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "#>*-_`| \t")) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .replacingOccurrences(of: "**", with: "")
        return words.count > 160 ? words.prefix(160) + "…" : words
    }
}

/// In the chat's header once there are a few questions.
struct ChatOutlineButton: View {
    let messages: [ChatMessage]
    let jump: (UUID) -> Void

    @State private var isShown = false

    var body: some View {
        if ChatOutline.isWorthShowing(for: messages) {
            Button { isShown = true } label: {
                Image(systemName: "list.bullet")
                    .font(.system(size: 14))
                    .foregroundStyle(AppTheme.Colors.textTertiary)
            }
            .buttonStyle(.roomy)
            .help("The questions in this chat")
            .accessibilityLabel("Questions in this chat")
            .popover(isPresented: $isShown, arrowEdge: .bottom) {
                ChatOutlineList(outline: ChatOutline(messages)) { id in
                    isShown = false
                    jump(id)
                }
            }
        }
    }
}

private struct ChatOutlineList: View {
    let outline: ChatOutline
    let choose: (UUID) -> Void

    @State private var search = ""
    @FocusState private var isSearching: Bool

    var body: some View {
        let found = outline.matching(search)
        VStack(alignment: .leading, spacing: 0) {
            if outline.entries.count > 8 {
                TextField("Find a question", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .focused($isSearching)
                    .onSubmit { if let first = found.first { choose(first.id) } }
                    .padding(AppTheme.Spacing.md)
                    .onAppear { isSearching = true }
                Divider().overlay(AppTheme.Colors.divider)
            }
            if found.isEmpty {
                Text("No question with these words.")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.Colors.textSecondary)
                    .padding(AppTheme.Spacing.lg)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(found) { entry in Row(entry: entry) { choose(entry.id) } }
                }
                .padding(AppTheme.Spacing.sm)
            }
            // The newest are the likeliest to be wanted.
            .defaultScrollAnchor(.bottom)
            .frame(maxHeight: 380)
            .fixedSize(horizontal: false, vertical: found.count < 7)
        }
        .frame(width: 360)
    }

    private struct Row: View {
        let entry: ChatOutline.Entry
        let choose: () -> Void
        @State private var isHovered = false

        var body: some View {
            Button(action: choose) {
                HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.sm) {
                    Text("\(entry.number)")
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(AppTheme.Colors.textTertiary)
                        .monospacedDigit()
                        .frame(width: 22, alignment: .trailing)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.question)
                            .font(AppTheme.Typography.callout)
                            .foregroundStyle(AppTheme.Colors.textPrimary)
                            .lineLimit(2)
                        if !entry.answer.isEmpty {
                            Text(entry.answer)
                                .font(AppTheme.Typography.caption)
                                .foregroundStyle(AppTheme.Colors.textSecondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 6)
                .padding(.horizontal, AppTheme.Spacing.sm)
                .background(RoundedRectangle(cornerRadius: 6).fill(isHovered ? AppTheme.Colors.backgroundTertiary : .clear))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { isHovered = $0 }
            .accessibilityLabel("Question \(entry.number): \(entry.question)")
        }
    }
}
