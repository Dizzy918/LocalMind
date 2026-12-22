//
//  WaitingMessageRow.swift
//  LocalMind
//
//  Above the message box, the message that goes once the answer being
//  written is done. Return did nothing while a model was writing, and local
//  models write slowly: a next question had to be kept until it was over.
//

import SwiftUI

struct WaitingMessageRow: View {
    let generationService: ChatGenerationService
    let conversationID: UUID
    /// Whether this message box can hold the message: the bubble's has no
    /// place for files.
    var accepts: (ChatMessage) -> Bool = { _ in true }
    /// Puts the message back in the message box.
    let takeBack: (ChatMessage) -> Void

    var body: some View {
        VStack(spacing: 0) {
            if let message = generationService.waiting[conversationID] {
                row(message)
            }
        }
        // Stopped, or the answer failed: what was to follow it isn't sent
        // on its own, and isn't lost either.
        .onChange(of: generationService.returned[conversationID]?.id, initial: true) { _, id in
            guard id != nil else { return }
            // Once the chat just opened has its own draft back.
            Task { @MainActor in
                guard let message = generationService.returned[conversationID], accepts(message) else { return }
                _ = generationService.takeReturned(in: conversationID)
                takeBack(message)
            }
        }
    }

    private func row(_ message: ChatMessage) -> some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            Image(systemName: "clock")
                .accessibilityHidden(true)
                .foregroundStyle(AppTheme.Colors.accentPrimary)
            VStack(alignment: .leading, spacing: 1) {
                Text("Sends when this answer is done")
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(.secondary)
                Text(Self.preview(of: message))
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.Colors.textPrimary)
                    .lineLimit(2)
            }
            .accessibilityElement(children: .combine)
            Spacer()
            if accepts(message) {
                Button {
                    if let message = generationService.takeWaiting(in: conversationID) { takeBack(message) }
                } label: {
                    Image(systemName: "pencil")
                        .font(.system(size: 13))
                        .foregroundStyle(AppTheme.Colors.textTertiary)
                }
                .buttonStyle(.plain)
                .help("Put back in the message box")
                .accessibilityLabel("Edit waiting message")
            }
            Button {
                _ = generationService.takeWaiting(in: conversationID)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(AppTheme.Colors.textTertiary)
            }
            .buttonStyle(.plain)
            .help("Don't send")
            .accessibilityLabel("Remove waiting message")
        }
        .padding(.horizontal, AppTheme.Spacing.md)
        .padding(.top, AppTheme.Spacing.md)
        .padding(.bottom, AppTheme.Spacing.sm)
    }

    /// The typed words; for files sent without any, their names.
    nonisolated static func preview(of message: ChatMessage) -> String {
        let parts = ComposerAttachment.split(message.content)
        let typed = parts.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let names = parts.attachments.map(\.name).joined(separator: ", ")
        guard !typed.isEmpty else { return names }
        return names.isEmpty ? typed : "\(typed) (\(names))"
    }
}

/// Beside Stop while an answer is being written and something is typed: the
/// way to have it sent next.
struct SendNextButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.up")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(AppTheme.Colors.textPrimary)
                .frame(width: 30, height: 30)
                .background(Circle().fill(AppTheme.Colors.backgroundTertiary))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help("Send when this answer is done (↩)")
        .accessibilityLabel("Send when this answer is done")
        .keyboardShortcut(.return, modifiers: .command)
    }
}

/// Under a question that never got its answer.
struct AnswerNowRow: View {
    let action: () -> Void

    var body: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            Text("Not answered yet")
                .font(AppTheme.Typography.caption)
                .foregroundStyle(.secondary)
            Button("Answer Now", action: action)
                .controlSize(.small)
                .help("Ask this again (⌘R)")
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}
