import Foundation

/// What's being written in the Write window, and each version of it.
@Observable
final class LetterDesk {
    static let shared = LetterDesk()

    var letter = Letter()
    private(set) var drafts: [Letter.Draft] = []
    var shown = 0
    /// What to change in the draft, in one's own words.
    var wish = ""
    private(set) var isWriting = false
    private(set) var failure: String?
    @ObservationIgnored private var task: Task<Void, Never>?

    var draft: Letter.Draft {
        get { drafts.indices.contains(shown) ? drafts[shown] : Letter.Draft() }
        set { if drafts.indices.contains(shown) { drafts[shown] = newValue } }
    }

    func write(with aiManager: AIServiceManager) {
        guard letter.canWrite else { return }
        begin(Letter.instructions, letter.prompt(), with: aiManager)
    }

    /// Another version of the one shown, changed as asked.
    func change(_ change: PageChange, with aiManager: AIServiceManager) {
        guard !draft.text.isEmpty else { return }
        begin(change.instructions(isEmpty: false) + " Write no Markdown.", change.prompt(for: draft.whole), with: aiManager)
    }

    func reply(to message: String) {
        clear()
        letter.kind = .reply
        letter.received = message
    }

    func stop() {
        task?.cancel()
        task = nil
        isWriting = false
        if drafts.last?.text.isEmpty == true { drafts.removeLast() }
        shown = min(shown, max(0, drafts.count - 1))
    }

    func clear() {
        stop()
        let kept = letter
        letter = Letter(kind: kept.kind, tone: kept.tone, length: kept.length, language: kept.language)
        drafts = []
        shown = 0
        wish = ""
        failure = nil
    }

    private func begin(_ instructions: String, _ prompt: String, with aiManager: AIServiceManager) {
        stop()
        failure = nil
        guard let service = aiManager.currentService else {
            failure = ChatGenerationService.AutomationError.noBackend.localizedDescription
            return
        }
        // Changing one that has a subject keeps it, whatever is chosen now.
        let before = shown
        let hasSubject = letter.kind.hasSubject || !draft.subject.isEmpty
        drafts.append(Letter.Draft())
        let place = drafts.count - 1
        shown = place
        isWriting = true
        task = Task {
            var parameters = aiManager.parameters(temperature: 0.7)
            if aiManager.canSkipThinking(nil, hasThought: true) { parameters.thinksFirst = false }
            var reply = ""
            do {
                let answer = try await aiManager.streamChatWithTools(
                    service: service, messages: [ChatMessage(role: .user, content: prompt)],
                    // With the name to sign with, if it's known.
                    systemPrompt: ProfileStore.currentBackground() + "\n\n---\n\n" + instructions,
                    modelOverride: nil, parameters: parameters, tools: nil, shouldContinue: { !Task.isCancelled },
                    onDelta: {
                        guard !Task.isCancelled, self.drafts.indices.contains(place) else { return }
                        reply += $0
                        self.drafts[place] = Letter.read(reply, hasSubject: hasSubject)
                    }
                )
                try Task.checkCancellation()
                drafts[place] = Letter.read(answer.text, hasSubject: hasSubject)
                if drafts[place].text.isEmpty { throw ChatGenerationService.AutomationError.empty }
                wish = ""
            } catch {
                guard !Task.isCancelled else { return }
                failure = error.localizedDescription
                if drafts[place].text.isEmpty {
                    drafts.remove(at: place)
                    shown = min(before, max(0, drafts.count - 1))
                }
            }
            isWriting = false
        }
    }
}
