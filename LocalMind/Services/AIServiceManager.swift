//
//  AIServiceManager.swift
//  LocalMind
//
//  Created by Radoslav Slavov on 20.06.26.
//

import AppKit
import Foundation
import SwiftUI

/// Manages AI service backends and provides the currently active service.
///
/// On initialization (or when the user changes preferences) this manager
/// auto-detects available backends and selects the best one:
///   1. If the user has a preferred backend **and** it's available, use it.
///   2. Otherwise try Apple Intelligence first, then Ollama, then OpenAI-compatible servers.
///   3. Fall back to `.none` if nothing is reachable.
///
/// Uses `@Observable` for SwiftUI integration — any view that reads
/// `currentBackend`, `statusMessage`, etc. will automatically update.
@Observable
@MainActor
final class AIServiceManager {
    /// The currently active AI service (nil when no backend is available).
    private(set) var currentService: (any AIServiceProtocol)?

    /// The backend type of the current service.
    private(set) var currentBackend: AIBackend = .none

    /// Whether the manager is currently probing backends.
    private(set) var isCheckingAvailability = false

    /// Human-readable status message suitable for display in the UI.
    private(set) var statusMessage = "Checking AI availability..."

    /// Models available on the connected Ollama instance.
    private(set) var availableModels: [OllamaModel] = []
    
    /// Models available on the connected OpenAI-compatible server.
    private(set) var availableOpenAIModels: [OpenAIModel] = []

    /// The installed Ollama models that can chat. One for embeddings, pulled
    /// for the knowledge base, was offered with the rest, and picked by
    /// itself when it was the newest: every message then failed.
    var chatOllamaModels: [OllamaModel] { availableModels.filter { !$0.isForEmbeddings } }

    /// The connected server's models that can chat.
    var chatOpenAIModels: [OpenAIModel] {
        availableOpenAIModels.filter { !Self.isEmbeddingModel($0.id, types: openAIModelTypes) }
    }

    /// Whether the connected server says it has nothing that can chat. LM
    /// Studio started with nothing downloaded read as "Connected", and every
    /// message then failed.
    private(set) var serverHasNoChatModel = false

    /// Where the connected server is. One found by looking around isn't at
    /// the address in Settings.
    var connectedServerAddress: String? {
        (currentService as? OpenAICompatibleService)?.baseURL.absoluteString
    }

    /// Each model's type as LM Studio's native listing gives it ("llm",
    /// "vlm", "embeddings"), by id. nil for servers that don't say.
    private(set) var openAIModelTypes: [String: String]?

    /// How many tokens each model LM Studio has loaded reads at once, by id;
    /// empty for servers that don't say.
    private(set) var openAIModelWindows: [String: Int] = [:]
    /// The models LM Studio says think, and can be told not to.
    private var openAIModelsThatThink: Set<String> = []
    /// Those of the connected backend that can be told to think briefly.
    private(set) var brieflyThinkingModels: Set<String> = []
    /// Whether the server passes on that a model shouldn't think, without
    /// saying which ones do.
    private var openAIServerCanSkipThinking = false

    /// Whether `model` (or the selected one) thinks before it answers and can
    /// be told not to. `hasThought`: it's been seen to, in this chat.
    func canSkipThinking(_ model: String?, hasThought: Bool) -> Bool {
        switch currentBackend {
        case .ollama:
            let name = model ?? selectedOllamaModel
            return availableModels.first { $0.name == name }?.capabilities?.contains("thinking") == true
        case .openAICompatible:
            return openAIModelsThatThink.contains(model ?? selectedOpenAIModel) || (openAIServerCanSkipThinking && hasThought)
        case .appleFoundationModels, .none:
            return false
        }
    }

    /// Whether `model` (or the selected one) can be told to think briefly.
    func canThinkBriefly(_ model: String?) -> Bool {
        switch currentBackend {
        case .ollama: brieflyThinkingModels.contains(OllamaService.listedName(model ?? selectedOllamaModel))
        case .openAICompatible: brieflyThinkingModels.contains(model ?? selectedOpenAIModel)
        case .appleFoundationModels, .none: false
        }
    }

    /// The most each Ollama model was made to read at once, by name.
    private(set) var ollamaContextLimits: [String: Int] = [:]

    /// The context setting, or what `model` (or the selected one) can take
    /// on Ollama when that's less.
    private func ollamaWindow(of model: String?) -> Int {
        let setting = aiParameters.contextLength ?? 4096
        return min(setting, ollamaContextLimits[model ?? selectedOllamaModel] ?? setting)
    }

    /// Whether the model itself, not the context setting, sets how much of a
    /// chat reaches it, so raising the setting wouldn't help.
    func isAtModelsLimit(_ model: String?) -> Bool {
        currentBackend == .ollama
            && ollamaContextLimits[model ?? selectedOllamaModel].map { $0 <= aiParameters.contextLength ?? 4096 } ?? false
    }

    /// The context size `model` is loaded with on `service`, asked for anew
    /// since it changes whenever the model is loaded again. nil when the
    /// server doesn't say, and for the other backends; for an Ollama model
    /// only when it reads less than the setting asks for.
    func loadedWindow(of model: String?, on service: any AIServiceProtocol) async -> Int? {
        if let ollama = service as? OllamaService {
            let setting = aiParameters.contextLength ?? 4096
            let window = await ollama.contextLength(of: model, requested: setting)
            return window < setting ? window : nil
        }
        guard let server = service as? OpenAICompatibleService,
              let listing = await server.nativeModelListing() else { return nil }
        let windows = LMStudioModel.windows(in: listing)
        if openAIService === server { openAIModelWindows = windows }
        return windows[model ?? selectedOpenAIModel]
    }

    /// The user's preferred backend, persisted in `UserDefaults`.
    ///
    /// Setting this triggers an immediate re-detection so the UI stays in sync.
    var preferredBackend: AIBackend? {
        get {
            guard let raw = defaults.string(forKey: "preferredBackend") else { return nil }
            return AIBackend(rawValue: raw)
        }
        set {
            defaults.set(newValue?.rawValue, forKey: "preferredBackend")
            Task { await detectAndConnect() }
        }
    }

    /// The selected Ollama model name, persisted in `UserDefaults`.
    var selectedOllamaModel: String {
        didSet { defaults.set(selectedOllamaModel, forKey: "selectedOllamaModel") }
    }
    
    /// The custom OpenAI-compatible server URL, persisted in `UserDefaults`.
    var openAIServerURL: String {
        didSet { defaults.set(openAIServerURL, forKey: "openAIServerURL") }
    }
    
    /// The selected OpenAI-compatible model name, persisted in `UserDefaults`.
    var selectedOpenAIModel: String {
        didSet { defaults.set(selectedOpenAIModel, forKey: "selectedOpenAIModel") }
    }
    
    /// The selected server preset ID, persisted in `UserDefaults`.
    var selectedPresetID: String {
        didSet { defaults.set(selectedPresetID, forKey: "selectedPresetID") }
    }
    
    /// Optional API token for the OpenAI-compatible server, kept in the
    /// Keychain. Needed when LM Studio's "Require authentication" is on.
    var openAIAPIKey: String = ServerTokenStore.load() ?? "" {
        didSet { ServerTokenStore.save(openAIAPIKey) }
    }

    /// The display name of the currently connected OpenAI-compatible server.
    private(set) var openAIServerName: String = "LM Studio"

    /// Parameters for background calls (summaries, routing, judging) at
    /// their own temperature, with no length cap. They keep the user's
    /// context length on purpose: Ollama reloads a model whenever num_ctx
    /// changes, so a call built from the defaults reloaded it once for itself
    /// and again for the next chat message.
    func parameters(temperature: Double) -> AIParameters {
        AIParameters(temperature: temperature, topP: nil, maxTokens: nil, contextLength: aiParameters.contextLength,
                     thinksFirst: aiParameters.thinksFirst, thinksBriefly: aiParameters.thinksBriefly)
    }

    /// For what's written from a text at hand: cards, slides, a passage
    /// explained. A model that thinks first took three times as long over
    /// them and made them no better, so it does only where that was chosen.
    func writingParameters(temperature: Double) -> AIParameters {
        var parameters = parameters(temperature: temperature)
        parameters.thinksFirst = parameters.thinksFirst ?? false
        return parameters
    }

