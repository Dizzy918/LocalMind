import SwiftUI

/// The top of a new chat: a greeting by name instead of a lone icon.
struct HomeHeading: View {
    @Environment(ProfileStore.self) private var profiles: ProfileStore?

    var body: some View {
        VStack(spacing: AppTheme.Spacing.sm) {
            // Asked again as the hours pass: a window left open overnight
            // still said "Good evening".
            TimelineView(.periodic(from: .now, by: 300)) { time in
                Text(Greeting.text(hour: Calendar.current.component(.hour, from: time.date), name: name))
                    .font(.system(size: 34, weight: .semibold, design: .serif))
                    .foregroundStyle(AppTheme.Colors.accentGradient)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            Text("What can I help you with?")
                .font(.system(size: 17))
                .foregroundStyle(AppTheme.Colors.textSecondary)
        }
        .padding(.horizontal, AppTheme.Spacing.xl)
    }

    private var name: String? {
        guard let profile = profiles?.currentProfile, profile.signInMethod != .guest else { return nil }
        return profile.displayName
    }
}

/// The chats last written in, to go on with: a new chat offered only things
/// to begin.
struct RecentChatCards: View {
    let dataStore: DataStore
    /// The chat on screen, which needn't be offered.
    let current: UUID

    var body: some View {
        let recent = dataStore.conversationsForActiveProfile()
            .filter { $0.id != current && !$0.isTemporary }
            .prefix(3)
        if !recent.isEmpty {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                Text("Jump back in")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.Colors.textTertiary)
                HStack(alignment: .top, spacing: AppTheme.Spacing.md) {
                    ForEach(Array(recent)) { RecentChatCard(conversation: $0) }
                }
            }
            .frame(maxWidth: 680)
            .padding(.horizontal, AppTheme.Spacing.xl)
        }
    }
}

private struct RecentChatCard: View {
    let conversation: Conversation
    @State private var isHovered = false

    var body: some View {
        Button {
            NotificationCenter.default.post(name: .openConversation, object: conversation.id)
        } label: {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                HStack(spacing: AppTheme.Spacing.xs) {
                    Text(conversation.displayEmoji)
                    Text(conversation.title)
                        .font(AppTheme.Typography.callout.weight(.medium))
                        .foregroundStyle(AppTheme.Colors.textPrimary)
                        .lineLimit(1)
                }
                Text(snippet)
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(AppTheme.Colors.textSecondary)
                    .lineLimit(2, reservesSpace: true)
                    .multilineTextAlignment(.leading)
                Text(conversation.updatedAt.formatted(.relative(presentation: .named)))
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(AppTheme.Colors.textTertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(AppTheme.Spacing.md)
            .background {
                RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadiusLarge)
                    .fill(isHovered ? AppTheme.Colors.hover : AppTheme.Colors.backgroundSecondary)
                    .overlay {
                        RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadiusLarge)
                            .stroke(isHovered ? AppTheme.Colors.accentPrimary.opacity(0.5) : AppTheme.Colors.border, lineWidth: 1)
                    }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { over in withAnimation(AppTheme.Animations.quick) { isHovered = over } }
        .help("Open \u{201C}\(conversation.title)\u{201D}")
        .accessibilityLabel("Continue \(conversation.title)")
    }

    /// How the last answer begins, without its Markdown or thinking.
    private var snippet: String {
        guard let last = conversation.messages.last(where: { !$0.content.isEmpty }) else { return "" }
        let text = ComposerAttachment.split(ConversationExport.plainText(of: last)).text
        return text.prefix(300).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
