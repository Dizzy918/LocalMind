import Foundation

/// Has the model make a plan, and break one of its steps down. Goes on with
/// the window closed.
@Observable
final class PlanMaker {
    static let shared = PlanMaker()

    private(set) var making: String?
    /// As far as it's written.
    private(set) var draft: [Plan.Step] = []
    private(set) var breaking: UUID?
    /// The plan the window is to show.
    var wanted: UUID?
    var failure: String?
    @ObservationIgnored private var task: Task<Void, Never>?

    var isBusy: Bool { making != nil || breaking != nil }

    private struct Unreadable: LocalizedError {
        var errorDescription: String? { "The model didn’t write any steps. Try again, or choose a larger model." }
    }

    func make(_ goal: String, about: String, by: Date?, dataStore: DataStore, aiManager: AIServiceManager) {
        guard !isBusy else { return }
        making = goal
        write(Plan.prompt(goal: goal, about: about, by: by), aiManager: aiManager) { self.draft = Plan.read($0) } then: { reply in
            let steps = Plan.read(reply)
            guard !steps.isEmpty else { throw Unreadable() }
            var plan = Plan(goal: goal.prefix(1).uppercased() + goal.dropFirst(), about: about, by: by, steps: steps)
            plan.schedule()
            dataStore.savePlan(plan)
            self.wanted = plan.id
        }
    }

    func breakDown(_ step: Plan.Step, in plan: Plan, dataStore: DataStore, aiManager: AIServiceManager) {
        guard !isBusy else { return }
        breaking = step.id
        write(Plan.breakdown(of: step, in: plan), aiManager: aiManager) { _ in } then: { reply in
            let parts = Plan.readParts(reply)
            guard !parts.isEmpty else { throw Unreadable() }
            // As it is by now.
            guard var plan = dataStore.plans.first(where: { $0.id == plan.id }), let index = plan.steps.firstIndex(where: { $0.id == step.id }) else { return }
            plan.steps[index].parts += parts
            dataStore.savePlan(plan)
        }
    }

    private func write(_ prompt: String, aiManager: AIServiceManager, asItComes: @escaping (String) -> Void, then: @escaping (String) throws -> Void) {
        failure = nil
        draft = []
        guard let service = aiManager.currentService else {
            failure = ChatGenerationService.AutomationError.noBackend.localizedDescription
            (making, breaking) = (nil, nil)
            return
        }
        // Kept from another profile, were they to change meanwhile.
        let profile = UserDefaults.standard.string(forKey: "activeProfileID")
        task = Task {
            defer { (making, breaking, draft) = (nil, nil, []) }
            var reply = ""
            do {
                _ = try await aiManager.streamChatWithTools(
                    service: service, messages: [ChatMessage(role: .user, content: prompt)],
                    systemPrompt: ProfileStore.currentBackground() + "\n\n---\n\n" + Plan.instructions,
                    modelOverride: nil, parameters: aiManager.writingParameters(temperature: 0.4), tools: nil,
                    shouldContinue: { !Task.isCancelled },
                    onDelta: {
                        reply += $0
                        if $0.contains("\n"), let end = reply.lastIndex(of: "\n") { asItComes(String(reply[..<end])) }
                    }
                )
                try Task.checkCancellation()
                guard profile == UserDefaults.standard.string(forKey: "activeProfileID") else { return }
                try then(reply)
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }

    func stop() { task?.cancel() }
}
