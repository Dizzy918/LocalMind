//
//  AIServiceManager.swift
//  LocalMind
//
//  Created by Radoslav Slavov on 20.06.26.
//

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

    /// The active parameters for generation, persisted in `UserDefaults`.
    var aiParameters: AIParameters {
        get {
            if let data = defaults.data(forKey: "aiParameters"),
               let decoded = try? JSONDecoder().decode(AIParameters.self, from: data) {
                return decoded
            }
            return .default
        }
        set {
            if let encoded = try? JSONEncoder().encode(newValue) {
                defaults.set(encoded, forKey: "aiParameters")
            }
        }
    }
    
    /// Whether `model` (or the selected Ollama model) can take an image.
    /// Non-Ollama backends are assumed capable and report their own errors.
    func supportsVision(model: String? = nil) -> Bool {
        guard currentBackend == .ollama else { return true }
        let name = model ?? selectedOllamaModel
        if let listed = availableModels.first(where: { $0.name == name }) {
            return listed.supportsVision
        }
        return OllamaModel.nameLooksVisionCapable(name)
    }

    /// Unified list of available model IDs for the current backend
    var allAvailableModelIDs: [String] {
        switch currentBackend {
        case .ollama:
            return availableModels.map { $0.name }
        case .openAICompatible:
            return availableOpenAIModels.map { $0.id }
        case .appleFoundationModels, .none:
            return []
        }
    }

    // MARK: - Private Services

    private let ollamaService = OllamaService()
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
    private nonisolated(unsafe) var pollingTask: Task<Void, Never>?
    
    /// Reference to MCP service for tool integration
    weak var mcpService: MCPService?

    // MARK: - Initialization

    /// Where the manager's settings live. `.standard` in the app; tests pass
    /// an isolated suite so they can't change — or be changed by — the
    /// developer's real preferences, or a parallel test process.
    @ObservationIgnored let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        selectedOllamaModel = defaults.string(forKey: "selectedOllamaModel") ?? "qwen3:8b"
        openAIServerURL = defaults.string(forKey: "openAIServerURL") ?? "http://localhost:1234"
        selectedOpenAIModel = defaults.string(forKey: "selectedOpenAIModel") ?? "default"
        selectedPresetID = defaults.string(forKey: "selectedPresetID") ?? "lmstudio"

        // Create Apple FM service if the framework is available at runtime.
        if #available(macOS 26.0, *) {
            appleService = AppleFoundationModelService()
        }
        
        startPolling()
    }
    
    deinit {
        pollingTask?.cancel()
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
    }

    func endRequest() {
        activeRequests = max(0, activeRequests - 1)
    }

    /// Runs tool calls and returns their results paired with the originating
    /// call id, so they can be fed back to the model as `.tool` messages.
    func runToolCalls(_ calls: [AIToolCall]) async -> [AIToolResult] {
        guard let mcpService else {
            return calls.map { AIToolResult(toolCallId: $0.id, content: "No tool backend is connected.", isError: true) }
        }
        var results: [AIToolResult] = []
        for call in calls {
            let started = Date()
            do {
                let argsData = call.arguments.data(using: .utf8) ?? Data()
                let args = (try? JSONSerialization.jsonObject(with: argsData) as? [String: Any]) ?? [:]
                let content = try await mcpService.callTool(name: call.name, arguments: args)
                let textParts = content.compactMap { $0.text }.joined(separator: "\n")
                results.append(AIToolResult(
                    toolCallId: call.id,
                    content: textParts.isEmpty ? "(empty result)" : textParts,
                    seconds: Date().timeIntervalSince(started)
                ))
            } catch {
                results.append(AIToolResult(
                    toolCallId: call.id,
                    content: "Error — \(error.localizedDescription)",
                    isError: true,
                    seconds: Date().timeIntervalSince(started)
                ))
            }
        }
        return results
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
    /// productive while a tool is running.
    func streamChatWithTools(
        service: any AIServiceProtocol,
        messages: [ChatMessage],
        systemPrompt: String,
        modelOverride: String?,
        parameters: AIParameters,
        tools: [AITool]?,
        maxToolRounds: Int = 5,
        shouldContinue: @escaping () -> Bool = { true },
        onDelta: (String) -> Void
    ) async throws -> ToolAugmentedAnswer {
        // Pauses health probing for the duration: a backend that's answering
        // is alive, and probing it under load is what used to knock it out.
        beginRequest()
        defer { endRequest() }

        var working = messages
        /// One entry per round of model-generated text; joined at the end so
        /// an answer split across tool rounds reads as paragraphs.
        var answerSegments: [String] = []
        var displayText = ""
        var toolRuns: [ToolRun] = []
        var round = 0
        /// Usage accumulates across tool rounds — each round is a separate
        /// backend call, and the answer's cost is all of them together.
        var totalUsage: AIUsage?

        func absorb(_ usage: AIUsage) {
            var running = totalUsage ?? AIUsage()
            running.promptTokens = sum(running.promptTokens, usage.promptTokens)
            running.completionTokens = sum(running.completionTokens, usage.completionTokens)
            running.generationSeconds = sum(running.generationSeconds, usage.generationSeconds)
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
                usage: totalUsage
            )
        }

        /// Tools offered this round. Dropped to nil for one closing round once
        /// the cap is reached, so the model has to answer in words.
        var offeredTools = tools

        while true {
            var turnText = ""
            var pending: [AIToolCall] = []

            for try await chunk in service.streamChat(
                messages: working,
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
                case .done:
                    break
                }
            }

            answerSegments.append(turnText)

            // Drop malformed calls (empty names) defensively.
            pending = pending.filter { !$0.name.isEmpty }

            // No tools offered or none requested: this turn is the final answer.
            guard offeredTools != nil, !pending.isEmpty else {
                return answer()
            }
            if !shouldContinue() { return answer() }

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

            let marker = "\n\n_🔧 \(pending.map(\.name).joined(separator: ", "))_\n\n"
            displayText += marker
            onDelta(marker)

            // Execute (each call is approval-gated inside MCPService.callTool)
            // and feed the results back as tool messages.
            let results = await runToolCalls(pending)
            for (call, result) in zip(pending, results) {
                toolRuns.append(ToolRun(
                    name: call.name,
                    arguments: call.arguments,
                    result: result.content,
                    isError: result.isError,
                    seconds: result.seconds
                ))
                var toolMessage = ChatMessage(role: .tool, content: result.content)
                toolMessage.toolCallID = call.id
                working.append(toolMessage)
            }

            if !shouldContinue() { return answer() }
            // Loop: stream the model's follow-up turn with the results in context.
        }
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
        guard let mcpService = mcpService else { return [] }
        return mcpService.availableTools.map { mcpTool in
            AITool(
                id: mcpTool.id,
                name: mcpTool.name,
                description: mcpTool.description ?? "",
                inputSchema: mcpTool.inputSchema
            )
        }
    }

    // MARK: - Cross-backend Resolution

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
                await ollamaService.setModel(selectedOllamaModel)
                return ollamaService
            }
        case .openAICompatible:
            if let existing = openAIService, await existing.checkAvailability() {
                return existing
            }
            if let created = createOpenAIService(), await created.checkAvailability() {
                openAIService = created
                return created
            }
        case .none:
            break
        }
        return currentService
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
                return availableModels.map(\.name)
            }
            return (try? await ollamaService.listModels())?.map(\.name) ?? []
        case .openAICompatible:
            if backend == currentBackend, !availableOpenAIModels.isEmpty {
                return availableOpenAIModels.map(\.id)
            }
            if let existing = openAIService {
                return (try? await existing.listModels())?.map(\.id) ?? []
            }
            if let created = createOpenAIService() {
                return (try? await created.listModels())?.map(\.id) ?? []
            }
            return []
        case .appleFoundationModels, .none:
            return []
        }
    }

    /// The model name a given agent will actually answer with right now,
    /// for display ("Ollama · qwen3:8b"). Purely cosmetic — the authoritative
    /// resolution happens at generation time.
    func resolvedModelDescription(for agent: Agent?) -> String {
        let backend = agent?.backend ?? currentBackend
        let model: String
        if let pinned = agent?.modelID {
            model = pinned
        } else {
            switch backend {
            case .ollama: model = selectedOllamaModel
            case .openAICompatible: model = selectedOpenAIModel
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

    // MARK: - Detection

    /// Probes each backend and connects to the best available one.
    ///
    /// Call this on app launch and whenever the user changes their preference.
    func detectAndConnect() async {
        isCheckingAvailability = true
        statusMessage = "Checking AI availability..."
        serverNeedingToken = nil

        // 1. Honour the user's explicit preference if the backend is reachable.
        if let preferred = preferredBackend {
            switch preferred {
            case .appleFoundationModels:
                if let apple = appleService, await apple.checkAvailability() {
                    currentService = apple
                    currentBackend = .appleFoundationModels
                    statusMessage = "Connected to Apple Intelligence"
                    isCheckingAvailability = false
                    return
                }
            case .ollama:
                if await ollamaService.checkAvailability() {
                    await ollamaService.setModel(selectedOllamaModel)
                    currentService = ollamaService
                    currentBackend = .ollama
                    statusMessage = "Connected to Ollama (\(selectedOllamaModel))"
                    await loadOllamaModels()
                    isCheckingAvailability = false
                    return
                }
            case .openAICompatible:
                if let service = createOpenAIService(),
                   await probeConfigured(service) {
                    await service.setModel(selectedOpenAIModel)
                    openAIService = service
                    currentService = service
                    currentBackend = .openAICompatible
                    statusMessage = "Connected to \(openAIServerName)"
                    await loadOpenAIModels(service)
                    isCheckingAvailability = false
                    return
                }
            case .none:
                break
            }
        }

        // 2. Auto-detect: Apple Intelligence → Ollama → OpenAI-compatible → none.
        if let apple = appleService, await apple.checkAvailability() {
            currentService = apple
            currentBackend = .appleFoundationModels
            statusMessage = "Connected to Apple Intelligence"
        } else if await ollamaService.checkAvailability() {
            await ollamaService.setModel(selectedOllamaModel)
            currentService = ollamaService
            currentBackend = .ollama
            statusMessage = "Connected to Ollama (\(selectedOllamaModel))"
            await loadOllamaModels()
        } else if let detected = await autoDetectOpenAIServer() {
            openAIService = detected.service
            currentService = detected.service
            currentBackend = .openAICompatible
            openAIServerName = detected.name
            statusMessage = "Connected to \(detected.name)"
            await loadOpenAIModels(detected.service)
        } else {
            currentService = nil
            currentBackend = .none
            statusMessage = serverNeedingToken.map {
                "\($0) is running but needs an API token. Add it in Settings → OpenAI-Compatible Server."
            } ?? "No AI backend available"
            availableModels = []
            availableOpenAIModels = []
        }

        isCheckingAvailability = false
    }

    /// Re-probes all backends (convenience wrapper for pull-to-refresh, etc.).
    func refresh() async {
        await detectAndConnect()
    }

    // MARK: - Private Helpers
    
    /// Creates an OpenAI-compatible service from user preferences.
    private func createOpenAIService() -> OpenAICompatibleService? {
        guard let url = URL(string: openAIServerURL) else { return nil }
        let preset = LocalAIServerPreset.presets.first { $0.id == selectedPresetID }
        let name = preset?.name ?? "OpenAI Compatible"
        openAIServerName = name
        return OpenAICompatibleService(baseURL: url, model: selectedOpenAIModel, displayName: name, apiKey: openAIAPIKey)
    }
    
    /// Probes the user's configured server, noting when it wants a token.
    private func probeConfigured(_ service: OpenAICompatibleService) async -> Bool {
        switch await service.probe() {
        case .available: return true
        case .needsAuthentication:
            serverNeedingToken = openAIServerName
            return false
        case .unavailable: return false
        }
    }

    /// Set during detection when a server answered but refused us for lack of
    /// a valid API token, so the status can say so instead of "unavailable".
    @ObservationIgnored private var serverNeedingToken: String?

    /// Scans common local AI server ports to auto-detect running servers.
    private func autoDetectOpenAIServer() async -> (service: OpenAICompatibleService, name: String)? {
        // Only scan the most common, non-conflicting ports
        let scannablePresets = LocalAIServerPreset.presets.filter { $0.id != "custom" && $0.id != "localai" }
        
        for preset in scannablePresets {
            // The token only goes to the server the user configured it for,
            // never to whatever else happens to be listening on another port.
            let isConfiguredServer = URL(string: openAIServerURL).map { Self.sameServer(preset.defaultURL, $0) } ?? false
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
                serverNeedingToken = preset.name
            case .unavailable:
                break
            }
        }
        return nil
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
                // Poll every 3 seconds. `try?` would swallow the cancellation
                // error the sleep throws, letting one more check run after the
                // task was cancelled — which is exactly when something else has
                // just taken ownership of the connection.
                do {
                    try await Task.sleep(for: .seconds(3))
                } catch {
                    return
                }

                guard let self = self else { break }
                await self.performSilentCheck()
            }
        }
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
            await detectAndConnect()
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
            consecutiveHealthFailures = 0
            return
        }

        // Only give up on a connection after it fails twice in a row. One
        // missed probe is far more often a busy machine than a dead server,
        // and re-detecting costs the user their selected backend and model.
        consecutiveHealthFailures += 1
        guard consecutiveHealthFailures >= Self.healthFailuresBeforeRedetect else { return }
        consecutiveHealthFailures = 0
        await detectAndConnect()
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
            guard let url = URL(string: openAIServerURL) else { return false }
            return await OpenAICompatibleService(baseURL: url, model: selectedOpenAIModel, displayName: "probe")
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
        let installed = availableModels.map(\.name)
        if installed.isEmpty {
            statusMessage = "Ollama is running but has no models — pull one to start"
        } else if let replacement = Self.reconciledModel(selected: selectedOllamaModel, installed: installed),
                  replacement != selectedOllamaModel {
            selectedOllamaModel = replacement
            await ollamaService.setModel(replacement)
            statusMessage = "Connected to Ollama (\(replacement))"
        }
    }

    /// The model to use given what's installed: the selection if present
    /// (allowing the implicit `:latest` tag), else the first installed model.
    /// nil when nothing is installed.
    nonisolated static func reconciledModel(selected: String, installed: [String]) -> String? {
        guard !installed.isEmpty else { return nil }
        if installed.contains(selected) { return selected }
        if !selected.contains(":"), installed.contains("\(selected):latest") { return "\(selected):latest" }
        return installed.first
    }
    
    /// Fetches the model list from an OpenAI-compatible server.
    private func loadOpenAIModels(_ service: OpenAICompatibleService) async {
        do {
            availableOpenAIModels = try await service.listModels()
            // Auto-select when nothing has been chosen yet. "First listed" was
            // the rule, but LM Studio lists every downloaded model — on a real
            // setup the first was a 40M helper model, so answers came from the
            // loaded model while being labelled with the helper's name. Prefer
            // what the server says is loaded; skip embedding models otherwise.
            if selectedOpenAIModel == "default" {
                let ids = availableOpenAIModels.map(\.id)
                var choice = await service.preferredLoadedChatModel()
                if let picked = choice, !ids.contains(picked) { choice = nil }
                if choice == nil {
                    choice = ids.first { !$0.lowercased().contains("embed") } ?? ids.first
                }
                if let choice {
                    selectedOpenAIModel = choice
                    await service.setModel(choice)
                }
            }
        } catch {
            availableOpenAIModels = []
        }
    }
}
