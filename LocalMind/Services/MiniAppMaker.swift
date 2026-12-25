import Foundation

/// Has the model write a small app, change one, and answer what one asks.
/// Goes on with the window closed.
@Observable
final class MiniAppMaker {
    static let shared = MiniAppMaker()

    /// What the one being made is to do.
    private(set) var making: String?
    /// The one being changed.
    private(set) var changing: UUID?
    private(set) var linesWritten = 0
    /// The app whose window is to open.
    var wanted: UUID?
    /// A page from a chat that's to be kept as an app.
    var wantedCode: String?
    /// The app that was just made, whose window says how to change it.
    var justMade: UUID?
    private(set) var failure: String?
    /// Whose change went wrong; nil when it was a new one.
    private(set) var failedApp: UUID?
    @ObservationIgnored private var task: Task<Void, Never>?

    var isBusy: Bool { making != nil || changing != nil }

    func make(_ wish: String, dataStore: DataStore, aiManager: AIServiceManager) {
        guard !isBusy else { return }
        making = wish
        write(MiniApp.prompt(for: wish), for: nil, aiManager: aiManager) { code in
            self.keep(code, wish: wish, in: dataStore)
        }
    }

    func change(_ app: MiniApp, _ wish: String, dataStore: DataStore, aiManager: AIServiceManager) {
        guard !isBusy else { return }
        changing = app.id
        write(MiniApp.prompt(changing: app.code, wish: wish), for: app.id, aiManager: aiManager) { code in
            dataStore.updateMiniApp(app.id) { $0.change(to: code, wish: wish) }
        }
    }

    func keep(_ code: String, wish: String, in dataStore: DataStore) {
        let app = MiniApp(code: code, wish: wish)
        dataStore.saveMiniApp(app)
        justMade = app.id
        wanted = app.id
    }

    private func write(_ prompt: String, for app: UUID?, aiManager: AIServiceManager, then: @escaping (String) -> Void) {
        failure = nil
        failedApp = app
        linesWritten = 0
        guard let service = aiManager.currentService else {
            failure = ChatGenerationService.AutomationError.noBackend.localizedDescription
            (making, changing) = (nil, nil)
            return
        }
        // Kept from another profile, were they to change meanwhile.
        let profile = UserDefaults.standard.string(forKey: "activeProfileID")
        task = Task {
            defer { (making, changing) = (nil, nil) }
            var reply = ""
            do {
                _ = try await aiManager.streamChatWithTools(
                    service: service, messages: [ChatMessage(role: .user, content: prompt)],
                    systemPrompt: MiniApp.instructions,
                    modelOverride: nil, parameters: aiManager.writingParameters(temperature: 0.3), tools: nil,
                    shouldContinue: { !Task.isCancelled },
                    onDelta: {
                        reply += $0
                        let lines = $0.count { $0.isNewline }
                        if lines > 0 { self.linesWritten += lines }
                    }
                )
                try Task.checkCancellation()
                guard profile == UserDefaults.standard.string(forKey: "activeProfileID") else { return }
                then(try MiniApp.read(reply))
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }

    func stop() { task?.cancel() }

    func dismissFailure() { failure = nil }

    /// What `localmind.ask` in an app comes to.
    static func answer(_ question: String, aiManager: AIServiceManager) async throws -> String {
        guard let service = aiManager.currentService else { throw ChatGenerationService.AutomationError.noBackend }
        return try await service.generateOnce(
            prompt: String(question.prefix(40_000)), systemPrompt: "You answer inside a small app. Give only what's asked for, as plain text, without remarks around it.",
            modelOverride: nil, parameters: aiManager.writingParameters(temperature: 0.5), tools: nil
        ).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
