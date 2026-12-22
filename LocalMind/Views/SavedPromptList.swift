//
//  SavedPromptList.swift
//  LocalMind
//
//  The saved prompts named like what follows "/" in a message box, listed
//  above or under it. ↑ and ↓ choose, Return takes the chosen one.
//

import SwiftUI

struct SavedPromptList: View {
    let prompts: [PromptSnippet]
    let choice: Int
    let take: (PromptSnippet) -> Void

    var body: some View {
        let chosen = min(choice, prompts.count - 1)
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(prompts.enumerated()), id: \.element.id) { index, snippet in
                Button {
                    take(snippet)
                } label: {
                    HStack(spacing: AppTheme.Spacing.sm) {
                        Image(systemName: "book")
                            .font(.system(size: 11))
                            .foregroundStyle(AppTheme.Colors.accentPrimary)
                        Text(snippet.title)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(AppTheme.Colors.textPrimary)
                            .lineLimit(1)
                        Text(snippet.text)
                            .font(AppTheme.Typography.captionSecondary)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        if index == chosen {
                            Text("↩")
                                .font(AppTheme.Typography.captionSecondary)
                                .foregroundStyle(AppTheme.Colors.textTertiary)
                        }
                    }
                    .padding(.horizontal, AppTheme.Spacing.sm)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(index == chosen ? AppTheme.Colors.accentPrimary.opacity(0.1) : Color.clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(snippet.text)
                .accessibilityAddTraits(index == chosen ? .isSelected : [])
            }
        }
        .padding(.horizontal, AppTheme.Spacing.sm)
        .padding(.top, AppTheme.Spacing.sm)
    }
}

/// "/" for the bubble's and the menu bar panel's field: ↑ and ↓ among the
/// prompts it offers, without moving the cursor.
struct SavedPromptKeys: ViewModifier {
    let input: String
    let prompts: [PromptSnippet]
    @Binding var choice: Int

    func body(content: Content) -> some View {
        content
            .onKeyPress(.upArrow) { move(-1) }
            .onKeyPress(.downArrow) { move(1) }
            .onChange(of: input) { choice = 0 }
    }

    private func move(_ step: Int) -> KeyPress.Result {
        guard !prompts.isEmpty else { return .ignored }
        choice = min(max(min(choice, prompts.count - 1) + step, 0), prompts.count - 1)
        return .handled
    }
}

extension PromptSnippet {
    /// The prompt as it goes in a message box, with today's date and what's
    /// on the clipboard where it asks for them.
    var filledIn: String {
        Self.expandVariables(in: text, clipboard: NSPasteboard.general.string(forType: .string))
    }
}
