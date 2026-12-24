import SwiftUI

/// The questions thought of since launch, by the answer they follow: asked for
/// again, they came out different each time the chat was opened.
@Observable
final class FollowUps {
    static let shared = FollowUps()
    fileprivate(set) var known: [UUID: [String]] = [:]
}

/// Thinks of the questions once an answer has come in. Not where they're
/// shown: that's in the lazy list, which can drop it and start it over.
struct FollowUpThinker: View {
    let conversation: Conversation
    let aiManager: AIServiceManager
    let isStreaming: Bool

    @AppStorage(FollowUpQuestions.settingKey) private var isOn = true

    private var answer: ChatMessage? { isStreaming ? nil : conversation.messages.last }

    var body: some View {
        Color.clear.task(id: answer?.id) { await think() }
    }

    private func think() async {
        guard isOn, !Practice.isPractice(conversation.systemPromptOverride), let answer, let question = conversation.messages.last(where: { $0.role == .user })?.content else { return }
        guard FollowUps.shared.known[answer.id] == nil else { return }
        // Not for a chat opened to read: the model is only asked right after
        // it has answered.
        guard Date().timeIntervalSince(answer.timestamp) < 30, FollowUpQuestions.suit(answer) else { return }
        // The chat's name is asked for first.
        try? await Task.sleep(for: .seconds(1))
        guard !Task.isCancelled, let service = aiManager.currentService else { return }
        aiManager.beginRequest()
        defer { aiManager.endRequest() }
        let asked = ChatGenerationService.retrievalQuery(from: question, limit: 500)
        guard let reply = try? await service.generateOnce(
            prompt: FollowUpQuestions.prompt(question: asked, answer: answer.content),
            systemPrompt: FollowUpQuestions.instructions,
            modelOverride: aiManager.housekeepingModel(for: conversation),
            parameters: aiManager.parameters(temperature: 0.7),
            tools: nil
        ), !Task.isCancelled else { return }
        let found = FollowUpQuestions.read(reply, after: asked)
        FollowUps.shared.known[answer.id] = found
    }
}

/// Puts the questions in the answer's own row of the list. As a row of their
/// own, a short one after a tall one, the list guessed the tall one's height
/// again each time it scrolled out for them, back and forth, and froze.
struct FollowUpsBelow: ViewModifier {
    let questions: [String]
    let ask: (String) -> Void

    func body(content: Content) -> some View {
        VStack(spacing: AppTheme.Spacing.md) {
            content
            if !questions.isEmpty { FollowUpRow(questions: questions, ask: ask) }
        }
    }
}

/// Questions to go on with, under the latest answer. A click asks one.
struct FollowUpRow: View {
    let questions: [String]
    let ask: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            ForEach(questions, id: \.self) { question in
                Button { ask(question) } label: {
                    HStack(spacing: AppTheme.Spacing.sm) {
                        Image(systemName: "arrow.turn.down.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(AppTheme.Colors.accentPrimary)
                            .accessibilityHidden(true)
                        Text(question)
                            .font(AppTheme.Typography.callout)
                            .foregroundStyle(AppTheme.Colors.textSecondary)
                            .multilineTextAlignment(.leading)
                    }
                    .padding(.horizontal, AppTheme.Spacing.md)
                    .padding(.vertical, 6)
                    .overlay { RoundedRectangle(cornerRadius: 14).stroke(AppTheme.Colors.border, lineWidth: 1) }
                    .contentShape(RoundedRectangle(cornerRadius: 14))
                }
                .buttonStyle(.plain)
                .help("Ask this")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Beside the answer's text, past its icon.
        .padding(.leading, 28 + AppTheme.Spacing.md)
    }
}