    /// The active parameters for generation, persisted in `defaults`.
    ///
    /// Stored rather than computed over UserDefaults: Observation can't see a
    /// computed property's backing store change, so the settings sliders
    /// moved while their labels kept showing the old value. Loaded in `init`.
    var aiParameters: AIParameters = .default {
        didSet {
            if aiParameters.contextLength != automaticContextLength { isContextAutomatic = false }
            if let encoded = try? JSONEncoder().encode(aiParameters) {
                defaults.set(encoded, forKey: "aiParameters")
            }
        }
    }

    /// Whether the context window is the one LocalMind picked for this Mac,
    /// not one chosen in Settings. It was 4K for everyone, a page or two of
    /// a document, on Macs with room for much more.
    private(set) var isContextAutomatic: Bool {
        didSet { defaults.set(isContextAutomatic, forKey: Self.automaticContextKey) }
    }
    let automaticContextLength: Int
    nonisolated static let automaticContextKey = "contextWindowIsAutomatic"

    /// Sets the context window; nil leaves it to LocalMind.
    func chooseContextLength(_ length: Int?) {
        var changed = aiParameters
        changed.contextLength = length ?? automaticContextLength
        aiParameters = changed
        isContextAutomatic = length == nil
    }

    /// Temperature, Top-P, context window and response length as they came.
    func restoreDefaultParameters() {
        aiParameters = .default
        chooseContextLength(nil)
    }

    var usesDefaultParameters: Bool {
        var asShipped = AIParameters.default
        asShipped.contextLength = automaticContextLength
        return isContextAutomatic && aiParameters == asShipped
    }

    /// What a chat is fitted to on a server that doesn't say how much it
    /// reads at once: the chosen size, or else no more than most servers
    /// load a model with, since sending more makes them refuse.
    var windowOfAnUnknownServer: Int {
        let setting = aiParameters.contextLength ?? 4096
        return isContextAutomatic ? min(setting, 4096) : setting
    }

    /// How many tokens the connected model reads at once. Apple's has a
    /// size of its own whatever the setting says.
    var contextWindow: Int { contextWindow(of: nil) }

    /// The same for the chat model named, as a chat or its agent can have one
    /// of its own; nil for the selected one.
    func contextWindow(of model: String?) -> Int {
        let setting = aiParameters.contextLength ?? 4096
        if currentBackend == .openAICompatible { return knownWindow(of: nil, model: model) ?? windowOfAnUnknownServer }
        if currentBackend == .ollama { return ollamaWindow(of: model) }
        return currentBackend == .appleFoundationModels ? min(setting, AppleIntelligence.contextWindow) : setting
    }

    /// How many tokens a model on `backend` reads at once, where LocalMind
    /// decides it or knows it; nil for a server that doesn't say.
    func knownWindow(of backend: AIBackend?, model: String? = nil) -> Int? {
        switch backend ?? currentBackend {
        case .ollama: return ollamaWindow(of: model)
        case .appleFoundationModels: return min(aiParameters.contextLength ?? 4096, AppleIntelligence.contextWindow)
        case .openAICompatible:
            // A model the server doesn't have is answered for by the default.
            let answering = model.flatMap { Self.offeredModel($0, in: availableOpenAIModels.map(\.id)) }
            return openAIModelWindows[answering ?? selectedOpenAIModel]
        default: return nil
        }
    }

    private static func storedParameters(from defaults: UserDefaults) -> AIParameters {
        if let data = defaults.data(forKey: "aiParameters"),
           let decoded = try? JSONDecoder().decode(AIParameters.self, from: data) {
            return decoded
        }
        return .default
    }
    
    /// Whether `model` (or the selected one) can take an image: from Ollama's
    /// model details, or LM Studio's listing. Other backends are assumed
    /// capable and report their own errors.
    func supportsVision(model: String? = nil) -> Bool {
        switch currentBackend {
        case .ollama:
            let name = model ?? selectedOllamaModel
            if let listed = availableModels.first(where: { $0.name == name }) {
                return listed.supportsVision
            }
            return Self.modelLikelySupportsImages(name)
        case .openAICompatible:
            return Self.openAIModelSupportsVision(model ?? selectedOpenAIModel, types: openAIModelTypes)
        case .appleFoundationModels:
            // It takes text only. Said to read pictures, it answered about
            // one it had never been given.
            return false
        case .none:
            return true
        }
    }

    /// Whether the server itself says `model` (or the selected one) can't take
    /// pictures. False when it doesn't say.
    func isKnownNotToSeePictures(_ model: String?) -> Bool {
        switch currentBackend {
        case .ollama:
            let name = model ?? selectedOllamaModel
            guard let capabilities = availableModels.first(where: { $0.name == name })?.capabilities else { return false }
            return !capabilities.contains("vision")
        case .openAICompatible:
            return openAIModelTypes?[model ?? selectedOpenAIModel] == "llm"
        case .appleFoundationModels, .none:
            return false
        }
    }

    /// Whether `model` can be handed a picture nobody attached, one that a
    /// tool returned. Only when that's sure: a server refuses the whole
    /// answer for a picture its model can't read.
    func isKnownToSeePictures(_ model: String?, on backend: AIBackend) -> Bool {
        switch backend {
        case .ollama:
            let name = model ?? selectedOllamaModel
            return availableModels.first { $0.name == name }?.supportsVision ?? Self.modelLikelySupportsImages(name)
        case .openAICompatible:
            let name = model ?? selectedOpenAIModel
            return openAIModelTypes?[name].map { $0 == "vlm" } ?? Self.modelLikelySupportsImages(name)
        case .appleFoundationModels, .none:
            return false
        }
    }

    /// The selected Ollama model, when Ollama says it can't use tools: its
    /// chats get none, which nothing used to tell.
    var selectedModelWithoutTools: String? {
        guard currentBackend == .ollama,
              let listed = availableModels.first(where: { $0.name == selectedOllamaModel }),
              let capabilities = listed.capabilities, !capabilities.contains("tools") else { return nil }
        return listed.name
    }

    /// LM Studio says which of its models read images (type "vlm"). A model
    /// it doesn't list, or a server that doesn't say, gets no warning: the
    /// server reports its own error if the image can't be read.
    nonisolated static func openAIModelSupportsVision(_ model: String, types: [String: String]?) -> Bool {
        guard let type = types?[model] else { return true }
        return type == "vlm"
    }

    /// Unified list of available model IDs for the current backend
    var allAvailableModelIDs: [String] {
        switch currentBackend {
        case .ollama:
            return chatOllamaModels.map(\.name)
        case .openAICompatible:
            return chatOpenAIModels.map(\.id)
        case .appleFoundationModels, .none:
            return []
        }
    }

    // MARK: - Private Services

    private let ollamaService = OllamaService()

    /// Frees the memory Ollama holds for the models chats used — when macOS
    /// runs critically low on it. The next message loads its model again.
    func unloadOllamaModels() async {
        await ollamaService.unloadModelsInUse()
    }

    func ollamaModelsInMemory() async -> [OllamaLoadedModel] {
        await ollamaService.modelsInMemory()
    }

    func unloadOllamaModel(_ name: String) async {
        await ollamaService.unload(name)
    }
    private var openAIService: OpenAICompatibleService?
    private var appleService: (any AIServiceProtocol)?

    /// Generations currently in flight. A backend serving a request is alive,
    /// so health probing pauses while this is non-zero.
    private var activeRequests = 0
    /// Consecutive failed health probes for the current backend.
    private var consecutiveHealthFailures = 0
    /// One missed probe is usually a busy machine, not a dead server.
    private static let healthFailuresBeforeRedetect = 2
    // nonisolated so deinit (which is itself nonisolated on a MainActor
    // class) can cancel the task without hopping back to the main actor.
    // Ignored by observation, so it stays a stored property: @Observable
    // turns tracked ones into computed accessors, on which nonisolated(unsafe)
    // has no effect. Nothing draws from it.
    @ObservationIgnored private nonisolated(unsafe) var pollingTask: Task<Void, Never>?
    /// Polls in a row that ended still looking, for any backend or for the
    /// preferred one. Past `quickSearchPolls`, the poll slows down.
    @ObservationIgnored private var searchPolls = 0
    @ObservationIgnored private nonisolated(unsafe) var activationObserver: NSObjectProtocol?
    
