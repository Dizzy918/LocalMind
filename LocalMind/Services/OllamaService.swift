//
//  OllamaService.swift
//  LocalMind
//
//  Created by Radoslav Slavov on 20.06.26.
//

import Foundation

/// Where Ollama is. On this Mac at its usual port unless Settings says
/// otherwise: people run it on a faster computer at home, or on another port,
/// and could only reach it there as an "OpenAI-compatible" server, without
/// its model manager, context window or keep-in-memory setting.
nonisolated enum OllamaAddress {
    static let storageKey = "ollamaAddress"
    static let standard = URL(string: "http://localhost:11434")!

    static var current: URL { url(from: UserDefaults.standard.string(forKey: storageKey) ?? "") ?? standard }

    /// The root URL from what was typed; nil for nothing, or no address.
    /// "192.168.1.20" is enough: without a port it's Ollama's own, unless
    /// it's https, where something else stands in front of it.
    static func url(from text: String) -> URL? {
        guard var parts = OpenAICompatibleService.baseURL(from: text).flatMap({ URLComponents(url: $0, resolvingAgainstBaseURL: false) }) else { return nil }
        if parts.port == nil, parts.scheme?.lowercased() == "http" { parts.port = 11434 }
        if parts.path.hasSuffix("/api") { parts.path.removeLast(4) }
        return parts.url
    }
}

