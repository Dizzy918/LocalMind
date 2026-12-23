//
//  UnsentChatRow.swift
//  LocalMind
//
//  On the welcome screen: the last new chat that was typed in and not sent.
//

import SwiftUI

extension Notification.Name {
    /// Posted to go on with a chat that was never sent; the object is its id.
    static let openUnsentChat = Notification.Name("LocalMind.openUnsentChat")
}

private nonisolated struct OpenTabIDsKey: EnvironmentKey {
    static let defaultValue: Set<UUID> = []
}

extension EnvironmentValues {
    /// The chats this window has tabs for.
    nonisolated var openTabIDs: Set<UUID> {
        get { self[OpenTabIDsKey.self] }
        set { self[OpenTabIDsKey.self] = newValue }
    }
}

struct UnsentChatRow: View {
    let dataStore: DataStore
    /// The chat on screen, which needn't be offered.
    let current: UUID
    @Environment(\.openTabIDs) private var openTabIDs

    var body: some View {
        if let chat = dataStore.unsentChatsToOffer.first(where: { $0.id != current && !openTabIDs.contains($0.id) }) {
            let preview = dataStore.unsentPreview(of: chat.id)
            HStack(spacing: AppTheme.Spacing.sm) {
                Button {
                    NotificationCenter.default.post(name: .openUnsentChat, object: chat.id)
                } label: {
                    Label("Not sent yet: \(preview)", systemImage: "arrow.uturn.backward")
                        .font(AppTheme.Typography.caption)
                        .lineLimit(1)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(AppTheme.Colors.textSecondary)
                .help("Go on with this message")

                Button {
                    withAnimation(AppTheme.Animations.quick) { dataStore.discardUnsent(chat.id) }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(AppTheme.Colors.textTertiary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Throw this message away")
                .accessibilityLabel("Throw this message away")
            }
            .frame(maxWidth: 560)
        }
    }
}