    /// Reference to MCP service for tool integration
    weak var mcpService: MCPService?

    // MARK: - Initialization

    /// Where the manager's settings live. `.standard` in the app; tests pass
    /// an isolated suite so they can't change — or be changed by — the
    /// developer's real preferences, or a parallel test process.
    @ObservationIgnored let defaults: UserDefaults

    init(defaults: UserDefaults = .standard, automaticContextLength: Int = ModelRecommender.contextLengthForThisMac) {
        self.defaults = defaults
        self.automaticContextLength = automaticContextLength
        var parameters = Self.storedParameters(from: defaults)
        // Before it could be automatic, 4K was what everyone had.
        let isAutomatic = defaults.object(forKey: Self.automaticContextKey) as? Bool
            ?? (parameters.contextLength ?? 4096 == 4096)
        if isAutomatic { parameters.contextLength = automaticContextLength }
        isContextAutomatic = isAutomatic
        // Kept now: any other change stores the size along with it.
        defaults.set(isAutomatic, forKey: Self.automaticContextKey)
        aiParameters = parameters
        selectedOllamaModel = defaults.string(forKey: "selectedOllamaModel") ?? "qwen3.5:9b"
        openAIServerURL = defaults.string(forKey: "openAIServerURL") ?? "http://localhost:1234"
        selectedOpenAIModel = defaults.string(forKey: "selectedOpenAIModel") ?? "default"
        selectedPresetID = defaults.string(forKey: "selectedPresetID") ?? "lmstudio"

        // Create Apple FM service if the framework is available at runtime.
        if #available(macOS 26.0, *) {
            appleService = AppleFoundationModelService()
        }
        
        startPolling()

