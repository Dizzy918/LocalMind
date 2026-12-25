import Foundation

/// Has the model draw a mind map, and more under one of its thoughts. Goes on
/// with the window closed.
@Observable
final class MindMapMaker {
    static let shared = MindMapMaker()
    /// One chosen in ⌘K, for the window to open.
    var chosenID: UUID?

    /// Asked for from an answer or a document; the window starts on it.
    var wanted: (title: String, text: String)?
    private(set) var making: String?
    /// As far as it's written.
    private(set) var draft: MindMap.Node?
    /// The thought more is being written under, and its map.
    private(set) var growing: (map: UUID, node: Int)?
    var failure: String?
    /// Asks for the same once more.
    private(set) var again: (() -> Void)?
    @ObservationIgnored private var task: Task<Void, Never>?

    var isBusy: Bool { making != nil || growing != nil }

    private struct Unreadable: LocalizedError {
        var errorDescription: String? { "The model didn't write a mind map. Try again, or choose a larger model." }
    }

    private struct NothingNew: LocalizedError {
        var errorDescription: String? { "The model only wrote what's in the map already. Try again, or add a thought of your own." }
    }

    func make(_ title: String, from text: String?, dataStore: DataStore, aiManager: AIServiceManager, then: @escaping (MindMap) -> Void) {
        guard !isBusy else { return }
        again = { [weak self] in self?.make(title, from: text, dataStore: dataStore, aiManager: aiManager, then: then) }
        making = title
        draft = nil
        let source = text.map { StudyCards.sample(of: $0, limit: max(3_000, min(aiManager.contextWindow * 3 / 2, 40_000))) }
        let heading = title.prefix(1).uppercased() + title.dropFirst()
        func keep(_ root: MindMap.Node) {
            let map = MindMap(root: MindMapWriting.folded(root), source: source)
            dataStore.saveMindMap(map)
            then(map)
        }
        write(MindMapWriting.prompt(topic: title, text: source, language: WritingLanguage.name(of: source ?? title)), aiManager: aiManager) { reply in
            self.draft = MindMapWriting.read(reply, title: heading)
        } then: { reply in
            guard let root = MindMapWriting.read(reply, title: heading), root.count > 1 else { throw Unreadable() }
            keep(root)
        } stopped: {
            // Enough of it to go on from isn't thrown away.
            if let root = self.draft, root.count >= 4 { keep(root) }
        }
    }

    /// Hands what's written to `then`, which hangs it from the map as it is
    /// by then.
    func grow(_ node: Int, in map: MindMap, aiManager: AIServiceManager, then: @escaping ([MindMap.Node]) -> Void) {
        guard !isBusy, let prompt = MindMapWriting.deeper(node, in: map, language: WritingLanguage.name(of: map.outline)) else { return }
        again = { [weak self] in self?.grow(node, in: map, aiManager: aiManager, then: then) }
        growing = (map.id, node)
        write(prompt, aiManager: aiManager) { _ in } then: { reply in
            var found = MindMapWriting.entries(in: reply)
            // Some write the entry itself over its points.
            if found.count == 1, !found[0].children.isEmpty { found = found[0].children }
            guard !found.isEmpty else { throw Unreadable() }
            found = MindMapWriting.new(found, for: map)
            guard !found.isEmpty else { throw NothingNew() }
            then(found)
        }
    }

    private func write(_ prompt: String, aiManager: AIServiceManager, asItComes: @escaping (String) -> Void, then: @escaping (String) throws -> Void, stopped: @escaping () -> Void = {}) {
        failure = nil
        guard let service = aiManager.currentService else {
            failure = ChatGenerationService.AutomationError.noBackend.localizedDescription
            making = nil
            growing = nil
            return
        }
        // Kept from another profile, were they to change meanwhile.
        let profile = UserDefaults.standard.string(forKey: "activeProfileID")
        task = Task {
            defer {
                making = nil
                growing = nil
                draft = nil
            }
            var reply = ""
            do {
                _ = try await aiManager.streamChatWithTools(
                    service: service,
                    messages: [ChatMessage(role: .user, content: prompt)],
                    systemPrompt: MindMapWriting.instructions,
                    modelOverride: nil,
                    parameters: aiManager.writingParameters(temperature: 0.4),
                    tools: nil,
                    shouldContinue: { !Task.isCancelled },
                    onDelta: {
                        reply += $0
                        // Whole entries only: one half written changes its
                        // size with every word.
                        if $0.contains("\n"), let end = reply.lastIndex(of: "\n") { asItComes(String(reply[..<end])) }
                    }
                )
                try Task.checkCancellation()
                guard profile == UserDefaults.standard.string(forKey: "activeProfileID") else { return }
                try then(await aiManager.withoutStrayWords(reply, source: prompt))
            } catch {
                if !Task.isCancelled {
                    failure = error.localizedDescription
                } else if profile == UserDefaults.standard.string(forKey: "activeProfileID") {
                    stopped()
                }
            }
        }
    }

    func stop() { task?.cancel() }
}
