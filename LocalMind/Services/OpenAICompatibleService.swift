//
//  OpenAICompatibleService.swift
//  LocalMind
//
//  Created by Radoslav Slavov on 23.06.26.
//

import Foundation

/// OpenAI-compatible REST API service — connects to any local server that
/// implements the OpenAI `/v1/chat/completions` API (LM Studio — including the
/// server LM Studio Bionic uses — llama.cpp, Jan, LocalAI, GPT4All, etc.).
actor OpenAICompatibleService: AIServiceProtocol {
    nonisolated let backendName: String
    nonisolated let backend: AIBackend = .openAICompatible

    private let baseURL: URL
    private var selectedModel: String
    /// Optional API token, sent as `Authorization: Bearer`. LM Studio 0.4+
    /// (the server LM Studio Bionic runs its local models on) can require one;
    /// servers that don't check it ignore the header.
    private let apiKey: String?

    /// What a probe of `/v1/models` found.
    enum ProbeResult: Sendable, Equatable {
        case available
        /// A server answered but refused us: it wants an API token, or the
        /// one we sent is wrong.
        case needsAuthentication
        case unavailable
    }

    /// Whether to ask for token counts on the final stream chunk
    /// (`stream_options.include_usage`). LM Studio only reports usage when
    /// asked; a server that rejects the field gets one retry without it, and
    /// is never asked again.
    private var requestsStreamUsage = true

    private func streamUsageEnabled() -> Bool { requestsStreamUsage }
    private func disableStreamUsage() { requestsStreamUsage = false }

    init(
        baseURL: URL = URL(string: "http://localhost:1234")!,
        model: String = "default",
        displayName: String = "LM Studio",
        apiKey: String? = nil
    ) {
        self.baseURL = baseURL
        self.selectedModel = model
        self.backendName = displayName
        let trimmed = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.apiKey = (trimmed?.isEmpty ?? true) ? nil : trimmed
    }

    /// A request to `path` on this server, carrying the API token if one is set.
    private nonisolated static func request(_ path: String, baseURL: URL, apiKey: String?) -> URLRequest {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        if let apiKey {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    func checkAvailability() async -> Bool {
        await probe() == .available
    }

    func probe() async -> ProbeResult {
        // A short, explicit timeout: this is a liveness probe against a local
        // server, and URLSession's 60-second default meant a hung (rather than
        // stopped) server held detection — and the "Checking…" status — for a
        // full minute. Busy-but-alive servers are covered by the manager's
        // two-strike rule and by pausing probes during generation.
        var request = Self.request("v1/models", baseURL: baseURL, apiKey: apiKey)
        request.timeoutInterval = 5
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            switch (response as? HTTPURLResponse)?.statusCode {
            case 200: return .available
            case 401, 403: return .needsAuthentication
            default: return .unavailable
            }
        } catch {
            return .unavailable
        }
    }

    func listModels() async throws -> [OpenAIModel] {
        let request = Self.request("v1/models", baseURL: baseURL, apiKey: apiKey)
        let (data, response) = try await URLSession.shared.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse,
              httpResponse.statusCode == 200
        else {
            if let status = (response as? HTTPURLResponse)?.statusCode, status == 401 || status == 403 {
                throw AIServiceError.serverError("\(backendName) needs an API token. Add it in Settings → OpenAI-Compatible Server.")
            }
            throw AIServiceError.serverError("Failed to fetch models from OpenAI-compatible server")
        }

        let modelsResponse = try JSONDecoder().decode(OpenAIModelsResponse.self, from: data)
        return modelsResponse.data
    }

    func setModel(_ model: String) {
        selectedModel = model
    }

    /// The chat model to default to, from LM Studio's native listing — the
    /// OpenAI-style `/v1/models` lists every *downloaded* model in no useful
    /// order, embedding and helper models included, with no load state. nil
    /// on servers that don't offer the native endpoint.
    func preferredLoadedChatModel() async -> String? {
        var request = URLRequest(url: baseURL.appendingPathComponent("api/v0/models"))
        request.timeoutInterval = 3
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let listing = try? JSONDecoder().decode(LMStudioModelsResponse.self, from: data) else { return nil }
        return Self.preferredChatModel(from: listing.data)
    }

    /// Loaded chat models first, tool-capable ones before those (the app's
    /// tools only work with them). Never an embedding model.
    nonisolated static func preferredChatModel(from models: [LMStudioModel]) -> String? {
        let chat = models.filter { $0.type == "llm" || $0.type == "vlm" }
        let loaded = chat.filter { $0.state == "loaded" }
        if let tools = loaded.first(where: { $0.capabilities?.contains("tool_use") == true }) { return tools.id }
        return loaded.first?.id
    }

    /// The human-readable part of an error response: OpenAI-style
    /// `{"error":{"message":…}}`, a plain `{"error":"…"}`, or the raw text.
    nonisolated static func errorMessage(fromBody body: String) -> String {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return String(trimmed.prefix(300))
        }
        if let error = json["error"] as? [String: Any], let message = error["message"] as? String {
            return message
        }
        if let message = json["error"] as? String { return message }
        if let message = json["message"] as? String { return message }
        return String(trimmed.prefix(300))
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
        let baseURL = self.baseURL
        let apiKey = self.apiKey
        let backendName = self.backendName

        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var request = Self.request("v1/chat/completions", baseURL: baseURL, apiKey: apiKey)
                    request.httpMethod = "POST"
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.timeoutInterval = 120

                    var apiMessages: [[String: Any]] = []

                    if let systemPrompt {
                        apiMessages.append(["role": "system", "content": systemPrompt])
                    }

                    for msg in messages {
                        var msgDict: [String: Any] = [
                            "role": msg.role.rawValue,
                            "content": msg.content,
                        ]
                        // Tool result turns correlate back to their call by id.
                        if msg.role == .tool, let callID = msg.toolCallID {
                            msgDict["tool_call_id"] = callID
                        }
                        // An assistant turn that requested tools carries them so
                        // the follow-up round has coherent context.
                        if let toolCalls = msg.toolCalls, !toolCalls.isEmpty {
                            msgDict["tool_calls"] = toolCalls.map { call in
                                [
                                    "id": call.id,
                                    "type": "function",
                                    "function": [
                                        "name": call.name,
                                        // OpenAI expects arguments as a JSON string.
                                        "arguments": call.arguments,
                                    ],
                                ] as [String: Any]
                            }
                        }
                        // If there's an image attached, encode as a multi-part content array
                        if let imgData = msg.imageData {
                            let base64 = imgData.base64EncodedString()
                            msgDict["content"] = [
                                ["type": "text", "text": msg.content],
                                [
                                    "type": "image_url",
                                    "image_url": ["url": "data:image/png;base64,\(base64)"],
                                ],
                            ] as [[String: Any]]
                        }
                        apiMessages.append(msgDict)
                    }

                    let actualModel: String
                    if let modelOverride {
                        actualModel = modelOverride
                    } else {
                        actualModel = await self.getModel()
                    }

                    var body: [String: Any] = [
                        "model": actualModel,
                        "messages": apiMessages,
                        "stream": true,
                    ]

                    // Add tools if provided
                    if let tools = tools, !tools.isEmpty {
                        let openAITools = tools.map { tool -> [String: Any] in
                            [
                                "type": "function",
                                "function": [
                                    "name": tool.name,
                                    "description": tool.description,
                                    "parameters": tool.inputSchema.jsonValue
                                ]
                            ]
                        }
                        body["tools"] = openAITools
                        body["tool_choice"] = "auto"
                    }

                    if let params = parameters {
                        body["temperature"] = params.temperature
                        if let topP = params.topP {
                            body["top_p"] = topP
                        }
                        if let maxTokens = params.maxTokens {
                            body["max_tokens"] = maxTokens
                        }
                    }

                    var askedForUsage = await self.streamUsageEnabled()
                    if askedForUsage {
                        body["stream_options"] = ["include_usage": true]
                    }
                    request.httpBody = try encodeChatRequestBody(body)

                    var (bytes, response) = try await URLSession.shared.bytes(for: request)
                    var status = (response as? HTTPURLResponse)?.statusCode ?? 0

                    // A strict server may reject the usage request outright.
                    // Retry once without it rather than failing the message.
                    if askedForUsage, status == 400 || status == 422 {
                        await self.disableStreamUsage()
                        askedForUsage = false
                        body.removeValue(forKey: "stream_options")
                        request.httpBody = try encodeChatRequestBody(body)
                        (bytes, response) = try await URLSession.shared.bytes(for: request)
                        status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    }

                    guard status == 200 else {
                        if status == 401 || status == 403 {
                            throw AIServiceError.serverError("\(backendName) needs an API token. Add it in Settings → OpenAI-Compatible Server.")
                        }
                        // Keep the server's own explanation — "context length
                        // exceeded", "model not loaded" — instead of a bare
                        // status the user can't act on.
                        var errorBody = ""
                        for try await line in bytes.lines {
                            errorBody += line
                            if errorBody.count > 600 { break }
                        }
                        let detail = Self.errorMessage(fromBody: errorBody)
                        if status == 404 {
                            throw AIServiceError.modelNotFound("Model '\(actualModel)' wasn't found on the server. \(detail)")
                        }
                        throw AIServiceError.serverError("Server returned HTTP \(status)\(detail.isEmpty ? "" : ": \(detail)")")
                    }

                    // OpenAI streams tool calls as deltas keyed by `index`: the
                    // first fragment carries id + name, later fragments append
                    // `arguments` a few characters at a time. Accumulate them
                    // and emit complete calls once, at the end — yielding each
                    // raw fragment (as the old code did) produced calls with
                    // empty names and truncated JSON.
                    var assembler = OpenAIToolCallAssembler()
                    var tagger = ReasoningTagger()

                    for try await line in bytes.lines {
                        if Task.isCancelled { break }

                        // SSE lines are prefixed with "data: "
                        guard line.hasPrefix("data: ") else { continue }

                        let payload = String(line.dropFirst(6))

                        // Stream termination signal
                        if payload == "[DONE]" {
                            break
                        }

                        guard let data = payload.data(using: .utf8),
                              let chunk = try? JSONDecoder().decode(OpenAIStreamChunk.self, from: data)
                        else {
                            continue
                        }

                        if let usage = chunk.usage?.asUsage {
                            continuation.yield(.usage(usage))
                        }

                        // Accumulate streamed tool-call fragments by index.
                        if let toolCalls = chunk.choices?.first?.delta.toolCalls {
                            assembler.ingest(toolCalls)
                        }

                        if let delta = chunk.choices?.first?.delta {
                            if let thought = delta.reasoningContent ?? delta.reasoning, !thought.isEmpty {
                                continuation.yield(.text(tagger.reasoning(thought)))
                            }
                            if let content = delta.content, !content.isEmpty {
                                continuation.yield(.text(tagger.content(content)))
                            }
                        }
                    }
                    if let close = tagger.finish() {
                        continuation.yield(.text(close))
                    }

                    // Flush the reassembled tool calls, in index order.
                    let completed = assembler.assembled()
                    if !completed.isEmpty {
                        continuation.yield(.toolCalls(completed))
                    }
                    continuation.yield(.done)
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

    nonisolated func generateOnce(prompt: String, systemPrompt: String?, modelOverride: String?, parameters: AIParameters?, tools: [AITool]?) async throws -> String {
        var result = ""
        let messages = [ChatMessage(role: .user, content: prompt)]
        for try await chunk in streamChat(messages: messages, systemPrompt: systemPrompt, modelOverride: modelOverride, parameters: parameters, tools: tools) {
            if case .text(let text) = chunk {
                result += text
            }
        }
        // One-shot callers (titles, emoji, summaries, routing) want the
        // answer only. A thinking model's reasoning came back too, and a
        // title taken from the first line of that read "<think>".
        return result.strippingThinkBlocks
    }
}

// MARK: - Streaming tool-call reassembly

/// Mutable accumulator for a tool call being streamed in `index`-keyed
/// fragments across many SSE chunks.
private struct PartialToolCall {
    var id: String?
    var name: String?
    var arguments: String = ""
}

/// Reassembles OpenAI streaming tool-call deltas into complete calls. The
/// server sends one fragment per SSE chunk keyed by `index`: the first carries
/// `id` + `name`, later ones append a few characters of `arguments`. Extracted
/// from the stream loop so the merge logic is unit-testable without a live
/// server. Fragments with no usable name are dropped.
struct OpenAIToolCallAssembler {
    private var byIndex: [Int: PartialToolCall] = [:]
    /// First-seen order of indices, so calls come out the way they arrived
    /// even if a server numbers them oddly.
    private var order: [Int] = []

    mutating func ingest(_ fragments: [OpenAIStreamChunk.OpenAIToolCall]) {
        for fragment in fragments {
            let index = fragment.index ?? 0
            if byIndex[index] == nil { order.append(index) }
            var partial = byIndex[index] ?? PartialToolCall()
            if let id = fragment.id { partial.id = id }
            if let name = fragment.function?.name { partial.name = name }
            if let args = fragment.function?.arguments { partial.arguments += args }
            byIndex[index] = partial
        }
    }

    func assembled() -> [AIToolCall] {
        order.compactMap { index -> AIToolCall? in
            guard let partial = byIndex[index], let name = partial.name, !name.isEmpty else { return nil }
            return AIToolCall(
                id: partial.id ?? UUID().uuidString,
                name: name,
                arguments: partial.arguments.isEmpty ? "{}" : partial.arguments
            )
        }
    }
}

// MARK: - Response Models

nonisolated struct OpenAIStreamChunk: Decodable, Sendable {
    let id: String?
    let object: String?
    /// Optional because a usage-only final chunk carries no choices (some
    /// servers omit the key entirely rather than sending an empty array) —
    /// and a decode failure there would throw the token counts away.
    let choices: [OpenAIStreamChoice]?
    /// Several OpenAI-compatible servers (llama.cpp, LM Studio) volunteer real
    /// token counts on the final chunk. We read it when present but never ask
    /// for it — requesting `stream_options` would risk upsetting the stricter
    /// servers in the preset list for a stat that's nice-to-have.
    let usage: OpenAIUsage?

    nonisolated struct OpenAIUsage: Decodable, Sendable {
        let promptTokens: Int?
        let completionTokens: Int?

        enum CodingKeys: String, CodingKey {
            case promptTokens = "prompt_tokens"
            case completionTokens = "completion_tokens"
        }

        var asUsage: AIUsage? {
            let value = AIUsage(promptTokens: promptTokens, completionTokens: completionTokens)
            return value.isEmpty ? nil : value
        }
    }

    nonisolated struct OpenAIStreamChoice: Decodable, Sendable {
        let index: Int?
        let delta: OpenAIStreamDelta
        let finishReason: String?

        enum CodingKeys: String, CodingKey {
            case index
            case delta
            case finishReason = "finish_reason"
        }
    }

    nonisolated struct OpenAIStreamDelta: Decodable, Sendable {
        let role: String?
        let content: String?
        let toolCalls: [OpenAIToolCall]?
        /// A thinking model's reasoning, streamed apart from the answer.
        /// `reasoning_content` is LM Studio / llama.cpp / vLLM; `reasoning`
        /// is the newer spelling some servers use.
        let reasoningContent: String?
        let reasoning: String?

        enum CodingKeys: String, CodingKey {
            case role, content, toolCalls = "tool_calls"
            case reasoningContent = "reasoning_content", reasoning
        }
    }

    nonisolated struct OpenAIToolCall: Decodable, Sendable {
        let index: Int?
        let id: String?
        let type: String?
        let function: OpenAIFunctionCall?
    }

    nonisolated struct OpenAIFunctionCall: Decodable, Sendable {
        let name: String?
        let arguments: String?
    }
}

nonisolated struct OpenAIModel: Identifiable, Decodable, Sendable {
    let id: String
    let object: String?
    let ownedBy: String?

    enum CodingKeys: String, CodingKey {
        case id
        case object
        case ownedBy = "owned_by"
    }
}

nonisolated struct OpenAIModelsResponse: Decodable, Sendable {
    let data: [OpenAIModel]
}

/// One entry of LM Studio's native `/api/v0/models` listing.
nonisolated struct LMStudioModel: Decodable, Sendable {
    let id: String
    let type: String?
    let state: String?
    let capabilities: [String]?
}

nonisolated struct LMStudioModelsResponse: Decodable, Sendable {
    let data: [LMStudioModel]
}

// MARK: - Local AI Server Presets

nonisolated struct LocalAIServerPreset: Identifiable, Sendable {
    let id: String
    let name: String
    let defaultPort: Int
    let defaultURL: URL
}

extension LocalAIServerPreset {
    static let presets: [LocalAIServerPreset] = [
        LocalAIServerPreset(
            id: "lmstudio",
            name: "LM Studio",
            defaultPort: 1234,
            defaultURL: URL(string: "http://localhost:1234")!
        ),
        LocalAIServerPreset(
            id: "llamacpp",
            name: "llama.cpp",
            defaultPort: 8080,
            defaultURL: URL(string: "http://localhost:8080")!
        ),
        LocalAIServerPreset(
            id: "jan",
            name: "Jan",
            defaultPort: 1337,
            defaultURL: URL(string: "http://localhost:1337")!
        ),
        LocalAIServerPreset(
            id: "localai",
            name: "LocalAI",
            defaultPort: 8080,
            defaultURL: URL(string: "http://localhost:8080")!
        ),
        LocalAIServerPreset(
            id: "gpt4all",
            name: "GPT4All",
            defaultPort: 4891,
            defaultURL: URL(string: "http://localhost:4891")!
        ),
        LocalAIServerPreset(
            id: "custom",
            name: "Custom",
            defaultPort: 1234,
            defaultURL: URL(string: "http://localhost:1234")!
        ),
    ]
}