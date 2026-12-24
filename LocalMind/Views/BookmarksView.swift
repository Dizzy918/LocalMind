import SwiftUI

extension Notification.Name {
    /// File → Bookmarks…
    static let showBookmarks = Notification.Name("LocalMind.showBookmarks")
}

extension EnvironmentValues {
    /// Bookmarks an answer, or takes its bookmark off. nil where answers
    /// aren't kept.
    @Entry var toggleBookmark: ((UUID) -> Void)?
}

/// An answer kept to come back to, with the chat it's in.
nonisolated struct BookmarkedAnswer: Identifiable, Equatable {
    let id: UUID
    let conversationID: UUID
    let chat: String
    let emoji: String
    let question: String
    let answer: String
    let date: Date

    /// Every bookmarked answer in `conversations`, the newest first.
    static func all(in conversations: [Conversation]) -> [BookmarkedAnswer] {
        conversations.flatMap { conversation in
            conversation.messages.enumerated().compactMap { index, message -> BookmarkedAnswer? in
                guard message.isBookmarked == true else { return nil }
                let question = conversation.messages[..<index].last { $0.role == .user }?.content ?? ""
                return BookmarkedAnswer(
                    id: message.id, conversationID: conversation.id, chat: conversation.title, emoji: conversation.displayEmoji,
                    question: ComposerAttachment.split(question).text, answer: message.content, date: message.timestamp
                )
            }
        }
        .sorted { $0.date > $1.date }
    }

    func matches(_ query: String) -> Bool {
        query.split(whereSeparator: \.isWhitespace).allSatisfy { word in
            [chat, question, answer].contains { $0.localizedStandardContains(word) }
        }
    }
}

struct BookmarksCommandReceiver: ViewModifier {
    let dataStore: DataStore
    @State private var isShown = false
    @Environment(\.controlActiveState) private var controlActiveState

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .showBookmarks)) { _ in
                guard controlActiveState == .key else { return }
                isShown = true
            }
            .sheet(isPresented: $isShown) {
                BookmarksView(dataStore: dataStore) { isShown = false }
            }
    }
}

struct BookmarksView: View {
    let dataStore: DataStore
    let close: () -> Void
    @State private var query = ""

    var body: some View {
        let all = BookmarkedAnswer.all(in: dataStore.conversationsForActiveProfile(includeArchived: true))
        let shown = all.filter { $0.matches(query) }
        VStack(spacing: 0) {
            HStack {
                Text("Bookmarks")
                    .font(AppTheme.Typography.title)
                    .foregroundStyle(AppTheme.Colors.textPrimary)
                Spacer()
                if !all.isEmpty {
                    TextField("Search", text: $query)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 200)
                }
                Button("Done", action: close).keyboardShortcut(.cancelAction)
            }
            .padding(AppTheme.Spacing.lg)
            Divider().overlay(AppTheme.Colors.divider)
            if shown.isEmpty {
                ContentUnavailableView(
                    all.isEmpty ? "No bookmarks yet" : "Nothing found",
                    systemImage: "bookmark",
                    description: Text(all.isEmpty ? "Point at an answer and click Bookmark to keep it here." : "No bookmarked answer has \u{201C}\(query)\u{201D}.")
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: AppTheme.Spacing.md) {
                        ForEach(shown) { bookmark in
                            BookmarkCard(bookmark: bookmark, open: { open(bookmark) }, remove: { remove(bookmark) })
                        }
                    }
                    .padding(AppTheme.Spacing.lg)
                }
            }
        }
        .frame(width: 640, height: 520)
        .background(AppTheme.Colors.backgroundPrimary)
    }

    private func open(_ bookmark: BookmarkedAnswer) {
        close()
        PendingChatFind.messages[bookmark.conversationID] = bookmark.id
        NotificationCenter.default.post(name: .openConversation, object: bookmark.conversationID)
        // For the chat that's open already.
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .findInConversation, object: bookmark.conversationID)
        }
    }

    private func remove(_ bookmark: BookmarkedAnswer) {
        guard var chat = dataStore.conversations.first(where: { $0.id == bookmark.conversationID }),
              let index = chat.messages.firstIndex(where: { $0.id == bookmark.id }) else { return }
        chat.messages[index].isBookmarked = nil
        dataStore.saveConversation(chat)
    }
}

private struct BookmarkCard: View {
    let bookmark: BookmarkedAnswer
    let open: () -> Void
    let remove: () -> Void
    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            HStack(spacing: AppTheme.Spacing.xs) {
                Text("\(bookmark.emoji)  \(bookmark.chat)").lineLimit(1)
                Text("·")
                Text(bookmark.date.formatted(.relative(presentation: .named)))
                Spacer()
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(bookmark.answer, forType: .string)
                }
                Button("Remove", action: remove)
            }
            .buttonStyle(.roomy)
            .font(AppTheme.Typography.captionSecondary)
            .foregroundStyle(AppTheme.Colors.textTertiary)
            Button(action: open) {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                    if !bookmark.question.isEmpty {
                        Text(bookmark.question)
                            .font(AppTheme.Typography.callout.weight(.semibold))
                            .foregroundStyle(AppTheme.Colors.textPrimary)
                            .lineLimit(2)
                    }
                    Text(MarkdownPlainText.convert(String(bookmark.answer.prefix(1000))))
                        .font(AppTheme.Typography.callout)
                        .foregroundStyle(AppTheme.Colors.textSecondary)
                        .lineLimit(5)
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Show it in its chat")
        }
        .padding(AppTheme.Spacing.md)
        .background {
            RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadius)
                .fill(isHovered ? AppTheme.Colors.hover : AppTheme.Colors.backgroundSecondary)
                .overlay { RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadius).stroke(AppTheme.Colors.border, lineWidth: 1) }
        }
        .onHover { isHovered = $0 }
    }
}
