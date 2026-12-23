//
//  SavedPromptList.swift
//  LocalMind
//
//  The saved prompts named like what follows "/" in a message box, listed
//  above or under it. ↑ and ↓ choose, Return takes the chosen one.
//

import SwiftUI

struct SavedPromptList: View {
    let prompts: [OfferedPrompt]
    let choice: Int
    let take: (OfferedPrompt) -> Void

    var body: some View {
        let chosen = min(choice, prompts.count - 1)
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(prompts.enumerated()), id: \.element.id) { index, prompt in
                Button {
                    take(prompt)
                } label: {
                    HStack(spacing: AppTheme.Spacing.sm) {
                        Image(systemName: prompt.isSaved ? "book" : "server.rack")
                            .font(.system(size: 11))
                            .foregroundStyle(AppTheme.Colors.accentPrimary)
                        Text(prompt.title)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(AppTheme.Colors.textPrimary)
                            .lineLimit(1)
                        Text(prompt.detail)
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
                .help(prompt.detail)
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
    let prompts: [OfferedPrompt]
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

extension OfferedPrompt {
    var isSaved: Bool { if case .saved = self { true } else { false } }

    /// Gives `fill` the prompt's text: a saved one's at once, a server's when
    /// it has been asked for. Nothing when that was called off or failed,
    /// which is said in a sheet.
    @MainActor
    func take(from mcp: MCPService?, fill: @escaping (String) -> Void) {
        switch self {
        case .saved(let snippet):
            fill(snippet.filledIn)
        case .server(let prompt):
            let window = NSApp.keyWindow
            Task {
                do {
                    guard let mcp else { throw MCPError.notConnected }
                    if let text = try await mcp.text(of: prompt) { fill(text) }
                } catch {
                    let alert = NSAlert()
                    alert.messageText = "Couldn’t get “\(prompt.title)” from \(prompt.server)"
                    alert.informativeText = error.localizedDescription
                    if let window, window.isVisible { await alert.beginSheetModal(for: window) } else { alert.runModal() }
                }
            }
        }
    }
}

extension PromptSnippet {
    /// The prompt as it goes in a message box, with today's date and what's
    /// on the clipboard where it asks for them.
    var filledIn: String {
        Self.expandVariables(in: text, clipboard: NSPasteboard.general.string(forType: .string))
    }
}
