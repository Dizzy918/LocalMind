//
//  PipelineStepRequest.swift
//  LocalMind
//
//  What one step of a pipeline asks, whether it runs in its own sheet or
//  answers a chat.
//

import Foundation

struct PipelineStepRequest {
    let service: any AIServiceProtocol
    let agent: Agent?
    let model: String?
    let systemPrompt: String
    let message: ChatMessage
    let parameters: AIParameters
    let sources: [MessageSource]
    /// What the server says the model reads at once.
    let loadedWindow: Int?

    /// nil when nothing can answer it, or the task was cancelled.
    init?(
        step index: Int, of pipeline: AgentPipeline, request: String, images: [Data], earlier: [String],
        personalContext: String, dataStore: DataStore, aiManager: AIServiceManager
    ) async {
        let step = pipeline.steps[index]
        let agent = dataStore.agent(withID: step.agentID)
        self.agent = agent
        guard let service = await aiManager.service(matching: agent?.backend) else { return nil }
        self.service = service

        var systemPrompt = agent.flatMap { $0.systemPrompt.isEmpty ? nil : $0.systemPrompt }
            ?? AgentPipeline.defaultStepSystemPrompt
        if !personalContext.isEmpty {
            systemPrompt = personalContext + "\n\n---\n\n" + systemPrompt
        }
        // An agent that answers from the user's documents does so
        // here too. Steps used to run without them, so a pipeline
        // built around one made up what the documents say.
        var sources: [MessageSource] = []
        let documentsOn = UserDefaults.standard.bool(forKey: "useKnowledgeBase")
        if AgentPipeline.looksInDocuments(step: index, agent: agent, documentsOn: documentsOn) {
            let hits = await KnowledgeBaseStore.shared.retrieve(
                AgentPipeline.stepSearch(request: request, instruction: step.instruction),
                collections: agent?.knowledgeCollections,
                onlyIfAbout: agent?.useKnowledgeBase == true ? nil : DocumentTalk.subject(of: request)
            )
            systemPrompt = KnowledgeHit.grounding(systemPrompt, in: hits)
            sources = hits.map(\.source)
        }
        // A long draft with the request before it and the task after
        // could be more than the model reads, which lost the request.
        let model = aiManager.model(for: agent, on: service)
        let loadedWindow = await aiManager.loadedWindow(of: model, on: service)
        guard !Task.isCancelled else { return nil }
        let window = loadedWindow ?? aiManager.knownWindow(of: service.backend, model: model)
        let fixed = TokenEstimator.estimate(systemPrompt) + TokenEstimator.estimate(step.instruction) + 50
        // The files of the request make room for the draft first.
        let draft = min(earlier.reduce(0) { $0 + TokenEstimator.estimate($1) }, (window ?? 0) / 2)
        let given = ToolResultFitting.fittingFiles(in: request, promptTokens: fixed + draft, window: window)
        let handedOn = ToolResultFitting.sharing(
            earlier, promptTokens: fixed + TokenEstimator.estimate(given), window: window
        )
        var message = ChatMessage(role: .user, content: AgentPipeline.stepPrompt(
            index: index, request: given, earlierOutputs: handedOn, instruction: step.instruction
        ))
        // The first step looks at the pictures; the rest have what it wrote.
        if index == 0 { message.images = images }
        var parameters = aiManager.aiParameters
        if let temperature = agent?.temperature { parameters.temperature = temperature }

        self.model = model
        self.systemPrompt = systemPrompt
        self.message = message
        self.parameters = parameters
        self.sources = sources
        self.loadedWindow = loadedWindow
    }

    /// Steps run agents, and agents carry tool settings, so a step has to
    /// honour them. Passing no tools here meant a pipeline built around a
    /// web-search agent quietly did no searching.
    func answer(
        with aiManager: AIServiceManager, onToolRuns: ([ToolRun]) -> Void = { _ in }, onDelta: (String) -> Void
    ) async throws -> ToolAugmentedAnswer {
        try await aiManager.streamChatWithTools(
            service: service,
            messages: [message],
            systemPrompt: systemPrompt,
            modelOverride: model,
            parameters: parameters,
            tools: aiManager.tools(for: agent),
            serverWindow: loadedWindow,
            shouldContinue: { !Task.isCancelled },
            onToolRuns: onToolRuns,
            onDelta: onDelta
        )
    }
}
