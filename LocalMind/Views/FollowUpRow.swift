import SwiftUI

/// Questions to go on with, under the answer that has just come in. A click
/// asks one.
struct FollowUpRow: View {
    let conversation: Conversation
    let aiManager: AIServiceManager
    let ask: (String) -> Void

    @AppStorage(FollowUpQuestions.settingKey) private var isOn = true
    @State private var questions: [String] = []

    /// Those thought of since launch, by the answer they follow: asked for
    /// again, they came out different each time the chat was opened.
    private static var known: [UUID: [String]] = [:]

    private var answer: ChatMessage? { conversation.messages.last }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            if isOn {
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
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Beside the answer's text, past its icon.
        .padding(.leading, 28 + AppTheme.Spacing.md)
        .task(id: answer?.id) { await think() }
    }

    private func think() async {
        questions = []
        guard isOn, let answer, let question = conversation.messages.last(where: { $0.role == .user })?.content else { return }
        if let known = Self.known[answer.id] { return questions = known }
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
        Self.known[answer.id] = found
        withAnimation(AppTheme.Animations.quick) { questions = found }
    }
}