        // Coming back to the app, perhaps after starting a server: look at
        // the quick pace again.
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.searchPolls = 0
                Task { await self.noticeModelChanges() }
            }
        }
    }
    
    deinit {
        pollingTask?.cancel()
        if let activationObserver {
            NotificationCenter.default.removeObserver(activationObserver)
        }
    }

    /// Sets the MCP service reference for tool integration
    func setMCPService(_ mcpService: MCPService) {
        self.mcpService = mcpService
    }

    /// Test-only seam: pins a specific service as the current one and stops
    /// background polling so a live local server can't replace it mid-test.
    /// Production code must never call this — connections go through
    /// `detectAndConnect()`.
    func setServiceForTesting(_ service: any AIServiceProtocol) {
        pollingTask?.cancel()
        currentService = service
        currentBackend = service.backend
        statusMessage = "Connected to \(service.backendName)"
        isCheckingAvailability = false
    }

    /// What to say when something is asked and nothing is connected: what's in
    /// the way, where that's known.
    var notConnectedMessage: String {
        statusMessage.contains(" is running, but ") || statusMessage.contains(" is still loading ")
            ? statusMessage + (statusMessage.hasSuffix(".") ? "" : ".")
            : "No AI backend is connected. Start Ollama or another local server, then try again."
    }

    // MARK: - In-flight Tracking

    /// Whether any generation is in flight. Exposed for tests and diagnostics.
    var hasActiveRequests: Bool { activeRequests > 0 }

    /// Marks a generation as in flight, pausing health probing until the
    /// matching `endRequest()`. Every path that talks to a backend should be
    /// bracketed — not just chat. Title, emoji and summary requests run right
    /// alongside a chat answer, and a probe that lands during one of them is
    /// starved exactly the way a probe during chat is.
    func beginRequest() {
        activeRequests += 1
        KeepAwake.shared.jobStarted()
    }

    func endRequest() {
        guard activeRequests > 0 else { return }
        activeRequests -= 1
        KeepAwake.shared.jobEnded()
    }

    /// Runs tool calls and returns their results paired with the originating
    /// call id, so they can be fed back to the model as `.tool` messages.
    func runToolCalls(_ calls: [AIToolCall], modelSeesPictures: Bool = false) async -> [AIToolResult] {
        var results: [AIToolResult] = []
        for call in calls {
            if call.name == CodeRunner.toolName {
                results.append(await CodeRunner.result(of: call))
                continue
            }
            guard let mcpService else {
                results.append(AIToolResult(toolCallId: call.id, content: "No tool backend is connected.", isError: true))
                continue
            }
            let clock = ToolClock()
            do {
                guard let args = Self.toolArguments(from: call.arguments) else {
                    results.append(AIToolResult(
                        toolCallId: call.id,
                        content: "Error — the arguments weren't a valid JSON object, so the tool wasn't run. Call it again with valid JSON.",
                        isError: true
                    ))
                    continue
                }
                let content = try await mcpService.callTool(name: call.name, arguments: args, clock: clock)
                let seconds = clock.seconds
                let returned = await ToolPictures.read(content, modelSees: modelSeesPictures)
                results.append(AIToolResult(
                    toolCallId: call.id,
                    content: returned.text.isEmpty ? "(empty result)" : returned.text,
                    seconds: seconds,
                    pictures: returned.pictures
                ))
            } catch {
                results.append(AIToolResult(
                    toolCallId: call.id,
                    content: "Error — \(error.localizedDescription)",
                    isError: true,
                    seconds: clock.seconds
                ))
            }
        }
        return results
    }

    /// The arguments of a tool call; nil when they can't be read. Those used
    /// to become no arguments at all, and the tool ran without them. None
    /// given is fine, and some models wrap the object in a JSON string.
    nonisolated static func toolArguments(from text: String) -> [String: Any]? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "null" { return [:] }
        let value = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8), options: .fragmentsAllowed)
        if let object = value as? [String: Any] { return object }
        guard let inner = value as? String else { return nil }
        if inner.isEmpty { return [:] }
        return (try? JSONSerialization.jsonObject(with: Data(inner.utf8))) as? [String: Any]
    }

    /// Streams an assistant turn, transparently running any MCP tool calls the
    /// model makes and feeding the results back for a follow-up turn — looping
    /// until the model answers without calling tools (or `maxToolRounds` is
    /// reached). This is what makes tools actually *usable*: the previous code
    /// dumped raw tool output into the message and never let the model read it.
    ///
    /// Each tool call is gated (and audited) downstream in `MCPService.callTool`
    /// via the user's approval setting — a denial simply comes back as an error
    /// result the model can react to, so no approval logic lives here.
    ///
    /// The tool-call/result turns live only in a local working list. What comes
    /// back is the model's own text with tool markers excluded (so it persists
    /// as a clean answer), the marker-inclusive text the user actually watched,
    /// and a `ToolRun` per call for the message's durable transcript. A live
    /// `_🔧 name_` marker still goes out through `onDelta` so the wait reads as
    /// productive while a tool is running. `onToolRuns` hears of each round's
    /// calls as they finish, for a caller that has to keep them when the answer
    /// is stopped or fails and nothing comes back.
    func streamChatWithTools(
        service: any AIServiceProtocol,
        messages: [ChatMessage],
        systemPrompt: String,
        modelOverride: String?,
        parameters: AIParameters,
        tools: [AITool]?,
        maxToolRounds: Int = 20,
        serverWindow: Int? = nil,
        shouldContinue: @escaping () -> Bool = { true },
        onToolRuns: ([ToolRun]) -> Void = { _ in },
        onDelta: (String) -> Void
    ) async throws -> ToolAugmentedAnswer {
        // Pauses health probing for the duration: a backend that's answering
        // is alive, and probing it under load is what used to knock it out.
        beginRequest()
        defer { endRequest() }

        var working = messages
        let systemPrompt = await Self.systemPrompt(systemPrompt, offering: tools, by: service, model: modelOverride)
        let knownTools = (tools ?? []).map(\.name) + [ToolChoice.askName]
        /// How often each call was made, by its tool and arguments.
        var timesCalled: [String: Int] = [:]
        /// One entry per round of model-generated text; joined at the end so
        /// an answer split across tool rounds reads as paragraphs.
        var answerSegments: [String] = []
        var displayText = ""
        var toolRuns: [ToolRun] = []
        var toolSeconds = 0.0
        var round = 0
        let seesPictures = isKnownToSeePictures(modelOverride, on: service.backend)
        /// Usage accumulates across tool rounds — each round is a separate
        /// backend call, and the answer's cost is all of them together.
        var totalUsage: AIUsage?

        func absorb(_ usage: AIUsage) {
            var running = totalUsage ?? AIUsage()
            running.promptTokens = sum(running.promptTokens, usage.promptTokens)
            running.completionTokens = sum(running.completionTokens, usage.completionTokens)
            running.generationSeconds = sum(running.generationSeconds, usage.generationSeconds)
            running.reachedLengthLimit = running.reachedLengthLimit || usage.reachedLengthLimit
            totalUsage = running
        }

        func answer() -> ToolAugmentedAnswer {
            ToolAugmentedAnswer(
                text: answerSegments
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .joined(separator: "\n\n"),
                displayText: displayText,
                toolRuns: toolRuns,
                usage: totalUsage,
                toolSeconds: toolSeconds
            )
        }

        /// Tools offered this round. Dropped to nil for one closing round once
        /// the cap is reached, so the model has to answer in words.
        var choice = tools.map {
            ToolChoice($0, window: Self.windowForTools(on: service.backend, parameters: parameters, serverWindow: serverWindow), first: ToolChoice.used(in: messages))
        }
        var offeredTools = choice?.offered
        /// Those the model asked for, and how often it did.
        var askedFor: [String] = [], timesAsked = 0

        /// The conversation with tool results cut to what the window holds:
        /// Ollama's, or `serverWindow` where another server says.
        func fitted() -> [ChatMessage] {
            guard round > 0, let window = service.backend == .ollama
                ? parameters.contextLength.map({ min($0, serverWindow ?? $0) }) : serverWindow else { return working }
            return ToolResultFitting.fitted(
                working,
                promptTokens: TokenEstimator.estimate(systemPrompt) + ToolResultFitting.cost(of: offeredTools ?? []),
                window: window
            )
        }

        while true {
            var turnText = ""
            var pending: [AIToolCall] = []

            for try await chunk in service.streamChat(
                messages: fitted(),
                systemPrompt: systemPrompt,
                modelOverride: modelOverride,
                parameters: parameters,
                tools: offeredTools
            ) {
                if !shouldContinue() {
                    answerSegments.append(turnText)
                    return answer()
                }
                switch chunk {
                case .text(let text):
                    turnText += text
                    displayText += text
                    onDelta(text)
                case .toolCall(let call):
                    pending.append(call)
                case .toolCalls(let calls):
                    pending.append(contentsOf: calls)
                case .usage(let usage):
                    absorb(usage)
                case .toolRuns(let runs):
                    // A backend that ran its own tool loop (Apple
                    // Intelligence) reports what it did; there's nothing for
                    // this loop to execute, only to record.
                    toolRuns.append(contentsOf: runs)
                    onToolRuns(runs)
                case .done:
                    break
                }
            }

            answerSegments.append(turnText)

            // Drop malformed calls (empty names) defensively.
            pending = pending.filter { !$0.name.isEmpty }
            pending = pending.map { ToolNaming.corrected($0, among: knownTools) }

            // No tools offered or none requested: this turn is the final answer.
            guard offeredTools != nil, !pending.isEmpty else {
                return answer()
            }
            if !shouldContinue() { return answer() }

            // It wants tools it only knows the names of. That's between it
            // and the app: nothing runs, and nothing is shown.
            if let tools, let current = choice, !current.others.isEmpty,
               pending.allSatisfy({ $0.name == ToolChoice.askName }), timesAsked < 4 {
                timesAsked += 1
                let wanted = pending.flatMap { current.wanted(by: $0.arguments) }
                askedFor = wanted + askedFor
                let next = ToolChoice(
                    tools, window: Self.windowForTools(on: service.backend, parameters: parameters, serverWindow: serverWindow),
                    first: askedFor + ToolChoice.used(in: messages)
                )
                choice = next
                offeredTools = next.offered
                var assistantTurn = ChatMessage(role: .assistant, content: turnText)
                assistantTurn.toolCalls = pending
                working.append(assistantTurn)
                let given = wanted.filter { next.others[$0] == nil }
                for call in pending {
                    var toolMessage = ChatMessage(role: .tool, content: given.isEmpty
                        ? "There's no tool by that name. Use one from the list, or answer without."
                        : ToolChoice.given(tools.filter { given.contains($0.name) }))
                    toolMessage.toolCallID = call.id
                    working.append(toolMessage)
                }
                continue
            }
            pending = pending.filter { $0.name != ToolChoice.askName }
            guard !pending.isEmpty else {
                offeredTools = nil
                continue
            }

            // Safety cap reached with the model still asking for tools.
            // Stopping here used to return whatever text that tool-call turn
            // had, which is usually nothing, so the user got an empty answer.
            // Close the open calls as not run (backends expect every call to
            // get a result) and ask once more with no tools offered.
            if round >= maxToolRounds {
                var assistantTurn = ChatMessage(role: .assistant, content: turnText)
                assistantTurn.toolCalls = pending
                working.append(assistantTurn)
                for call in pending {
                    var toolMessage = ChatMessage(
                        role: .tool,
                        content: "Not run: this answer reached its limit of \(maxToolRounds) tool rounds. Answer now with the information you already have."
                    )
                    toolMessage.toolCallID = call.id
                    working.append(toolMessage)
                }
                offeredTools = nil
                continue
            }
            round += 1

            // Record the assistant's tool-call turn so the follow-up round has
            // coherent context, and show a compact live marker of what ran.
            var assistantTurn = ChatMessage(role: .assistant, content: turnText)
            assistantTurn.toolCalls = pending
            working.append(assistantTurn)

            let marker = "\n\n_🔧 \(pending.map { MCPService.displayName(ofTool: $0.name) }.joined(separator: ", "))_\n\n"
            displayText += marker
            onDelta(marker)

            // Execute (each call is approval-gated inside MCPService.callTool)
            // and feed the results back as tool messages.
            let toolsStarted = Date()
            var results: [AIToolResult] = []
            for call in pending {
                let times = timesCalled["\(call.name) \(call.arguments)", default: 0] + 1
                timesCalled["\(call.name) \(call.arguments)"] = times
                if let refusal = ToolNaming.refusal(of: call, times: times, among: knownTools) {
                    results.append(AIToolResult(toolCallId: call.id, content: refusal, isError: true))
                } else {
                    results += await runToolCalls([call], modelSeesPictures: seesPictures)
                }
            }
            toolSeconds += Date().timeIntervalSince(toolsStarted)
            let earlierRuns = toolRuns.count
            for (call, result) in zip(pending, results) {
                toolRuns.append(ToolRun(
                    name: call.name,
                    arguments: call.arguments,
                    result: result.content,
                    isError: result.isError,
                    seconds: result.seconds,
                    pictures: result.pictures
                ))
                var toolMessage = ChatMessage(role: .tool, content: result.content)
                toolMessage.toolCallID = call.id
                if seesPictures { toolMessage.images = result.pictures }
                working.append(toolMessage)
            }
            working = ToolPictures.keepingNewest(working)

            onToolRuns(Array(toolRuns[earlierRuns...]))

            if !shouldContinue() { return answer() }
            // Loop: stream the model's follow-up turn with the results in context.
        }
    }

    /// What there is to fit tools into, where it's known. Apple's model runs
    /// its tools itself and can't be asked which it wants.
    static func windowForTools(on backend: AIBackend, parameters: AIParameters, serverWindow: Int?) -> Int? {
        switch backend {
        case .ollama: parameters.contextLength.map { min($0, serverWindow ?? $0) } ?? serverWindow
        case .openAICompatible: serverWindow
        case .appleFoundationModels, .none: nil
        }
    }

    /// The instructions with a word on the tools, where there are any. Without
    /// it, small models asked where the shopping list is kept with the folder
    /// it's in open to them.
    static func systemPrompt(
        _ prompt: String, offering tools: [AITool]?, by service: any AIServiceProtocol, model: String?
    ) async -> String {
        guard let tools, !tools.isEmpty, await service.offersTools(to: model) else { return prompt }
        return prompt.isEmpty ? ToolNaming.note : prompt + "\n\n" + ToolNaming.note
    }

    /// The tools an agent may use, honouring its own settings: tools can be
    /// switched off entirely or narrowed to a named subset. nil means "send no
    /// tools", which is what every caller wants when nothing is available.
    ///
    /// Shared so every surface that runs an agent applies the same rules —
    /// agents carry tool settings, and a surface that ignored them would let a
    /// user configure something that silently does nothing.
    func tools(for agent: Agent?) -> [AITool]? {
        guard agent?.allowTools ?? true else { return nil }
        var available = getAvailableTools()
        if let allowed = agent?.allowedToolIDs {
            available = available.filter { allowed.contains($0.name) }
        }
        return available.isEmpty ? nil : available
    }

    /// Gets available tools from MCP service for the current conversation
    func getAvailableTools() -> [AITool] {
        let own = defaults.bool(forKey: CodeRunner.settingsKey) ? [CodeRunner.tool] : []
        guard let mcpService = mcpService else { return own }
        return own + mcpService.availableTools.map { mcpTool in
            AITool(
                id: mcpTool.id,
                name: mcpTool.name,
                description: mcpTool.description ?? "",
                inputSchema: mcpTool.inputSchema
            )
        }
    }

    // MARK: - Cross-backend Resolution

    /// The model a backend answers with when nothing pins one: what an
    /// answer records as its model.
    func defaultModelLabel(for backend: AIBackend) -> String? {
        switch backend {
        case .ollama, .openAICompatible:
            if backend != currentBackend, let known = otherBackendModels[backend] { return known.standard }
            return backend == .ollama ? selectedOllamaModel : selectedOpenAIModel
        case .appleFoundationModels: return "Apple Intelligence"
        case .none: return nil
        }
    }

    /// What a backend other than the current one had when it was last asked
    /// to answer, and the model it uses when nothing names one.
    nonisolated struct OtherBackendModels: Equatable {
        let offered: [String]
        let standard: String
    }

    private var otherBackendModels: [AIBackend: OtherBackendModels] = [:]

    /// Looks up what a backend that isn't the current one has, and returns
    /// the model to use by default there. The saved choice is only checked
    /// while its backend is the current one, so an agent on Ollama was sent
    /// to a model that was never installed, or had been deleted, and failed.
    private func standardModel(on backend: AIBackend, selected: String,
                               loaded: () async -> String?) async -> String {
        let offered = await modelIDs(for: backend)
        guard !offered.isEmpty else {
            otherBackendModels[backend] = nil
            return selected
        }
        var standard = selected
        if let kept = Self.offeredModel(selected, in: offered) {
            standard = kept
        } else if let inMemory = await loaded(), offered.contains(inMemory) {
            standard = inMemory
        } else {
            // Never a cloud model nobody chose.
            standard = offered.first { !runsInCloud($0) } ?? selected
        }
        otherBackendModels[backend] = OtherBackendModels(offered: offered, standard: standard)
        return standard
    }

    private func setStandardModel(on server: OpenAICompatibleService) async {
        let standard = await standardModel(on: .openAICompatible, selected: selectedOpenAIModel) {
            await server.nativeModelListing().flatMap(OpenAICompatibleService.preferredChatModel(from:))
        }
        await server.setModel(standard)
    }

    /// Resolves a live service for a specific backend, regardless of which
    /// one is currently active. This is what lets an agent pinned to Ollama
    /// answer while the app is connected to Apple Intelligence (and lets a
    /// team run mix backends). Falls back to the current service when the
    /// requested backend is unreachable, so a dead pin degrades gracefully
    /// instead of erroring.
    func service(matching backend: AIBackend?) async -> (any AIServiceProtocol)? {
        guard let backend, backend != currentBackend else { return currentService }
        switch backend {
        case .appleFoundationModels:
            if let apple = appleService, await apple.checkAvailability() {
                return apple
            }
        case .ollama:
            if await ollamaService.checkAvailability() {
                // The service's default model is only set when Ollama becomes
                // the active backend — make sure a cross-backend call doesn't
                // run whatever model a previous session left behind.
                let standard = await standardModel(on: .ollama, selected: selectedOllamaModel) { nil }
                await ollamaService.setModel(standard)
                return ollamaService
            }
        case .openAICompatible:
            if let existing = openAIService, await existing.checkAvailability() {
                await setStandardModel(on: existing)
                return existing
            }
            if let created = createOpenAIService(), await created.checkAvailability() {
                openAIService = created
                await setStandardModel(on: created)
                return created
            }
        case .none:
            break
        }
        return currentService
    }

    /// The model `agent` asks for, as `service` should be given it; nil for
    /// the service's own default. A backend is only asked for a model it has:
    /// when an agent's own backend was off, the service standing in for it
    /// used to be asked for that backend's model, and failed. So did an agent
    /// whose model had since been deleted from a backend that wasn't the
    /// current one.
    func model(for agent: Agent?, on service: any AIServiceProtocol) -> String? {
        guard let pinned = agent?.modelID else { return nil }
        if service.backend != currentBackend {
            guard let known = otherBackendModels[service.backend] else { return pinned }
            return Self.offeredModel(pinned, in: known.offered)
        }
        return Self.offeredModel(pinned, in: allAvailableModelIDs)
    }

    /// The model to name, summarize or sort `conversation` with: the one that
    /// last answered it, which is still in memory. The default was used, and
    /// for a chat with a model of its own Ollama loaded the other one just to
    /// write a title, often pushing out the one being talked to. nil for the
    /// service's own default.
    func housekeepingModel(for conversation: Conversation) -> String? {
        Self.housekeepingModel(for: conversation, offered: allAvailableModelIDs)
    }

    nonisolated static func housekeepingModel(for conversation: Conversation, offered: [String]) -> String? {
        let answered = conversation.messages.last { $0.role == .assistant && $0.modelUsed != nil }?.modelUsed
        return (answered ?? conversation.modelOverride).flatMap { offeredModel($0, in: offered) }
    }

    /// `name` as the backend lists it: Ollama calls "llava" "llava:latest",
    /// and an agent asking for the short name (one that was imported, or
    /// written by hand) quietly got the default model instead. nil if it
    /// isn't offered.
    nonisolated static func offeredModel(_ name: String, in offered: [String]) -> String? {
        if offered.contains(name) { return name }
        let latest = name + ":latest"
        return !name.contains(":") && offered.contains(latest) ? latest : nil
    }

    /// Whether a specific backend is reachable right now. Used by the agent
    /// editor to hint at dead pins.
    func isBackendAvailable(_ backend: AIBackend) async -> Bool {
        switch backend {
        case .appleFoundationModels:
            guard let apple = appleService else { return false }
            return await apple.checkAvailability()
        case .ollama:
            return await ollamaService.checkAvailability()
        case .openAICompatible:
            if let existing = openAIService { return await existing.checkAvailability() }
            guard let created = createOpenAIService() else { return false }
            return await created.checkAvailability()
        case .none:
            return false
        }
    }

    /// Model IDs offered by a specific backend, fetched live when that
    /// backend isn't the active one. Drives the agent editor's model picker.
    func modelIDs(for backend: AIBackend) async -> [String] {
        switch backend {
        case .ollama:
            if backend == currentBackend, !availableModels.isEmpty {
                return chatOllamaModels.map(\.name)
            }
            return (try? await ollamaService.listModels())?.filter { !$0.isForEmbeddings }.map(\.name) ?? []
        case .openAICompatible:
            if backend == currentBackend, !availableOpenAIModels.isEmpty {
                return chatOpenAIModels.map(\.id)
            }
            guard let server = openAIService ?? createOpenAIService() else { return [] }
            return ((try? await server.listModels()) ?? []).map(\.id).filter { !Self.isEmbeddingModel($0, types: nil) }
        case .appleFoundationModels, .none:
            return []
        }
    }

    /// The model name a given agent will actually answer with right now,
    /// for display ("Ollama · qwen3:8b"). Purely cosmetic — the authoritative
    /// resolution happens at generation time. A pinned model the current
    /// backend no longer has isn't named: the default answers in its place,
    /// and the agent used to be shown with a model that had been deleted.
    func resolvedModelDescription(for agent: Agent?) -> String {
        let backend = agent?.backend ?? currentBackend
        let offered = backend == currentBackend ? allAvailableModelIDs : otherBackendModels[backend]?.offered ?? []
        let model: String
        if let pinned = agent?.modelID,
           let named = offered.isEmpty ? pinned : Self.offeredModel(pinned, in: offered) {
            model = named
        } else {
            switch backend {
            case .ollama, .openAICompatible: model = defaultModelLabel(for: backend) ?? "—"
            case .appleFoundationModels: model = "on-device"
            case .none: model = "—"
            }
        }
        switch backend {
        case .appleFoundationModels: return "Apple Intelligence"
        case .none: return "No backend"
        default: return "\(backend.rawValue) · \(model)"
        }
    }

    // MARK: - Model Management

    /// Streams the download of an Ollama model (the in-app "pull").
    func pullOllamaModel(_ name: String) -> AsyncThrowingStream<OllamaPullProgress, Error> {
        ollamaService.pullModel(name)
    }

    /// Deletes a local Ollama model and refreshes the model list.
    func deleteOllamaModel(_ name: String) async throws {
        try await ollamaService.deleteModel(name)
        await loadOllamaModels()
    }

    /// Refreshes the active backend's model list (after pulls/deletes).
    func refreshModelList() async {
        switch currentBackend {
        case .ollama:
            await loadOllamaModels()
        case .openAICompatible:
            if let service = openAIService { await loadOpenAIModels(service) }
        case .appleFoundationModels, .none:
            break
        }
    }

    /// Picks up models pulled or removed outside the app (`ollama pull` in
    /// Terminal, a download in LM Studio) on coming back to it. They were
    /// missing from every model menu until the next launch or reconnect.
    /// A server that doesn't answer leaves the list as it is.
    func noticeModelChanges() async {
        guard activeRequests == 0, !isCheckingAvailability else { return }
        switch currentBackend {
        case .ollama:
            guard let listed = try? await ollamaService.listModels(), currentBackend == .ollama,
                  Self.hasChanged(from: availableModels.map(\.name), to: listed.map(\.name)) else { return }
            await loadOllamaModels()
        case .openAICompatible:
            guard let service = openAIService, let listed = try? await service.listModels(),
                  Self.hasChanged(from: availableOpenAIModels.map(\.id), to: listed.map(\.id)) else { return }
            await loadOpenAIModels(service)
        case .appleFoundationModels, .none:
            break
        }
    }

    /// Whether the models differ, in whatever order they're listed.
    nonisolated static func hasChanged(from known: [String], to listed: [String]) -> Bool {
        Set(known) != Set(listed)
    }

    // MARK: - Detection

    /// Probes each backend and connects to the best available one.
    ///
    /// Call this on app launch and whenever the user changes their preference.
    func detectAndConnect() async {
        await detect(announcing: true)
    }

    /// Detection behind `detectAndConnect`. The background poll runs it
    /// without announcing: with nothing connected it re-detects every few
    /// seconds, and the status line used to flash "Checking AI
    /// availability..." each time.
    ///
    /// Only the detection started last connects anything. Changing the
    /// backend or address while one was still probing left two running, and
    /// whichever finished last won: often the slow one, with the old choice.
    private func detect(announcing: Bool) async {
        let ticket = detections.issue()
        var awaited = Task { await connect(announcing: announcing) { self.detections.isLatest(ticket) } }
        latestDetection = awaited
        await awaited.value
        // Overtaken: callers go on to use what's connected, so they wait for
        // the one that decides it.
        while let newer = latestDetection, newer != awaited {
            awaited = newer
            await awaited.value
        }
    }

    @ObservationIgnored private let detections = LatestTicket()
    @ObservationIgnored private var latestDetection: Task<Void, Never>?

    private func connect(announcing: Bool, isCurrent: () -> Bool) async {
        if announcing {
            isCheckingAvailability = true
            statusMessage = "Checking AI availability..."
        }
        serverNeedingToken = nil
        serverStillLoading = nil
        serverHasNoChatModel = false
        // Made again from the address and token in Settings when next needed.
        // Agents pinned to this server kept using the old ones after a change
        // made while another backend was active.
        openAIService = nil
        otherBackendModels = [:]
        if preferredBackend != .openAICompatible { configuredServerProblem = nil }

        // 1. Honour the user's explicit preference if the backend is reachable.
        if let preferred = preferredBackend {
            switch preferred {
            case .appleFoundationModels:
                if let apple = appleService, await apple.checkAvailability() {
                    guard isCurrent() else { return }
                    currentService = apple
                    currentBackend = .appleFoundationModels
                    statusMessage = "Connected to Apple Intelligence"
                    isCheckingAvailability = false
                    return
                }
            case .ollama:
                if await ollamaService.checkAvailability() {
                    await ollamaService.setModel(selectedOllamaModel)
                    guard isCurrent() else { return }
                    currentService = ollamaService
                    currentBackend = .ollama
                    statusMessage = "Connected to Ollama (\(selectedOllamaModel))"
                    await loadOllamaModels()
                    guard isCurrent() else { return }
                    isCheckingAvailability = false
                    return
                }
            case .openAICompatible:
                if let service = createOpenAIService(),
                   await probeConfigured(service, isCurrent: isCurrent) {
                    await service.setModel(selectedOpenAIModel)
                    guard isCurrent() else { return }
                    openAIService = service
                    currentService = service
                    currentBackend = .openAICompatible
                    statusMessage = "Connected to \(openAIServerName)"
                    await loadOpenAIModels(service)
                    guard isCurrent() else { return }
                    isCheckingAvailability = false
                    return
                }
            case .none:
                break
            }
        }

        guard isCurrent() else { return }

        // 2. Auto-detect: Apple Intelligence → Ollama → OpenAI-compatible → none.
        if let apple = appleService, await apple.checkAvailability() {
            guard isCurrent() else { return }
            currentService = apple
            currentBackend = .appleFoundationModels
            statusMessage = "Connected to Apple Intelligence"
        } else if await ollamaService.checkAvailability() {
            await ollamaService.setModel(selectedOllamaModel)
            guard isCurrent() else { return }
            currentService = ollamaService
            currentBackend = .ollama
            statusMessage = "Connected to Ollama (\(selectedOllamaModel))"
            await loadOllamaModels()
        } else if let detected = await autoDetectOpenAIServer() {
            guard isCurrent() else { return }
            openAIService = detected.service
            currentService = detected.service
            currentBackend = .openAICompatible
            openAIServerName = detected.name
            statusMessage = "Connected to \(detected.name)"
            await loadOpenAIModels(detected.service)
        } else {
            guard isCurrent() else { return }
            currentService = nil
            currentBackend = .none
            statusMessage = serverNeedingToken.map {
                "\($0.name) is running, but " + OpenAICompatibleService.authFailureMessage(backendName: "it", sentToken: $0.sentToken)
            } ?? serverStillLoading.map { "\($0) is still loading its model" } ?? "No AI backend available"
            availableModels = []
            availableOpenAIModels = []
            openAIModelTypes = nil
            openAIModelWindows = [:]
        }

        guard isCurrent() else { return }
        isCheckingAvailability = false
    }

    /// Re-probes all backends (convenience wrapper for pull-to-refresh, etc.).
    func refresh() async {
        await detectAndConnect()
    }

    /// Picks the model a backend answers with by default.
    ///
    /// Model pickers used to re-run full detection for this, which probed
    /// every backend and flashed "Checking…" just to change a name.
    func selectModel(_ name: String, for backend: AIBackend) async {
        otherBackendModels[backend] = nil
        switch backend {
        case .ollama:
            selectedOllamaModel = name
            await ollamaService.setModel(name)
            if currentBackend == .ollama {
                statusMessage = "Connected to Ollama (\(name))"
            }
        case .openAICompatible:
            selectedOpenAIModel = name
            await openAIService?.setModel(name)
            if let current = currentService as? OpenAICompatibleService {
                await current.setModel(name)
            }
        case .appleFoundationModels, .none:
            break
        }
    }

    // MARK: - Private Helpers
    
    /// Creates an OpenAI-compatible service from user preferences.
    private func createOpenAIService() -> OpenAICompatibleService? {
        // Not URL(string:): it takes "localhost:1234" for a scheme.
        guard let url = OpenAICompatibleService.baseURL(from: openAIServerURL) else { return nil }
        let preset = LocalAIServerPreset.presets.first { $0.id == selectedPresetID }
        let name = preset?.name ?? "OpenAI Compatible"
        openAIServerName = name
        return OpenAICompatibleService(baseURL: url, model: selectedOpenAIModel, displayName: name, apiKey: openAIAPIKey)
    }
    
    /// Probes the user's configured server, noting when it wants a token.
    private func probeConfigured(_ service: OpenAICompatibleService, isCurrent: () -> Bool) async -> Bool {
        let result = await service.probe()
        // Entered since: what the old address answered says nothing now.
        guard isCurrent() else { return false }
        configuredServerProblem = OpenAICompatibleService.baseURL(from: openAIServerURL).flatMap {
            OpenAICompatibleService.problem(result, backendName: openAIServerName, baseURL: $0, sentToken: service.sendsToken)
        }
        switch result {
        case .available: return true
        case .needsAuthentication:
            serverNeedingToken = (openAIServerName, service.sendsToken)
            return false
        case .loading:
            serverStillLoading = openAIServerName
            return false
        case .needsHTTPS, .unavailable: return false
        }
    }

    /// Why the server entered in Settings didn't connect, or nil. When
    /// another backend took over, the status only said what that one was.
    private(set) var configuredServerProblem: String?

    /// Set during detection when a server answered but refused us for lack of
    /// a valid API token, so the status can say so instead of "unavailable".
    @ObservationIgnored private var serverNeedingToken: (name: String, sentToken: Bool)?

    /// Set during detection when a server answered that its model isn't in
    /// memory yet. It looked as if nothing was running.
    @ObservationIgnored private var serverStillLoading: String?

    /// Scans common local AI server ports to auto-detect running servers.
    private func autoDetectOpenAIServer() async -> (service: OpenAICompatibleService, name: String)? {
        // Only scan the most common, non-conflicting ports
        let scannablePresets = LocalAIServerPreset.presets.filter { $0.id != "custom" && $0.id != "localai" }
        
        for preset in scannablePresets {
            // The token only goes to the server the user configured it for,
            // never to whatever else happens to be listening on another port.
            let isConfiguredServer = OpenAICompatibleService.baseURL(from: openAIServerURL).map { Self.sameServer(preset.defaultURL, $0) } ?? false
            let service = OpenAICompatibleService(
                baseURL: preset.defaultURL,
                model: "default",
                displayName: preset.name,
                apiKey: isConfiguredServer ? openAIAPIKey : nil
            )
            switch await service.probe() {
            case .available:
                return (service, preset.name)
            case .needsAuthentication:
                serverNeedingToken = (preset.name, service.sendsToken)
            case .loading:
                serverStillLoading = preset.name
            case .needsHTTPS, .unavailable:
                break
            }
        }
        return nil
    }

    /// Whether a model is likely to accept images, judged by its name.
    ///
    /// Families are matched rather than exact tags, so new sizes and quants of
    /// a known vision family count. It's a heuristic for a UI hint: a model
    /// that can't see the image says so, and nothing is blocked on this.
    nonisolated static func modelLikelySupportsImages(_ model: String) -> Bool {
        let name = model.lowercased()
        let markers = [
            "llava", "vision", "-vl", "vl:", "qwen2.5vl", "qwen3vl", "gemma3", "gemma-3",
            "qwen3.5", "qwen3.6", "qwen3.8", "qwen4", "gemma4", "gemma-4",
            "minicpm-v", "moondream", "llama4", "mistral-small3.1", "mistral-small3.2",
            "pixtral", "internvl", "cogvlm", "smolvlm", "bakllava", "granite3.2-vision"
        ]
        return markers.contains { name.contains($0) }
    }

    /// Whether a server's model is one for embeddings: as LM Studio types it,
    /// or going by its name.
    nonisolated static func isEmbeddingModel(_ model: String, types: [String: String]?) -> Bool {
        if let type = types?[model] { return type == "embeddings" || type == "decision" }
        return modelLikelyEmbeds(model)
    }

    /// Whether a model's name is that of an embedding model
    /// ("nomic-embed-text", "BAAI/bge-m3", "all-minilm:22m").
    nonisolated static func modelLikelyEmbeds(_ model: String) -> Bool {
        let name = model.lowercased()
        if name.contains("embed") || name.contains("minilm") { return true }
        let short = name.split(separator: "/").last ?? ""
        return ["bge-", "gte-", "e5-", "multilingual-e5"].contains { short.hasPrefix($0) }
    }

    /// Whether two URLs point at the same host and port.
    nonisolated static func sameServer(_ a: URL, _ b: URL) -> Bool {
        func normalizedHost(_ url: URL) -> String {
            let host = url.host?.lowercased() ?? ""
            return host == "127.0.0.1" ? "localhost" : host
        }
        return normalizedHost(a) == normalizedHost(b) && a.port == b.port
    }
    
    /// Starts a background polling task that checks for backends silently
    private func startPolling() {
        pollingTask = Task { [weak self] in
            while !Task.isCancelled {
                // `try?` would swallow the cancellation error the sleep
                // throws, letting one more check run after the task was
                // cancelled — which is exactly when something else has just
                // taken ownership of the connection.
                let interval = self?.nextPollInterval ?? .seconds(3)
                do {
                    try await Task.sleep(for: interval)
                } catch {
                    return
                }

                guard let self = self else { break }
                await self.performSilentCheck()
                self.searchPolls = Self.isLooking(current: self.currentBackend, preferred: self.preferredBackend)
                    ? self.searchPolls + 1 : 0
            }
        }
    }
    
    /// Every 3 seconds for the first minute of looking for a backend, or for
    /// the preferred one to come up; every 10 after that, and once settled.
    /// Probing a healthy local server every 3 seconds for as long as the app
    /// ran woke the Mac for nothing, and so did probing five ports every 3
    /// seconds, all day, on a Mac with no server installed.
    private var nextPollInterval: Duration {
        Self.pollInterval(current: currentBackend, preferred: preferredBackend, searchPolls: searchPolls)
    }

    /// Polls at the quick pace before slowing down: about a minute.
    nonisolated static let quickSearchPolls = 20

    /// Nothing is connected, or something other than the preferred backend is.
    nonisolated static func isLooking(current: AIBackend, preferred: AIBackend?) -> Bool {
        if current == .none { return true }
        if let preferred, preferred != .none, preferred != current { return true }
        return false
    }

    nonisolated static func pollInterval(current: AIBackend, preferred: AIBackend?, searchPolls: Int = 0) -> Duration {
        guard isLooking(current: current, preferred: preferred) else { return .seconds(10) }
        return searchPolls < quickSearchPolls ? .seconds(3) : .seconds(10)
    }

    /// Silently checks if a better AI backend has come online, or if our current one dropped.
    /// Internal rather than private so tests can drive one poll tick directly.
    func performSilentCheck() async {
        guard !isCheckingAvailability else { return }

        if MemoryPressureMonitor.shared.isUnderPressure { return }

        // A backend that's mid-generation is alive by definition. Probing it
        // anyway was actively harmful: local servers saturate the CPU while
        // generating, the health request gets starved, and a single missed
        // probe used to tear down the working connection — leaving
        // `currentService` nil and the next request failing with "No AI
        // backend available" while the model was still happily running. That
        // lands hardest on Shortcuts and scheduled runs, where nobody is
        // watching to retry.
        guard activeRequests == 0 else {
            consecutiveHealthFailures = 0
            return
        }

        if currentBackend == .none {
            // Nothing connected — try to find anything
            await detect(announcing: false)
            return
        }

        // The user chose a backend but we're on a fallback (it was down at
        // launch, or dropped and re-detection picked something else). Without
        // this the app stayed on the fallback for the rest of the session:
        // the poll only ever re-probed the *current* backend, which is healthy,
        // so nothing ever moved it back to the one the user picked.
        if let preferred = preferredBackend, preferred != .none, preferred != currentBackend {
            if await isPreferredReachable(preferred), activeRequests == 0, !isCheckingAvailability {
                await detectAndConnect()
                return
            }
        }

        let stillUp: Bool
        switch currentBackend {
        case .ollama, .openAICompatible:
            // Probe the service actually in use (the same instance requests go
            // to), not a sibling that merely shares its backend type.
            stillUp = await currentService?.checkAvailability() ?? false
        case .appleFoundationModels, .none:
            // On-device: nothing to probe over the network.
            stillUp = true
        }

        // A generation may have started while the probe was suspended — and
        // the probe is then exactly the starved request this guard exists for.
        guard activeRequests == 0 else {
            consecutiveHealthFailures = 0
            return
        }

        if stillUp {
            // Moving back to the preferred backend once it appears is handled
            // above, before the probe.
            consecutiveHealthFailures = 0
            // Up, but with nothing to answer with: one may have come since.
            if currentBackend == .openAICompatible ? serverHasNoChatModel
                : currentBackend == .ollama && chatOllamaModels.isEmpty {
                await refreshModelList()
            }
            return
        }

        // Only give up on a connection after it fails twice in a row. One
        // missed probe is far more often a busy machine than a dead server,
        // and re-detecting costs the user their selected backend and model.
        consecutiveHealthFailures += 1
        guard consecutiveHealthFailures >= Self.healthFailuresBeforeRedetect else { return }
        consecutiveHealthFailures = 0
        await detect(announcing: false)
    }

    /// Probes the preferred backend exactly the way `detectAndConnect` step 1
    /// will connect to it. For an OpenAI-compatible server that means the
    /// user's configured URL, not whichever server auto-detection found: if
    /// the two differed, the probe could succeed while the reconnect failed,
    /// re-running detection every poll.
    private func isPreferredReachable(_ backend: AIBackend) async -> Bool {
        switch backend {
        case .appleFoundationModels:
            guard let apple = appleService else { return false }
            return await apple.checkAvailability()
        case .ollama:
            return await ollamaService.checkAvailability()
        case .openAICompatible:
            guard let url = OpenAICompatibleService.baseURL(from: openAIServerURL) else { return false }
            // With the token: a server that asks for one looked offline here,
            // so LocalMind never went back to it after falling back.
            return await OpenAICompatibleService(baseURL: url, model: selectedOpenAIModel, displayName: "probe", apiKey: openAIAPIKey)
                .checkAvailability()
        case .none:
            return false
        }
    }

    /// Fetches the model list from Ollama and stores it in `availableModels`,
    /// then makes sure the selected model is one that's actually installed.
    private func loadOllamaModels() async {
        do {
            availableModels = try await ollamaService.listModels()
        } catch {
            availableModels = []
            return
        }
        guard currentBackend == .ollama else { return }

        // Connected-but-unusable used to look exactly like connected: the
        // status read "Connected to Ollama (qwen3:8b)" on a server with no
        // models, or after the selected one was deleted, and every message
        // then failed with a model-not-found error.
        await selectInstalledModel()
        // Not waited for: connecting shouldn't take longer for it.
        Task { await loadOllamaCapabilities() }
    }

    /// What each model can do, as Ollama says it. Names and families are only
    /// a guess, and none covers the models of next year.
    private func loadOllamaCapabilities() async {
        let known = await ollamaService.capabilities(of: availableModels)
        ollamaContextLimits = await ollamaService.contextLimits()
        if currentBackend == .ollama { brieflyThinkingModels = await ollamaService.modelsThinkingBriefly() }
        for index in availableModels.indices {
            availableModels[index].capabilities = known[availableModels[index].name] ?? availableModels[index].capabilities
        }
        if currentBackend == .ollama { await selectInstalledModel() }
    }

    private func selectInstalledModel() async {
        let installed = chatOllamaModels.map(\.name)
        if installed.isEmpty {
            statusMessage = availableModels.isEmpty
                ? "Ollama is running but has no models — pull one to start"
                : "Ollama is running but has no model that can chat — pull one to start"
        } else if let replacement = Self.reconciledModel(
            selected: selectedOllamaModel, installed: installed,
            local: chatOllamaModels.filter { !$0.runsInCloud }.map(\.name)
        ) {
            guard replacement != selectedOllamaModel else { return }
            selectedOllamaModel = replacement
            await ollamaService.setModel(replacement)
            statusMessage = "Connected to Ollama (\(replacement))"
        } else {
            statusMessage = "Ollama only has cloud models — pull one that runs on this Mac, or choose a cloud one"
        }
    }

    /// Whether the model called `name` is one of Ollama's cloud models.
    private func runsInCloud(_ name: String) -> Bool {
        availableModels.first { $0.name == name }?.runsInCloud ?? OllamaModel.isCloudName(name)
    }

    /// What to say beside the message box when `model` (or the selected one)
    /// is one of Ollama's cloud models; nil when it runs on this Mac. They
    /// look like any other in the list, and nothing said that what's asked
    /// of one leaves the Mac.
    func cloudNotice(for model: String?) -> String? {
        guard let name = model ?? (currentBackend == .ollama ? selectedOllamaModel : nil) else { return nil }
        guard runsInCloud(name) else { return nil }
        return "\(name) runs on Ollama's servers, not on this Mac. This chat, and any documents or memories used in it, are sent there."
    }

    /// The model to use given what's installed: the selection if present
    /// (allowing the implicit `:latest` tag), else the first of those that
    /// run on this Mac. nil when there is none: a cloud model is only used
    /// when it's chosen.
    nonisolated static func reconciledModel(selected: String, installed: [String], local: [String]? = nil) -> String? {
        guard !installed.isEmpty else { return nil }
        if installed.contains(selected) { return selected }
        if !selected.contains(":"), installed.contains("\(selected):latest") { return "\(selected):latest" }
        return (local ?? installed).first { !OllamaModel.isCloudName($0) }
    }
    
    /// Fetches the model list from an OpenAI-compatible server.
    private func loadOpenAIModels(_ service: OpenAICompatibleService) async {
        do {
            let listed = try await service.listModels()
            let native = await service.nativeModelListing()
            // Another server may have been connected meanwhile; this one's
            // models aren't its.
            guard openAIService === service else { return }
            availableOpenAIModels = listed
            openAIModelWindows = LMStudioModel.windows(in: native ?? [])
            openAIModelsThatThink = Set((native ?? []).filter(\.hasThinkingSwitch).map(\.id))
            brieflyThinkingModels = Set((native ?? []).filter(\.canThinkBriefly).map(\.id))
            openAIServerCanSkipThinking = OpenAICompatibleService.canSkipThinking(listed)
            openAIModelTypes = native.map { listing in
                Dictionary(listing.compactMap { model in model.type.map { (model.id, $0) } },
                           uniquingKeysWith: { first, _ in first })
            }
            // The selection carries over from the last session, maybe from
            // another server. Keep it when this server offers it. Otherwise
            // prefer what the server says is loaded: LM Studio lists every
            // downloaded model, and "first listed" picked a 40M helper model
            // that then labelled answers it didn't write. Skip embedding
            // models when falling back. An auto-detected server was also
            // never told the selection at all, and asked for "default".
            // Where the server gives no types, a name that looks like an
            // embedding model's is only a guess.
            let offered = chatOpenAIModels.isEmpty && openAIModelTypes == nil ? listed.map(\.id) : chatOpenAIModels.map(\.id)
            serverHasNoChatModel = offered.isEmpty
            if currentBackend == .openAICompatible {
                statusMessage = offered.isEmpty
                    ? "\(openAIServerName) is running but has no model that can chat — get or load one there"
                    : "Connected to \(openAIServerName)"
            }
            if !offered.isEmpty, !offered.contains(selectedOpenAIModel) {
                var choice = native.flatMap(OpenAICompatibleService.preferredChatModel(from:))
                if let picked = choice, !offered.contains(picked) { choice = nil }
                selectedOpenAIModel = choice ?? offered[0]
            }
            await service.setModel(selectedOpenAIModel)
        } catch {
            guard openAIService === service else { return }
            availableOpenAIModels = []
            openAIModelTypes = nil
            openAIModelWindows = [:]
            serverHasNoChatModel = false
        }
    }
}
