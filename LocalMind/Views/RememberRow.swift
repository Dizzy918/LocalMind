//
//  RememberRow.swift
//  LocalMind
//

import SwiftUI

/// Under a message that asks to have something remembered: puts it in the
/// profile's Personal Context, which every chat knows, and says that it's
/// there. Asked for with a click, as a model's "I'll remember" kept nothing.
struct RememberRow: View {
    let message: ChatMessage
    @Environment(ProfileStore.self) private var profiles: ProfileStore?

    /// Asked for in the message, or picked from its menu.
    private var fact: String? {
        if let asked = RememberedFact.asked(in: message.content) { return asked }
        guard let whole = RememberedFact.whole(message.content), profiles?.remembers(whole) == true else { return nil }
        return whole
    }

    var body: some View {
        if let profiles, let fact {
            if profiles.remembers(fact) {
                HStack(spacing: AppTheme.Spacing.sm) {
                    Label("Remembered in every chat", systemImage: "checkmark")
                        .foregroundStyle(AppTheme.Colors.textTertiary)
                        .help("“\(fact)” is in Settings → Profile → Personal Context")
                    Button("Forget") { profiles.forget(fact) }
                        .buttonStyle(.link)
                }
                .font(AppTheme.Typography.captionSecondary)
            } else {
                Button { profiles.remember(fact) } label: {
                    Label("Remember in Every Chat", systemImage: "brain")
                }
                .controlSize(.small)
                .help("Adds “\(fact)” to your Personal Context, which every chat knows")
            }
        }
    }
}

/// The same for any message of yours, in its right-click menu.
struct RememberMenuItem: View {
    let message: ChatMessage
    @Environment(ProfileStore.self) private var profiles: ProfileStore?

    var body: some View {
        if let profiles, let fact = RememberedFact.asked(in: message.content) ?? RememberedFact.whole(message.content) {
            let isKept = profiles.remembers(fact)
            Button {
                if isKept { profiles.forget(fact) } else { profiles.remember(fact) }
            } label: {
                Label(isKept ? "Forget in Every Chat" : "Remember in Every Chat", systemImage: "brain")
            }
        }
    }
}