/// Ollama REST API service: Ollama on this Mac, or where Settings says.
actor OllamaService: AIServiceProtocol {
    nonisolated let backendName = "Ollama"
    nonisolated let backend: AIBackend = .ollama

    private let fixedURL: URL?
    private nonisolated var baseURL: URL { fixedURL ?? OllamaAddress.current }
    private var selectedModel: String
    /// The models this app has asked for, which are the ones to free when
    /// memory runs out. Other apps' models are theirs to manage.
    private var modelsUsed: Set<String> = []

    /// Models Ollama said can't use tools, so they aren't offered them again.
    private var modelsWithoutTools: Set<String> = []

    private func canUseTools(_ model: String) -> Bool { !modelsWithoutTools.contains(Self.listedName(model)) }
    private func noteNoTools(_ model: String) { modelsWithoutTools.insert(Self.listedName(model)) }

    /// "glimmer" as Ollama lists it, "glimmer:latest". What's known of a
    /// model goes by that: asked for by the short name, one that thinks
    /// wasn't told not to, and thought a chat's name over for a minute.
    nonisolated static func listedName(_ model: String) -> String {
        model.isEmpty || model.contains(":") ? model : model + ":latest"
    }
    func offersTools(to model: String?) async -> Bool { canUseTools(model ?? selectedModel) }

    init(baseURL: URL? = nil, model: String = "qwen3.5:9b") {
        fixedURL = baseURL
        self.selectedModel = model
    }

    func checkAvailability() async -> Bool {
        // A probe that waits out the default 60s timeout stalls detection at
        // launch (and the health poll after it) behind one hung connection.
        var request = URLRequest(url: baseURL.appendingPathComponent("api/tags"))
        request.timeoutInterval = 10
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            return (response as? HTTPURLResponse)?.statusCode == 200
        } catch {
            return false
        }
    }

    func listModels() async throws -> [OllamaModel] {
        let url = baseURL.appendingPathComponent("api/tags")
        let (data, _) = try await URLSession.shared.data(from: url)
        let response = try JSONDecoder().decode(OllamaModelsResponse.self, from: data)
        return response.models
    }

    /// Capabilities already asked for, by digest: they don't change.
    private var knownCapabilities: [String: [String]] = [:]
    /// The most tokens a model was made to read at once, by name.
    private var longestContexts: [String: Int] = [:]
    /// The same, by digest, for those already asked.
    private var knownContexts: [String: Int] = [:]

    /// What Ollama gives `model` (or the selected one) when asked for
    /// `requested`: no more than the model was made for, which it cuts the
    /// request down to without a word. Counting on the rest, long chats had
    /// their beginning dropped, instructions and all.
    func contextLength(of model: String?, requested: Int) -> Int {
        min(requested, longestContexts[Self.listedName(model ?? selectedModel)] ?? requested)
    }

    /// The longest context of each model that says, by name; known once
    /// `capabilities(of:)` has asked.
    func contextLimits() -> [String: Int] { longestContexts }
    /// Models Ollama says think before answering.
    private var thinkingModels: Set<String> = []
    private func thinks(_ model: String) -> Bool { thinkingModels.contains(Self.listedName(model)) }

    /// Those that can be told to think less than they do by themselves.
    private var brieflyThinkingModels: Set<String> = []
    func modelsThinkingBriefly() -> Set<String> { brieflyThinkingModels }
    func thinksBriefly(_ model: String) -> Bool { brieflyThinkingModels.contains(Self.listedName(model)) }
    /// Those of them that can't be told not to think at all.
    private var alwaysThinkingModels: Set<String> = []
    private func alwaysThinks(_ model: String) -> Bool { alwaysThinkingModels.contains(Self.listedName(model)) }
    /// The same, by digest, for those already asked.
    private var knownToThinkBriefly: Set<String> = [], knownToAlwaysThink: Set<String> = []

    /// Models whose thinking has come in a field of its own. What they thought
    /// before calling a tool goes back to them the same way: it used to go
    /// back as "<think>" in the answer, which gpt-oss takes for words it said.
    private var sendingThoughts: Set<String> = []
    private func sendsThoughts(_ model: String) -> Bool { sendingThoughts.contains(model) }
    private func noteThoughts(from model: String) { sendingThoughts.insert(model) }

    /// Models already asked about, by digest, whatever they said.
    private var askedAbout: Set<String> = []

    /// What each of `models` can do, by name, from Ollama's list or, where
    /// that doesn't say, `/api/show`. Those it doesn't say it for are left
    /// out. A cloud model isn't asked about: Ollama may pass that on.
    func capabilities(of models: [OllamaModel]) async -> [String: [String]] {
        let url = baseURL.appendingPathComponent("api/show")
        let unknown = models.filter { !$0.runsInCloud && !askedAbout.contains($0.digest ?? $0.name) }
        let found = await withTaskGroup(of: (key: String, listed: [String], context: Int?, isBrief: Bool, isAlways: Bool)?.self) { group in
            for model in unknown {
                group.addTask {
                    var request = URLRequest(url: url)
                    request.httpMethod = "POST"
                    request.timeoutInterval = 5
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.httpBody = try? JSONEncoder().encode(["model": model.name])
                    guard let (data, response) = try? await URLSession.shared.data(for: request),
                          (response as? HTTPURLResponse)?.statusCode == 200,
                          let details = try? JSONDecoder().decode(OllamaCapabilities.self, from: data) else { return nil }
                    return (model.digest ?? model.name, details.capabilities ?? [], details.contextLength, details.canThinkBriefly, details.alwaysThinks)
                }
            }
            var results: [(key: String, listed: [String], context: Int?, isBrief: Bool, isAlways: Bool)] = []
            for await case let answer? in group { results.append(answer) }
            return results
        }
        for answer in found {
            askedAbout.insert(answer.key)
            if !answer.listed.isEmpty { knownCapabilities[answer.key] = answer.listed }
            if let context = answer.context { knownContexts[answer.key] = context }
            if answer.isBrief { knownToThinkBriefly.insert(answer.key) }
            if answer.isAlways { knownToAlwaysThink.insert(answer.key) }
        }

        var byName: [String: [String]] = [:]
        for model in models {
            longestContexts[model.name] = knownContexts[model.digest ?? model.name]
            if knownToThinkBriefly.contains(model.digest ?? model.name) { brieflyThinkingModels.insert(model.name) }
            if knownToAlwaysThink.contains(model.digest ?? model.name) { alwaysThinkingModels.insert(model.name) }
            // Newer versions say it in the list itself. It was only looked
            // for in the other answer, so a thinking model thought a chat's
            // name over, and tools went to models that refuse them.
            guard let listed = model.capabilities ?? knownCapabilities[model.digest ?? model.name] else { continue }
            byName[model.name] = listed
            if listed.contains("thinking") { thinkingModels.insert(model.name) }
            // Known up front, a model isn't sent tools only to refuse them.
            if listed.contains("tools") {
                modelsWithoutTools.remove(model.name)
            } else {
                modelsWithoutTools.insert(model.name)
            }
        }
        return byName
    }

    func setModel(_ model: String) {
        selectedModel = model
    }

    func getModel() -> String {
        selectedModel
    }

    nonisolated func streamChat(
        messages: [ChatMessage],
        systemPrompt: String?,
        modelOverride: String?,
        parameters: AIParameters?,
        tools: [AITool]?
    ) -> AsyncThrowingStream<AIStreamChunk, Error> {
        stream(messages: messages, systemPrompt: systemPrompt, modelOverride: modelOverride,
               parameters: parameters, tools: tools, skipsThinking: false)
    }

    /// `skipsThinking` asks a thinking model to answer straight away.
    private nonisolated func stream(
        messages: [ChatMessage],
        systemPrompt: String?,
        modelOverride: String?,
        parameters: AIParameters?,
        tools: [AITool]?,
        skipsThinking: Bool
    ) -> AsyncThrowingStream<AIStreamChunk, Error> {
        let baseURL = self.baseURL

        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let url = baseURL.appendingPathComponent("api/chat")
                    var request = URLRequest(url: url)
                    request.httpMethod = "POST"
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    // How long to wait between bytes, not for the whole answer.
                    // Nothing arrives while a large model loads from disk or
                    // reads a long prompt, which can take minutes on its own.
                    request.timeoutInterval = 300

                    let actualModel: String
                    if let modelOverride {
                        actualModel = modelOverride
                    } else {
                        actualModel = await self.getModel()
                    }
                    let sendsThoughts = await self.sendsThoughts(actualModel)

                    var ollamaMessages: [[String: Any]] = []

                    if let systemPrompt {
                        ollamaMessages.append(["role": "system", "content": systemPrompt])
                    }

                    var toolNames: [String: String] = [:]
                    for msg in messages {
                        var msgDict: [String: Any] = [
                            "role": msg.role.rawValue,
                            "content": msg.content,
                        ]
                        // Which tool a result is from: with several called at
                        // once the model had only their order to go by.
                        for call in msg.toolCalls ?? [] { toolNames[call.id] = call.name }
                        if msg.role == .tool, let name = msg.toolCallID.flatMap({ toolNames[$0] }) {
                            msgDict["tool_name"] = name
                        }
                        // An assistant turn that requested tools carries them back
                        // so the follow-up round has coherent context. Ollama
                        // takes arguments as a JSON object (not a string), so
                        // decode our stored string form back into one.
                        if let toolCalls = msg.toolCalls, !toolCalls.isEmpty {
                            let split = msg.content.separatingThinkBlocks
                            if sendsThoughts, let thought = split.reasoning {
                                msgDict["thinking"] = thought
                                msgDict["content"] = split.answer
                            }
                            msgDict["tool_calls"] = toolCalls.map { call -> [String: Any] in
                                let argsObject = call.arguments.data(using: .utf8)
                                    .flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? [:]
                                return [
                                    "function": [
                                        "name": call.name,
                                        "arguments": argsObject,
                                    ],
                                ]
                            }
                        }
                        // Ollama takes pictures as Base64.
                        if !msg.images.isEmpty {
                            msgDict["images"] = msg.images.map { $0.base64EncodedString() }
                        }
                        ollamaMessages.append(msgDict)
                    }

                    await self.noteUse(of: actualModel)

                    var body: [String: Any] = [
                        "model": actualModel,
                        "messages": ollamaMessages,
                        "stream": true,
                        // Keeps the model in memory so the next answer starts at
                        // once; how long is a setting (an hour unless changed).
                        "keep_alive": OllamaKeepAlive.value(
                            from: UserDefaults.standard.string(forKey: OllamaKeepAlive.storageKey)
                        )
                    ]

                    // Add tools if provided (Ollama supports tools via the "tools" parameter)
                    if let tools = tools, !tools.isEmpty, await self.canUseTools(actualModel) {
                        let ollamaTools = tools.map { tool -> [String: Any] in
                            [
                                "type": "function",
                                "function": [
                                    "name": tool.name,
                                    "description": tool.description,
                                    "parameters": tool.inputSchema.jsonValue
                                ]
                            ]
                        }
                        body["tools"] = ollamaTools
                    }

                    if let params = parameters {
                        var options: [String: Any] = [:]
                        options["temperature"] = params.temperature
                        if let topP = params.topP {
                            options["top_p"] = topP
                        }
                        if let maxTokens = params.maxTokens {
                            options["num_predict"] = maxTokens
                        }
                        if let contextLength = params.contextLength {
                            options["num_ctx"] = await self.contextLength(of: actualModel, requested: contextLength)
                        }
                        body["options"] = options
                    }

                    if skipsThinking || parameters?.thinksFirst == false, await self.thinks(actualModel) {
                        // gpt-oss and Glimmer can only be told to think less.
                        let isBriefAtLeast = await self.alwaysThinks(actualModel)
                        body["think"] = actualModel.contains("gpt-oss") || isBriefAtLeast ? "low" : false
                    } else if parameters?.thinksBriefly == true, await self.thinksBriefly(actualModel) {
                        body["think"] = "low"
                    }

                    request.httpBody = try encodeChatRequestBody(body)

                    var (bytes, response) = try await URLSession.shared.bytes(for: request)
                    var status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    var errorBody = status == 200 ? "" : try await Self.errorBody(of: bytes)

                    if status == 400, body["think"] != nil {
                        body.removeValue(forKey: "think")
                        request.httpBody = try encodeChatRequestBody(body)
                        (bytes, response) = try await URLSession.shared.bytes(for: request)
                        status = (response as? HTTPURLResponse)?.statusCode ?? 0
                        errorBody = status == 200 ? "" : try await Self.errorBody(of: bytes)
                    }

                    // Many models can't use tools, and Ollama refuses the
                    // whole message when it's offered them: with an MCP
                    // server on, every chat with such a model failed. It's
                    // asked again without.
                    if status == 400, body["tools"] != nil, ServerErrorText.refusesTools(errorBody) {
                        await self.noteNoTools(actualModel)
                        body.removeValue(forKey: "tools")
                        request.httpBody = try encodeChatRequestBody(body)
                        (bytes, response) = try await URLSession.shared.bytes(for: request)
                        status = (response as? HTTPURLResponse)?.statusCode ?? 0
                        errorBody = status == 200 ? "" : try await Self.errorBody(of: bytes)
                    }

                    guard status == 200 else {
                        let detail = ServerErrorText.message(in: errorBody)
                        if status == 404 {
                            throw AIServiceError.modelNotFound(detail ?? "Ollama doesn't have the model '\(actualModel)'.")
                        }
                        throw AIServiceError.serverError(detail ?? "Ollama returned HTTP \(status).")
                    }

                    var reasoning = ReasoningTagger()
                    var notedThoughts = sendsThoughts

                    for try await line in bytes.serverLines {
                        if Task.isCancelled { break }

                        guard let data = line.data(using: .utf8) else { continue }

                        // Failures after the response has started (a model
                        // that can't load, a runner that crashed) arrive as
                        // an {"error": "…"} line. It doesn't decode as a
                        // chunk, so it used to be skipped and the answer
                        // ended blank with no explanation.
                        if let failure = ServerErrorText.streamedError(in: line) {
                            throw AIServiceError.serverError(failure)
                        }

                        guard let chunk = try? JSONDecoder().decode(OllamaChatChunk.self, from: data) else {
                            continue
                        }

                        if let message = chunk.message {
                            // Thinking models on current Ollama send their
                            // reasoning in its own field.
                            let thought = reasoning.reasoning(message.thinking ?? "")
                            if !thought.isEmpty {
                                if !notedThoughts {
                                    notedThoughts = true
                                    await self.noteThoughts(from: actualModel)
                                }
                                continuation.yield(.text(thought))
                            }

                            // Handle tool calls in the message
                            if let toolCalls = message.toolCalls {
                                for toolCall in toolCalls {
                                    continuation.yield(.toolCall(AIToolCall(
                                        id: toolCall.id ?? UUID().uuidString,
                                        name: toolCall.function?.name ?? "",
                                        arguments: toolCall.function?.arguments ?? "{}"
                                    )))
                                }
                            }

                            let answer = reasoning.answer(message.content ?? "")
                            if !answer.isEmpty {
                                continuation.yield(.text(answer))
                            }
                        }

                        if chunk.done {
                            let closing = reasoning.close()
                            if !closing.isEmpty {
                                continuation.yield(.text(closing))
                            }
                            if let usage = chunk.usage {
                                continuation.yield(.usage(usage))
                            }
                            continuation.yield(.done)
                            break
                        }
                    }

                    // A stream cut off mid-thought still needs its block closed.
                    let unclosed = reasoning.close()
                    if !unclosed.isEmpty {
                        continuation.yield(.text(unclosed))
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    /// The start of what a refusal says.
    private nonisolated static func errorBody(of bytes: URLSession.AsyncBytes) async throws -> String {
        var body = ""
        for try await line in bytes.serverLines {
            body += line + "\n"
            if body.utf8.count > 4096 { break }
        }
        return body
    }

    // MARK: - Model Management

    /// Downloads a model from the Ollama registry, yielding progress as it
    /// streams. Drives the in-app model manager so nobody needs a terminal.
    nonisolated func pullModel(_ name: String) -> AsyncThrowingStream<OllamaPullProgress, Error> {
        let baseURL = self.baseURL
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var request = URLRequest(url: baseURL.appendingPathComponent("api/pull"))
                    request.httpMethod = "POST"
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.timeoutInterval = 3600 // large models take a while
                    request.httpBody = try JSONSerialization.data(withJSONObject: [
                        "model": name,
                        "stream": true
                    ])

                    let (bytes, response) = try await URLSession.shared.bytes(for: request)
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    guard status == 200 else {
                        var body = ""
                        for try await line in bytes.serverLines {
                            body += line
                            if body.count > 4096 { break }
                        }
                        throw AIServiceError.serverError(
                            ServerErrorText.message(in: body) ?? "Ollama couldn't download '\(name)' (HTTP \(status))."
                        )
                    }

                    var finished = false
                    for try await line in bytes.serverLines {
                        if Task.isCancelled { break }
                        guard let data = line.data(using: .utf8),
                              let chunk = try? JSONDecoder().decode(OllamaPullChunk.self, from: data) else { continue }
                        if let error = chunk.error {
                            throw AIServiceError.serverError(error)
                        }
                        continuation.yield(OllamaPullProgress(
                            status: chunk.status ?? "",
                            completed: chunk.completed,
                            total: chunk.total
                        ))
                        if chunk.status == "success" {
                            finished = true
                            break
                        }
                    }
                    // A stream that ends without "success" is a download
                    // that broke off (Ollama quit, the network dropped). It
                    // used to be reported as finished.
                    if !finished && !Task.isCancelled {
                        throw AIServiceError.serverError(
                            "The download of '\(name)' stopped before it finished. Pull it again to resume."
                        )
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func noteUse(of model: String) {
        modelsUsed.insert(model)
    }

    /// Asked for no words, Ollama only loads the model. With the window the
    /// question will ask for: another size would load it twice.
    func canReadAhead(model: String?) async -> Bool {
        !OllamaModel.isCloudName(model ?? selectedModel) && baseURL.host.map(WebPageImporter.isOnLocalNetwork) == true
    }

    func warmUp(model: String?, contextLength: Int?) async {
        _ = await waitUntilLoaded(model: model, contextLength: contextLength)
    }

    /// Ollama answers that once the model is loaded, at once if it is. Its
    /// list of running models has one still loading in it too.
    func waitUntilLoaded(model: String?, contextLength: Int?) async -> Bool {
        let model = model ?? selectedModel
        guard !model.isEmpty, !OllamaModel.isCloudName(model) else { return false }
        noteUse(of: model)
        var body: [String: Any] = [
            "model": model,
            "keep_alive": OllamaKeepAlive.value(from: UserDefaults.standard.string(forKey: OllamaKeepAlive.storageKey))
        ]
        if let contextLength {
            body["options"] = ["num_ctx": self.contextLength(of: model, requested: contextLength)]
        }
        var request = URLRequest(url: baseURL.appendingPathComponent("api/generate"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 300
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        let response = try? await URLSession.shared.data(for: request).1
        return (response as? HTTPURLResponse)?.statusCode == 200
    }

    /// Asks Ollama to let go of the models this app loaded now, rather than
    /// when their keep-alive runs out. A model still answering is freed once
    /// it's done; the next message loads it again.
    func unloadModelsInUse() async {
        for model in modelsUsed { await unload(model) }
    }

    /// Lets go of one model.
    func unload(_ model: String) async {
        modelsUsed.remove(model)
        var request = URLRequest(url: baseURL.appendingPathComponent("api/generate"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 10
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["model": model, "keep_alive": 0])
        _ = try? await URLSession.shared.data(for: request)
    }

    /// The models in memory now, whoever loaded them.
    func modelsInMemory() async -> [OllamaLoadedModel] {
        var request = URLRequest(url: baseURL.appendingPathComponent("api/ps"))
        request.timeoutInterval = 5
        guard let data = try? await URLSession.shared.data(for: request).0 else { return [] }
        return OllamaLoadedModel.list(from: data)
    }

    /// Removes a model from the local Ollama store.
    func deleteModel(_ name: String) async throws {
        var request = URLRequest(url: baseURL.appendingPathComponent("api/delete"))
        request.httpMethod = "DELETE"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Newer Ollama expects "model", older releases used "name" — send both.
        request.httpBody = try JSONSerialization.data(withJSONObject: ["model": name, "name": name])
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let detail = ServerErrorText.message(in: String(decoding: data, as: UTF8.self))
            throw AIServiceError.serverError(detail ?? "Ollama couldn't delete '\(name)' (HTTP \(status)).")
        }
    }

    nonisolated func generateOnce(prompt: String, systemPrompt: String?, modelOverride: String?, parameters: AIParameters?, tools: [AITool]?) async throws -> String {
        var result = ""
        let messages = [ChatMessage(role: .user, content: prompt)]
        // Nor is the thinking worth waiting for: a name for a chat took a
        // thinking model as long as an answer.
        for try await chunk in stream(
            messages: messages, systemPrompt: systemPrompt, modelOverride: modelOverride,
            parameters: parameters, tools: tools, skipsThinking: true
        ) {
            if case .text(let text) = chunk {
                result += text
            }
        }
        // One-shot callers (titles, emoji, routing, summaries) want the
        // answer alone. With a thinking model such as the default qwen3, a
        // title used to come back as "<think>".
        return result.strippingThinkBlocks
    }
}

// MARK: - Keep Alive

/// How long Ollama keeps a model in memory after a request, so the next one
/// starts without loading it again: Settings → Providers → Ollama. Each
/// request sets it afresh, so it counts from the last answer. A big model
/// held for an hour is memory other apps can't have; a short time frees it.
nonisolated enum OllamaKeepAlive {
    static let storageKey = "ollamaKeepAlive"
    static let standard = "1h"

    nonisolated struct Option: Hashable, Sendable {
        let value: String
        let label: String
    }

    /// Ollama's own durations. A negative one keeps the model loaded until
    /// Ollama quits.
    static let options: [Option] = [
        Option(value: "5m", label: "5 minutes"),
        Option(value: "30m", label: "30 minutes"),
        Option(value: "1h", label: "1 hour"),
        Option(value: "4h", label: "4 hours"),
        Option(value: "-1m", label: "Until Ollama quits")
    ]

    /// The stored choice, or an hour when there's none or it isn't one of
    /// the options.
    static func value(from stored: String?) -> String {
        guard let stored, options.contains(where: { $0.value == stored }) else { return standard }
        return stored
    }
}

// MARK: - Ollama Response Models

nonisolated struct OllamaChatChunk: Decodable, Sendable {
    let message: OllamaChatMessage?
    let done: Bool
    /// Ollama reports real token counts (and nanosecond timings) on the final
    /// chunk. These beat TokenEstimator's heuristic, so the stats use them.
    let promptEvalCount: Int?
    let evalCount: Int?
    let evalDuration: Int64?
    /// Why generation ended: "stop", or "length" when num_predict ran out.
    let doneReason: String?

    enum CodingKeys: String, CodingKey {
        case message, done
        case promptEvalCount = "prompt_eval_count"
        case evalCount = "eval_count"
        case evalDuration = "eval_duration"
        case doneReason = "done_reason"
    }

    /// Usage from the final chunk, or nil when this chunk carried none.
    var usage: AIUsage? {
        let value = AIUsage(
            promptTokens: promptEvalCount,
            completionTokens: evalCount,
            // eval_duration is in nanoseconds.
            generationSeconds: evalDuration.map { Double($0) / 1_000_000_000 },
            reachedLengthLimit: doneReason == "length"
        )
        return value.isEmpty ? nil : value
    }

    nonisolated struct OllamaChatMessage: Decodable, Sendable {
        let role: String?
        let content: String?
        let toolCalls: [OllamaToolCall]?
        /// Reasoning, when Ollama separates it from the answer.
        let thinking: String?

        enum CodingKeys: String, CodingKey {
            case role, content, thinking, toolCalls = "tool_calls"
        }
    }

    nonisolated struct OllamaToolCall: Decodable, Sendable {
        let id: String?
        let type: String?
        let function: OllamaFunctionCall?
    }

    nonisolated struct OllamaFunctionCall: Decodable, Sendable {
        let name: String?
        let arguments: String?

        enum CodingKeys: String, CodingKey {
            case name, arguments
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = try c.decodeIfPresent(String.self, forKey: .name)
            // Ollama sends arguments as a JSON object (unlike OpenAI's
            // stringified JSON); accept both and normalise to a string.
            if let str = try? c.decodeIfPresent(String.self, forKey: .arguments) {
                arguments = str
            } else if let obj = try? c.decodeIfPresent(AnyCodable.self, forKey: .arguments),
                      let data = try? JSONEncoder().encode(obj) {
                arguments = String(data: data, encoding: .utf8)
            } else {
                arguments = nil
            }
        }
    }
}

/// One progress tick of a model download.
nonisolated struct OllamaPullProgress: Sendable {
    let status: String
    let completed: Int64?
    let total: Int64?

    /// 0…1 when the current layer reports sizes, else nil (status-only tick).
    var fraction: Double? {
        guard let completed, let total, total > 0 else { return nil }
        return Double(completed) / Double(total)
    }
}

private nonisolated struct OllamaPullChunk: Decodable, Sendable {
    let status: String?
    let completed: Int64?
    let total: Int64?
    let error: String?
}

private nonisolated struct OllamaCapabilities: Decodable {
    let capabilities: [String]?
    /// From `model_info`, under its architecture's name:
    /// "gemma2.context_length".
    let contextLength: Int?
    /// From `thinking`: {"values": ["low", "high"], "default": "high"}.
    let canThinkBriefly: Bool
    /// No "none" or "off" among them, or false.
    let alwaysThinks: Bool

    private struct Thinking: Decodable {
        let values: [AnyCodable]?
        var names: [String] { (values ?? []).map { $0.value as? String ?? ($0.value as? Bool == false ? "off" : "") } }
        let standard: String?
        enum CodingKeys: String, CodingKey { case values, standard = "default" }
    }

    private enum CodingKeys: String, CodingKey {
        case capabilities, thinking
        case modelInfo = "model_info"
    }

    /// A value of any type, kept when it's a whole number.
    private struct Number: Decodable {
        let value: Int?
        init(from decoder: Decoder) throws { value = try? decoder.singleValueContainer().decode(Int.self) }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        capabilities = try container.decodeIfPresent([String].self, forKey: .capabilities)
        let thinking = (try? container.decodeIfPresent(Thinking.self, forKey: .thinking)) ?? nil
        let names = thinking?.names ?? []
        canThinkBriefly = names.contains("low") && thinking?.standard != "low"
        alwaysThinks = names.contains("low") && !names.contains("off") && !names.contains("none")
        let info = (try? container.decodeIfPresent([String: Number].self, forKey: .modelInfo)) ?? [:]
        contextLength = info.first { $0.key.hasSuffix(".context_length") && $0.key.split(separator: ".").count == 2 }?
            .value.value.flatMap { $0 > 0 ? $0 : nil }
    }
}

nonisolated struct OllamaModel: Identifiable, Decodable, Sendable {
    let name: String
    let size: Int64?
    let digest: String?
    /// Architecture info from `/api/tags`. Optional: older servers and
    /// OpenAI-style proxies omit it.
    var details: Details? = nil
    /// What Ollama says the model can do: "completion", "vision", "tools",
    /// "embedding", "thinking". nil on servers too old to say.
    var capabilities: [String]? = nil
    /// Where a cloud model runs, "https://ollama.com:443"; nil for one on
    /// this Mac.
    var remoteHost: String? = nil

    private enum CodingKeys: String, CodingKey {
        case name, size, digest, details, capabilities
        case remoteHost = "remote_host"
    }

    /// Whether answers come from Ollama's servers instead of this Mac.
    /// Ollama lists these with the rest once someone has used one.
    var runsInCloud: Bool { remoteHost?.isEmpty == false || Self.isCloudName(name) }

    /// Whether a name is that of a cloud model: "gpt-oss:120b-cloud",
    /// "kimi-k2:cloud".
    static func isCloudName(_ name: String) -> Bool {
        guard let tag = name.split(separator: "/").last?.split(separator: ":").dropFirst().last?.lowercased() else { return false }
        return tag == "cloud" || tag.hasSuffix("-cloud")
    }

    struct Details: Decodable, Sendable {
        let family: String?
        let families: [String]?
    }

    var id: String { name }

    /// Whether this model accepts images. Ollama lists a vision encoder as an
    /// extra architecture family (`clip` for LLaVA-style models, `mllama` for
    /// Llama 3.2 Vision); names cover servers that don't report families.
    var supportsVision: Bool {
        if let capabilities { return capabilities.contains("vision") }
        if !families.isDisjoint(with: Self.visionFamilies) { return true }
        return AIServiceManager.modelLikelySupportsImages(name)
    }

    private var families: Set<String> {
        var names = details?.families ?? []
        if let family = details?.family { names.append(family) }
        return Set(names.map { $0.lowercased() })
    }

    /// What sets the model apart, as Ollama says it, for the models list.
    var abilities: [(icon: String, label: String)] {
        let listed = capabilities ?? []
        var found: [(icon: String, label: String)] = []
        if listed.contains("vision") { found.append((icon: "eye", label: "Reads pictures")) }
        if listed.contains("tools") { found.append((icon: "wrench.and.screwdriver", label: "Uses tools")) }
        if listed.contains("thinking") { found.append((icon: "brain", label: "Thinks before answering")) }
        return found
    }

    /// Whether this model only makes embeddings and can't answer.
    var isForEmbeddings: Bool {
        if let capabilities { return capabilities.contains("embedding") && !capabilities.contains("completion") }
        return families.contains { $0.contains("bert") } || AIServiceManager.modelLikelyEmbeds(name)
    }

    private static let visionFamilies: Set<String> = ["clip", "mllama", "qwen25vl", "qwen2vl", "gemma3", "llama4", "mistral3"]

    var formattedSize: String {
        if runsInCloud { return "in the cloud" }
        guard let size else { return "Unknown" }
        return Self.sizeText(size)
    }

    /// A size as Ollama and Finder give it, in thousands: "5.2 GB",
    /// "274 MB". Counting in 1024s, the model recommended as a 5.2 GB
    /// download was then fetched as 4.9 GB, and a small one as 0.0 GB.
    static func sizeText(_ bytes: Int64) -> String {
        let megabytes = Double(bytes) / 1_000_000
        if megabytes >= 999.5 { return String(format: "%.1f GB", megabytes / 1_000) }
        if megabytes >= 1 { return String(format: "%.0f MB", megabytes) }
        return String(format: "%.0f KB", max(Double(bytes) / 1_000, 0))
    }
}

/// One of the models Ollama holds in memory, from `/api/ps`.
nonisolated struct OllamaLoadedModel: Decodable, Equatable, Sendable {
    let name: String
    /// All the memory it takes, and how much of it the graphics cores use.
    let size: Int64?
    let sizeOnGPU: Int64?

    private enum CodingKeys: String, CodingKey {
        case name, size
        case sizeOnGPU = "size_vram"
    }

    static func list(from data: Data) -> [OllamaLoadedModel] {
        struct Response: Decodable { let models: [OllamaLoadedModel]? }
        return (try? JSONDecoder().decode(Response.self, from: data))?.models ?? []
    }

    /// "5.6 GB in memory"
    var label: String {
        guard let size, size > 0 else { return "in memory" }
        return ByteCountFormatter.string(fromByteCount: size, countStyle: .memory) + " in memory"
    }

    /// The part of it that runs on the processor, in percent. Any at all
    /// makes answers several times slower, and nothing in the app said so.
    var percentOnProcessor: Int {
        guard let size, size > 0, let sizeOnGPU, sizeOnGPU < size else { return 0 }
        return max(1, Int((Double(size - max(sizeOnGPU, 0)) / Double(size) * 100).rounded()))
    }
}

nonisolated struct OllamaModelsResponse: Decodable, Sendable {
    let models: [OllamaModel]
}