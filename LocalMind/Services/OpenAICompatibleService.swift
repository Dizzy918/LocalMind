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

    nonisolated let baseURL: URL
    private var selectedModel: String
    /// Optional API token, sent as `Authorization: Bearer`. LM Studio 0.4+
    /// (the server LM Studio Bionic runs its local models on) can require one;
    /// servers that don't check it ignore the header.
    private let apiKey: String?

    /// Whether requests carry an API token (a blank one counts as none).
    nonisolated var sendsToken: Bool { apiKey != nil }

    /// What a probe of `/v1/models` found.
    enum ProbeResult: Sendable, Equatable {
        case available
        /// A server answered but refused us: it wants an API token, or the
        /// one we sent is wrong.
        case needsAuthentication
        /// macOS wouldn't let the request out: plain http, to an address
        /// outside the local network.
        case needsHTTPS
        /// It's up, but still loading its model: llama.cpp answers nothing
        /// until that's done, which takes a big model a minute or more.
        case loading
        case unavailable
    }

    /// Whether to ask for token counts on the final stream chunk
    /// (`stream_options.include_usage`). LM Studio only reports usage when
    /// asked; a server that rejects the field gets one retry without it, and
    /// is never asked again.
    private var requestsStreamUsage = true

    /// Set once the server has answered that it has no native listing: it's
    /// looked at before every answer, and only LM Studio has one.
    private var lacksNativeListing = false

    /// Models refused with tools, which aren't offered them again.
    private var modelsWithoutTools: Set<String> = []

    private func canUseTools(_ model: String) -> Bool { !modelsWithoutTools.contains(model) }
    private func noteNoTools(_ model: String) { modelsWithoutTools.insert(model) }

    /// Whether the server can be told not to let a model think first.
    private(set) var canSkipThinking = false
    /// Models LM Studio says think, and can be told not to.
    private var modelsWithThinkingSwitch: Set<String> = []
    private var brieflyThinkingModels: Set<String> = []

    /// llama.cpp and vLLM hand `chat_template_kwargs` to the model's prompt
    /// template, where the thinking switch is, and templates without one
    /// ignore it. Other servers may refuse a field they don't know.
    nonisolated static func canSkipThinking(_ listed: [OpenAIModel]) -> Bool {
        listed.contains { ["llamacpp", "vllm"].contains($0.ownedBy) }
    }

    /// The field the server sends a model's reasoning in, once it has: what
    /// was thought before calling a tool goes back in the same one. It went
    /// back as "<think>" in the answer, and DeepSeek's service turns away a
    /// tool's result that comes without the reasoning that led to it.
    private var reasoningField: String?
    private func noteReasoningField(_ name: String) { reasoningField = name }

    /// Whether the server marks the end of an answer, once one has. A server
    /// that quits part way can just hang up, and the half an answer it had
    /// sent passed for a whole one. Ones that never mark the end are let be.
    private var marksTheEnd = false
    private func noteMarkedEnd() { marksTheEnd = true }

    private func streamUsageEnabled() -> Bool { requestsStreamUsage }
    private func disableStreamUsage() { requestsStreamUsage = false }

    init(
        baseURL: URL = URL(string: "http://localhost:1234")!,
        model: String = "default",
        displayName: String = "LM Studio",
        apiKey: String? = nil
    ) {
        self.baseURL = Self.baseURL(from: baseURL.absoluteString) ?? baseURL
        self.selectedModel = model
        self.backendName = displayName
        let trimmed = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.apiKey = (trimmed?.isEmpty ?? true) ? nil : trimmed
    }

    /// The server's root URL from what the user typed.
    ///
    /// People paste the address LM Studio displays ("http://localhost:1234/v1"),
    /// or leave off the scheme ("localhost:1234"). Requests append "v1/…" to
    /// the root, so the first became /v1/v1/models and the second wasn't an
    /// HTTP URL at all — either way the server looked offline.
    nonisolated static func baseURL(from text: String) -> URL? {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // http only where macOS allows it: "api.example.com" got http, was
        // refused, and looked offline.
        if !trimmed.contains("://") {
            trimmed = (WebPageImporter.isOnLocalNetwork(trimmed) ? "http://" : "https://") + trimmed
        }
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        if trimmed.lowercased().hasSuffix("/v1") { trimmed.removeLast(3) }
        guard let url = URL(string: trimmed), url.host != nil else { return nil }
        return url
    }

    /// What to tell the user when the server refuses us (HTTP 401/403):
    /// a missing token and a wrong one need different fixes.
    nonisolated static func authFailureMessage(backendName: String, sentToken: Bool) -> String {
        let place = "Settings → Providers → OpenAI-Compatible Server"
        return sentToken
            ? "\(backendName) rejected the API token. Check it in \(place)."
            : "\(backendName) needs an API token. Add it in \(place)."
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
        var request = Self.request("v1/models", baseURL: baseURL, apiKey: apiKey)
        // Fail fast: detection probes several ports in a row.
        request.timeoutInterval = 10
        do {
            let (bytes, response) = try await URLSession.shared.bytes(for: request)
            // The start is enough. A hosted service lists hundreds of models,
            // and the whole list was downloaded again for every check.
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
                if data.count == Self.probedBytes { break }
            }
            bytes.task.cancel()
            switch (response as? HTTPURLResponse)?.statusCode {
            // Web servers in development answer any address with their page,
            // and share port 8080 with llama.cpp: LocalMind connected to
            // them, with no models to choose from.
            case 200: return Self.looksLikeAListing(data) ? .available : .unavailable
            case 503 where Self.isLoading(String(decoding: data.prefix(4096), as: UTF8.self)): return .loading
            case 401, 403: return .needsAuthentication
            default: return .unavailable
            }
        } catch let error as URLError where error.code == .appTransportSecurityRequiresSecureConnection {
            return .needsHTTPS
        } catch {
            return .unavailable
        }
    }

    private nonisolated static let probedBytes = 16_384

    /// Whether what a probe read is JSON, or the start of it.
    nonisolated static func looksLikeAListing(_ data: Data) -> Bool {
        if data.count < probedBytes { return (try? JSONSerialization.jsonObject(with: data)) != nil }
        return data.first { !" \t\r\n".utf8.contains($0) } == UInt8(ascii: "{")
    }

    /// Whether a refusal says the model isn't in memory yet.
    nonisolated static func isLoading(_ body: String) -> Bool {
        ServerErrorText.message(in: body)?.lowercased().contains("loading") == true
    }

    /// What to tell the user about the server they entered, or nil when it
    /// works.
    nonisolated static func problem(_ result: ProbeResult, backendName: String, baseURL: URL, sentToken: Bool) -> String? {
        switch result {
        case .available: return nil
        case .needsAuthentication: return authFailureMessage(backendName: backendName, sentToken: sentToken)
        case .needsHTTPS: return "macOS only connects to servers outside your network over https. Use an address that starts with https://."
        case .loading: return "\(backendName) is still loading its model. LocalMind connects when it's ready."
        case .unavailable: return "No answer from \(baseURL.absoluteString). Check that the server is running and the address is right."
        }
    }

    func listModels() async throws -> [OpenAIModel] {
        let request = Self.request("v1/models", baseURL: baseURL, apiKey: apiKey)
        let (data, response) = try await URLSession.shared.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse,
              httpResponse.statusCode == 200
        else {
            if let status = (response as? HTTPURLResponse)?.statusCode, status == 401 || status == 403 {
                throw AIServiceError.serverError(Self.authFailureMessage(backendName: backendName, sentToken: apiKey != nil))
            }
            let detail = ServerErrorText.message(in: String(decoding: data.prefix(4096), as: UTF8.self))
            throw AIServiceError.serverError(detail ?? "Failed to fetch models from \(backendName)")
        }

        let modelsResponse = try JSONDecoder().decode(OpenAIModelsResponse.self, from: data)
        listedDetails = ServerListedModel.listing(from: data)
        canSkipThinking = Self.canSkipThinking(modelsResponse.data)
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
        guard let listing = await nativeModelListing() else { return nil }
        return Self.preferredChatModel(from: listing)
    }

    /// LM Studio's native listing: each downloaded model with its type (llm,
    /// vlm, embeddings) and load state. nil on servers that don't offer it.
    ///
    /// Asked for at the address LM Studio has it since 0.4, `/api/v1/models`,
    /// and otherwise at the beta one from before, `/api/v0/models`, which its
    /// documentation no longer mentions.
    ///
    /// Other servers say some of the same in the standard listing: llama.cpp
    /// and vLLM how much a model reads at once, llama.cpp also whether it
    /// takes pictures. That went unread, so a long chat was sent to them
    /// whole and refused.
    func nativeModelListing() async -> [LMStudioModel]? {
        if let listing = await lmStudioListing() { return listing }
        // LM Studio itself, just not answering now.
        guard nativeListingPath == nil else { return nil }
        return await detailsFromStandardListing()
    }

    /// What the standard listing says beyond names; nil if nothing. Asked
    /// for anew on the local network, where a model can be loaded again with
    /// another size. Hosted services list hundreds of models that don't
    /// change from one message to the next.
    private func detailsFromStandardListing() async -> [LMStudioModel]? {
        if let host = baseURL.host, !WebPageImporter.isOnLocalNetwork(host), let listedDetails {
            return listedDetails.isEmpty ? nil : listedDetails
        }
        // A server that said nothing more the first time never will.
        if let listedDetails, listedDetails.isEmpty { return nil }
        var request = Self.request("v1/models", baseURL: baseURL, apiKey: apiKey)
        request.timeoutInterval = 3
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        let details = ServerListedModel.listing(from: data)
        listedDetails = details
        return details.isEmpty ? nil : details
    }

    /// The last standard listing's details; empty when it had none.
    private var listedDetails: [LMStudioModel]?

    private func lmStudioListing() async -> [LMStudioModel]? {
        guard !lacksNativeListing else { return nil }
        var missing = 0
        for path in nativeListingPath.map({ [$0] }) ?? Self.nativeListingPaths {
            var request = Self.request(path, baseURL: baseURL, apiKey: apiKey)
            request.timeoutInterval = 3
            guard let (data, response) = try? await URLSession.shared.data(for: request) else { return nil }
            let status = (response as? HTTPURLResponse)?.statusCode
            if status == 200, let models = LMStudioModel.listing(from: data) {
                nativeListingPath = path
                modelsWithThinkingSwitch = Set(models.filter(\.hasThinkingSwitch).map(\.id))
                brieflyThinkingModels = Set(models.filter(\.canThinkBriefly).map(\.id))
                return models
            }
            if status == 404 { missing += 1 }
        }
        if missing == Self.nativeListingPaths.count { lacksNativeListing = true }
        return nil
    }

    private nonisolated static let nativeListingPaths = ["api/v1/models", "api/v0/models"]
    /// The one of those that answered.
    private var nativeListingPath: String?

    /// Not a hosted service, which charges for each word.
    func canReadAhead(model: String?) async -> Bool {
        baseURL.host.map(WebPageImporter.isOnLocalNetwork) == true
    }

    /// LM Studio loads a model when it's first asked something, so it's asked
    /// for a single word. Only when LM Studio says the model is there and not
    /// loaded: other servers have theirs ready, or charge for each word.
    func warmUp(model: String?, contextLength: Int?) async {
        let model = model ?? selectedModel
        guard let listing = await lmStudioListing(),
              listing.contains(where: { $0.id == model && $0.state == "not-loaded" }) else { return }
        var request = Self.request("v1/chat/completions", baseURL: baseURL, apiKey: apiKey)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 300
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "model": model, "messages": [["role": "user", "content": "Hi"]], "max_tokens": 1, "stream": false
        ] as [String: Any])
        _ = try? await URLSession.shared.data(for: request)
    }

    /// LM Studio's own listing says when it's done loading.
    func waitUntilLoaded(model: String?, contextLength: Int?) async -> Bool {
        let model = model ?? selectedModel
        while !Task.isCancelled {
            guard let entry = await lmStudioListing()?.first(where: { $0.id == model }), let state = entry.state else { return false }
            if state == "loaded" { return true }
            try? await Task.sleep(for: .seconds(1))
        }
        return false
    }

    /// Loaded chat models first, tool-capable ones before those (the app's
    /// tools only work with them). Never an embedding model.
    nonisolated static func preferredChatModel(from models: [LMStudioModel]) -> String? {
        let chat = models.filter { $0.type == "llm" || $0.type == "vlm" }
        let loaded = chat.filter { $0.state == "loaded" }
        if let tools = loaded.first(where: { $0.capabilities?.contains("tool_use") == true }) { return tools.id }
        return loaded.first?.id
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
        stream(
            messages: messages, systemPrompt: systemPrompt, modelOverride: modelOverride,
            parameters: parameters, tools: tools, skipsThinking: false
        )
    }

    /// `skipsThinking` asks a thinking model to answer straight away, on
    /// servers known to take that.
    private nonisolated func stream(
        messages: [ChatMessage],
        systemPrompt: String?,
        modelOverride: String?,
        parameters: AIParameters?,
        tools: [AITool]?,
        skipsThinking: Bool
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
                    // How long to wait between bytes, not for the whole answer.
                    // Nothing arrives while a large model loads from disk or
                    // reads a long prompt, which can take minutes on its own.
                    request.timeoutInterval = 300

                    let reasoningField = await self.reasoningField
                    var apiMessages: [[String: Any]] = []

                    if let systemPrompt {
                        apiMessages.append(["role": "system", "content": systemPrompt])
                    }

                    // A tool's result can only be text here. Its pictures
                    // come right after the results, as if attached.
                    var toolPictures: [[String: Any]] = []
                    func sendToolPictures() {
                        guard !toolPictures.isEmpty else { return }
                        let words: [String: Any] = ["type": "text", "text": "The pictures the tool returned:"]
                        apiMessages.append(["role": "user", "content": [words] + toolPictures])
                        toolPictures = []
                    }
                    for msg in messages {
                        if msg.role != .tool { sendToolPictures() }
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
                            let split = msg.content.separatingThinkBlocks
                            if let reasoningField, let thought = split.reasoning {
                                msgDict[reasoningField] = thought
                                msgDict["content"] = split.answer
                            }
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
                        // With pictures, the content is an array of parts.
                        if !msg.images.isEmpty {
                            let pictures = msg.images.map { picture -> [String: Any] in
                                [
                                    "type": "image_url",
                                    "image_url": ["url": "data:\(ModelImage.mimeType(of: picture));base64,\(picture.base64EncodedString())"],
                                ]
                            }
                            if msg.role == .tool {
                                toolPictures += pictures
                            } else {
                                let words: [[String: Any]] = [["type": "text", "text": msg.content]]
                                msgDict["content"] = words + pictures
                            }
                        }
                        apiMessages.append(msgDict)
                    }
                    sendToolPictures()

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
                    if let tools = tools, !tools.isEmpty, await self.canUseTools(actualModel) {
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
                            // Settings used to go down to 0, which vLLM turns away.
                            body["top_p"] = max(topP, 0.01)
                        }
                        if let maxTokens = params.maxTokens {
                            body["max_tokens"] = maxTokens
                        }
                    }

                    if skipsThinking || parameters?.thinksFirst == false {
                        if await self.canSkipThinking {
                            body["chat_template_kwargs"] = ["enable_thinking": false]
                        } else if await self.modelsWithThinkingSwitch.contains(actualModel) {
                            body["reasoning_effort"] = "none"
                        }
                    } else if parameters?.thinksBriefly == true, await self.brieflyThinkingModels.contains(actualModel) {
                        body["reasoning_effort"] = "low"
                    }

                    for field in await self.fieldsRefused(by: actualModel) { Self.leaveOut(field, from: &body) }

                    let askedForUsage = await self.streamUsageEnabled()
                    if askedForUsage {
                        body["stream_options"] = ["include_usage": true]
                    }
                    request.httpBody = try encodeChatRequestBody(body)

                    var (bytes, response) = try await URLSession.shared.bytes(for: request)
                    var status = (response as? HTTPURLResponse)?.statusCode ?? 0

                    // A strict server may reject the usage request outright.
                    // Retry once without it rather than failing the message.
                    if askedForUsage, status == 400 || status == 422 {
                        body.removeValue(forKey: "stream_options")
                        request.httpBody = try encodeChatRequestBody(body)
                        (bytes, response) = try await URLSession.shared.bytes(for: request)
                        status = (response as? HTTPURLResponse)?.statusCode ?? 0
                        // Only when that was the objection: a prompt that's
                        // too long is refused either way, and it used to turn
                        // token counts off for the rest of the session.
                        if status == 200 { await self.disableStreamUsage() }
                    }

                    var errorBody = ""
                    // A server that can't stream says so (GPT4All's has);
                    // it can still answer all at once.
                    if status == 400 || status == 422 {
                        errorBody = try await Self.errorBody(of: bytes)
                        if Self.refusesStreaming(errorBody) {
                            body["stream"] = false
                            request.httpBody = try encodeChatRequestBody(body)
                            (bytes, response) = try await URLSession.shared.bytes(for: request)
                            status = (response as? HTTPURLResponse)?.statusCode ?? 0
                            errorBody = ""
                        }
                    }

                    // Some models take no temperature, or a length limit only
                    // under its newer name (OpenAI's own do), and refuse the
                    // message over it. The refusal names the field.
                    while status == 400 || status == 422 {
                        if errorBody.isEmpty { errorBody = try await Self.errorBody(of: bytes) }
                        guard let field = Self.refusedField(in: errorBody, of: body), Self.leaveOut(field, from: &body) else { break }
                        await self.noteRefusal(of: field, by: actualModel)
                        request.httpBody = try encodeChatRequestBody(body)
                        (bytes, response) = try await URLSession.shared.bytes(for: request)
                        status = (response as? HTTPURLResponse)?.statusCode ?? 0
                        errorBody = ""
                    }

                    // One that can't use tools with this model refuses the
                    // whole message (llama.cpp without --jinja, vLLM without
                    // a tool parser): it's asked again without them.
                    if [400, 422, 500, 501].contains(status), body["tools"] != nil {
                        if errorBody.isEmpty { errorBody = try await Self.errorBody(of: bytes) }
                        if ServerErrorText.refusesTools(errorBody) {
                            body.removeValue(forKey: "tools")
                            body.removeValue(forKey: "tool_choice")
                            request.httpBody = try encodeChatRequestBody(body)
                            (bytes, response) = try await URLSession.shared.bytes(for: request)
                            status = (response as? HTTPURLResponse)?.statusCode ?? 0
                            errorBody = ""
                            if status == 200 { await self.noteNoTools(actualModel) }
                        }
                    }

                    guard status == 200 else {
                        if status == 401 || status == 403 {
                            throw AIServiceError.serverError(Self.authFailureMessage(backendName: backendName, sentToken: apiKey != nil))
                        }
                        // The body says what went wrong (no model loaded, an
                        // unknown model, a prompt past the context length);
                        // a bare status code left the user guessing.
                        if errorBody.isEmpty { errorBody = try await Self.errorBody(of: bytes) }
                        let detail = ServerErrorText.message(in: errorBody)
                        if status == 404 {
                            throw AIServiceError.modelNotFound(detail ?? "\(backendName) doesn't know the model '\(actualModel)'.")
                        }
                        throw AIServiceError.serverError(detail ?? "\(backendName) returned HTTP \(status).")
                    }

                    // OpenAI streams tool calls as deltas keyed by `index`: the
                    // first fragment carries id + name, later fragments append
                    // `arguments` a few characters at a time. Accumulate them
                    // and emit complete calls once, at the end — yielding each
                    // raw fragment (as the old code did) produced calls with
                    // empty names and truncated JSON.
                    var assembler = OpenAIToolCallAssembler()
                    var reasoning = ReasoningTagger()
                    var marks = ReasoningMarks()
                    var knownField = reasoningField
                    // What came outside any frame: the whole answer as one
                    // JSON document, from a server that doesn't stream. It
                    // used to be skipped, and the answer was blank.
                    var unframed = ""
                    var sawFrame = false
                    var sawEnd = false

                    for try await line in bytes.serverLines {
                        if Task.isCancelled { break }

                        // SSE lines are prefixed with "data:"; the space
                        // after the colon is optional and some servers omit it.
                        guard line.hasPrefix("data:") else {
                            if !sawFrame, unframed.utf8.count < 4_000_000 { unframed += line + "\n" }
                            continue
                        }
                        sawFrame = true

                        var field = line.dropFirst(5)
                        if field.first == " " { field = field.dropFirst() }
                        let payload = String(field)

                        // Stream termination signal
                        if payload == "[DONE]" {
                            sawEnd = true
                            break
                        }

                        guard let data = payload.data(using: .utf8) else { continue }

                        // A failure after the stream has started (the model
                        // crashed, the context overflowed) arrives as an
                        // error frame. It decodes as an empty chunk, so it
                        // used to be skipped and the answer just ended blank.
                        if let failure = ServerErrorText.streamedError(in: payload) {
                            throw AIServiceError.serverError(failure)
                        }

                        guard let chunk = try? JSONDecoder().decode(OpenAIStreamChunk.self, from: data) else {
                            continue
                        }

                        if let usage = chunk.usage?.asUsage {
                            continuation.yield(.usage(usage))
                        }
                        if chunk.choices?.first?.finishReason?.isEmpty == false { sawEnd = true }
                        if chunk.choices?.first?.finishReason == "length" {
                            continuation.yield(.usage(AIUsage(reachedLengthLimit: true)))
                        }

                        guard let delta = chunk.choices?.first?.delta else { continue }

                        // Reasoning split out by the server comes first.
                        let thought = reasoning.reasoning(delta.reasoningContent ?? delta.reasoning ?? "")
                        if !thought.isEmpty {
                            let field = delta.reasoningContent?.isEmpty == false ? "reasoning_content" : "reasoning"
                            if knownField != field {
                                knownField = field
                                await self.noteReasoningField(field)
                            }
                            continuation.yield(.text(thought))
                        }

                        // Accumulate streamed tool-call fragments by index.
                        if let toolCalls = delta.toolCalls {
                            assembler.ingest(toolCalls)
                        }

                        let answer = reasoning.answer(marks.read(delta.content ?? ""))
                        if !answer.isEmpty {
                            continuation.yield(.text(answer))
                        }
                    }
                    if sawEnd {
                        await self.noteMarkedEnd()
                    } else if sawFrame, !Task.isCancelled, await self.marksTheEnd {
                        throw AIServiceError.cannotAnswer(
                            "\(backendName) stopped before the answer was finished.",
                            tip: "The model may have crashed or run out of memory. Try again, or pick a smaller one.")
                    }
                    if !sawFrame, !Task.isCancelled {
                        if let failure = ServerErrorText.streamedError(in: unframed) {
                            throw AIServiceError.serverError(failure)
                        }
                        if let whole = try? JSONDecoder().decode(OpenAIWholeAnswer.self, from: Data(unframed.utf8)) {
                            if let usage = whole.usage?.asUsage { continuation.yield(.usage(usage)) }
                            if let choice = whole.choices.first {
                                if choice.finishReason == "length" {
                                    continuation.yield(.usage(AIUsage(reachedLengthLimit: true)))
                                }
                                let message = choice.message
                                let thought = reasoning.reasoning(message.reasoningContent ?? message.reasoning ?? "")
                                if !thought.isEmpty { continuation.yield(.text(thought)) }
                                let answer = reasoning.answer(marks.read(message.content ?? ""))
                                if !answer.isEmpty { continuation.yield(.text(answer)) }
                                // Not numbered here, as streamed ones are.
                                assembler.ingest((message.toolCalls ?? []).enumerated().map { index, call in
                                    OpenAIStreamChunk.OpenAIToolCall(index: index, id: call.id, type: call.type, function: call.function)
                                })
                            }
                        }
                    }
                    let closing = reasoning.answer(marks.finish()) + reasoning.close()
                    if !closing.isEmpty {
                        continuation.yield(.text(closing))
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

    /// The start of what a refusal says.
    private nonisolated static func errorBody(of bytes: URLSession.AsyncBytes) async throws -> String {
        var body = ""
        for try await line in bytes.serverLines {
            body += line + "\n"
            if body.utf8.count > 4096 { break }
        }
        return body
    }

    /// The settings each model has refused to be sent.
    private var refusedFields: [String: Set<String>] = [:]
    private func fieldsRefused(by model: String) -> Set<String> { refusedFields[model] ?? [] }
    private func noteRefusal(of field: String, by model: String) { refusedFields[model, default: []].insert(field) }

    /// The setting a refusal is about: `{"error": {"param": "temperature",
    /// "code": "unsupported_value"}}`. nil for one the message can't do
    /// without, and for a value that's only out of range.
    nonisolated static func refusedField(in errorBody: String, of body: [String: Any] = [:]) -> String? {
        // Each server words this one its own way, and an answer that was
        // thought over beats none.
        if body["reasoning_effort"] != nil, errorBody.lowercased().contains("reasoning") { return "reasoning_effort" }
        guard let object = try? JSONSerialization.jsonObject(with: Data(errorBody.utf8)) as? [String: Any],
              let error = object["error"] as? [String: Any],
              let field = error["param"] as? String, ["temperature", "top_p", "max_tokens"].contains(field) else { return nil }
        let code = (error["code"] as? String ?? "").lowercased()
        let message = (error["message"] as? String ?? "").lowercased()
        return code.hasPrefix("unsupported") || message.contains("not support") || message.contains("unsupported") ? field : nil
    }

    /// Takes a setting out of a request, or gives it the name that's taken
    /// now; false if it wasn't there.
    @discardableResult
    nonisolated static func leaveOut(_ field: String, from body: inout [String: Any]) -> Bool {
        guard let value = body.removeValue(forKey: field) else { return false }
        if field == "max_tokens" { body["max_completion_tokens"] = value }
        return true
    }

    /// Whether a refusal is about streaming itself, rather than about asking
    /// for token counts with it.
    nonisolated static func refusesStreaming(_ errorBody: String) -> Bool {
        guard let message = ServerErrorText.message(in: errorBody)?.lowercased() else { return false }
        return message.contains("stream") && !message.contains("stream_options")
    }

    nonisolated func generateOnce(prompt: String, systemPrompt: String?, modelOverride: String?, parameters: AIParameters?, tools: [AITool]?) async throws -> String {
        var result = ""
        let messages = [ChatMessage(role: .user, content: prompt)]
        // Nor is the thinking worth waiting for, as with Ollama.
        for try await chunk in stream(
            messages: messages, systemPrompt: systemPrompt, modelOverride: modelOverride,
            parameters: parameters, tools: tools, skipsThinking: true
        ) {
            if case .text(let text) = chunk {
                result += text
            }
        }
        // One-shot callers (titles, emoji, routing, summaries) want the
        // answer alone, never a thinking model's reasoning.
        return result.strippingThinkBlocks
    }
}

// MARK: - Streaming tool-call reassembly

/// Mutable accumulator for a tool call being streamed in `index`-keyed
/// fragments across many SSE chunks.
private nonisolated struct PartialToolCall {
    var id: String?
    var name: String?
    var arguments: String = ""
}

/// Reassembles OpenAI streaming tool-call deltas into complete calls. The
/// server sends one fragment per SSE chunk keyed by `index`: the first carries
/// `id` + `name`, later ones append a few characters of `arguments`. Extracted
/// from the stream loop so the merge logic is unit-testable without a live
/// server. Fragments with no usable name are dropped.
nonisolated struct OpenAIToolCallAssembler {
    /// In the order they first arrived, even if a server numbers them oddly.
    private var calls: [PartialToolCall] = []
    /// Where in `calls` the call each index now stands for is.
    private var positions: [Int: Int] = [:]

    mutating func ingest(_ fragments: [OpenAIStreamChunk.OpenAIToolCall]) {
        for fragment in fragments {
            let index = fragment.index ?? 0
            // Some servers repeat the fields as "" on later fragments, which
            // used to wipe the name and lose the call.
            let id = fragment.id.flatMap { $0.isEmpty ? nil : $0 }
            let name = fragment.function?.name.flatMap { $0.isEmpty ? nil : $0 }

            var position = positions[index]
            // Others send every call as index 0. A new id with a name is
            // another call, not more of the last one.
            if let current = position, let id, name != nil,
               let known = calls[current].id, known != id {
                position = nil
            }
            let target = position ?? calls.count
            if position == nil {
                calls.append(PartialToolCall())
                positions[index] = target
            }
            if let id { calls[target].id = id }
            if let name { calls[target].name = name }
            if let args = fragment.function?.arguments { calls[target].arguments += args }
        }
    }

    func assembled() -> [AIToolCall] {
        calls.compactMap { partial -> AIToolCall? in
            guard let name = partial.name else { return nil }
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
        /// Optional: some servers send the closing `finish_reason` chunk
        /// with no delta at all, and failing to decode it lost the reason.
        let delta: OpenAIStreamDelta?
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
        /// Reasoning sent apart from the answer: `reasoning_content` from
        /// llama.cpp, LM Studio and DeepSeek; `reasoning` from Ollama's
        /// OpenAI endpoint and vLLM.
        let reasoningContent: String?
        let reasoning: String?

        enum CodingKeys: String, CodingKey {
            case role, content, toolCalls = "tool_calls"
            case reasoningContent = "reasoning_content"
            case reasoning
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

/// An answer sent in one piece rather than streamed.
nonisolated struct OpenAIWholeAnswer: Decodable, Sendable {
    let choices: [Choice]
    let usage: OpenAIStreamChunk.OpenAIUsage?

    nonisolated struct Choice: Decodable, Sendable {
        let message: OpenAIStreamChunk.OpenAIStreamDelta
        let finishReason: String?

        enum CodingKeys: String, CodingKey {
            case message
            case finishReason = "finish_reason"
        }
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

/// One entry of LM Studio's native listing, as `/api/v0/models` has it.
nonisolated struct LMStudioModel: Decodable, Sendable {
    let id: String
    let type: String?
    let state: String?
    let capabilities: [String]?
    /// The context size it's loaded with, on LM Studio versions that say.
    var loadedContextLength: Int?
    /// Whether it thinks before it answers unless told not to, and can be.
    var hasThinkingSwitch = false
    /// Whether it can be told to think less than it does by itself.
    var canThinkBriefly = false

    enum CodingKeys: String, CodingKey {
        case id, type, state, capabilities
        case loadedContextLength = "loaded_context_length"
    }

    /// The models in either form of the listing; nil if it's something else,
    /// as LM Studio answers 200 to addresses it doesn't have.
    static func listing(from data: Data) -> [LMStudioModel]? {
        let decoder = JSONDecoder()
        if let current = try? decoder.decode(LMStudioCurrentListing.self, from: data) {
            return current.models.flatMap(\.entries)
        }
        return (try? decoder.decode(LMStudioModelsResponse.self, from: data))?.data
    }

    /// Each model's context size, by id: LM Studio's once it's loaded. The
    /// others say beforehand what it will be.
    static func windows(in listing: [LMStudioModel]) -> [String: Int] {
        var windows: [String: Int] = [:]
        for model in listing where model.state != "not-loaded" {
            if let size = model.loadedContextLength, size > 0 { windows[model.id] = size }
        }
        return windows
    }
}

/// What servers other than LM Studio add to an entry of `/v1/models`. Read
/// field by field: they have no standard, and one in an unexpected form
/// shouldn't cost the others.
nonisolated struct ServerListedModel: Decodable, Sendable {
    let id: String
    let window: Int?
    let kind: String?
    let isLoaded: Bool

    private nonisolated struct Key: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(_ name: String) { stringValue = name }
        init?(stringValue: String) { self.init(stringValue) }
        init?(intValue: Int) { nil }
    }

    init(from decoder: Decoder) throws {
        let entry = try decoder.container(keyedBy: Key.self)
        id = try entry.decode(String.self, forKey: Key("id"))

        // llama.cpp puts it under "meta" for the model it runs, and beside
        // the name for the ones it can load; vLLM calls it max_model_len.
        // Never "n_ctx_train", which is what the model could read, not what
        // it was started with.
        let meta = try? entry.nestedContainer(keyedBy: Key.self, forKey: Key("meta"))
        let sizes = [try? meta?.decode(Int.self, forKey: Key("n_ctx"))]
            + ["context_length", "max_model_len", "context_window"].map { try? entry.decode(Int.self, forKey: Key($0)) }
        window = sizes.compactMap { $0 }.first { $0 > 0 }

        let architecture = try? entry.nestedContainer(keyedBy: Key.self, forKey: Key("architecture"))
        let reads = try? architecture?.decode([String].self, forKey: Key("input_modalities"))
        let writes = try? architecture?.decode([String].self, forKey: Key("output_modalities"))
        if AIServiceManager.modelLikelyEmbeds(id) {
            kind = "embeddings"
        } else if let writes, !writes.isEmpty, !writes.contains("text") {
            // Speech or decisions: listed, but it can't chat.
            kind = "decision"
        } else {
            kind = reads.map { $0.contains("image") ? "vlm" : "llm" }
        }

        let status = try? entry.nestedContainer(keyedBy: Key.self, forKey: Key("status"))
        let state = try? status?.decode(String.self, forKey: Key("value"))
        isLoaded = state.map { $0 == "loaded" || $0 == "sleeping" } ?? (meta != nil)
    }

    /// The entries that say more than a name, in LM Studio's terms.
    static func listing(from data: Data) -> [LMStudioModel] {
        guard let models = (try? JSONDecoder().decode(Listing.self, from: data))?.data else { return [] }
        guard models.contains(where: { $0.window != nil || ($0.kind != nil && $0.kind != "embeddings") }) else { return [] }
        return models.map {
            LMStudioModel(id: $0.id, type: $0.kind, state: $0.isLoaded ? "loaded" : nil,
                          capabilities: nil, loadedContextLength: $0.window)
        }
    }

    private nonisolated struct Listing: Decodable { let data: [ServerListedModel] }
}

nonisolated struct LMStudioModelsResponse: Decodable, Sendable {
    let data: [LMStudioModel]
}

/// LM Studio's native listing since 0.4, `/api/v1/models`.
nonisolated struct LMStudioCurrentListing: Decodable, Sendable {
    let models: [Model]

    struct Model: Decodable, Sendable {
        let key: String
        let type: String
        let loadedInstances: [Instance]?
        let capabilities: Capabilities?

        enum CodingKeys: String, CodingKey {
            case key, type, capabilities, loadedInstances = "loaded_instances"
        }

        /// The same as the older listing had it: an entry for each time it's
        /// loaded, under the name it was loaded as, or one for the model.
        var entries: [LMStudioModel] {
            let kind = type == "embedding" ? "embeddings" : type == "llm" && capabilities?.vision == true ? "vlm" : type
            let abilities = capabilities?.trainedForToolUse == true ? ["tool_use"] : []
            let thinks = capabilities?.reasoning.map { $0.allowedOptions?.contains("off") == true && $0.standard != "off" } ?? false
            let isBrief = capabilities?.reasoning.map { $0.allowedOptions?.contains("low") == true && !["low", "off"].contains($0.standard ?? "") } ?? false
            let loaded = (loadedInstances ?? []).map {
                LMStudioModel(id: $0.id, type: kind, state: "loaded", capabilities: abilities,
                              loadedContextLength: $0.config?.contextLength, hasThinkingSwitch: thinks, canThinkBriefly: isBrief)
            }
            guard !loaded.contains(where: { $0.id == key }) else { return loaded }
            return loaded + [LMStudioModel(id: key, type: kind, state: "not-loaded", capabilities: abilities,
                                           hasThinkingSwitch: thinks, canThinkBriefly: isBrief)]
        }
    }

    struct Instance: Decodable, Sendable {
        let id: String
        let config: Config?
    }

    struct Config: Decodable, Sendable {
        let contextLength: Int?
        enum CodingKeys: String, CodingKey { case contextLength = "context_length" }
    }

    struct Capabilities: Decodable, Sendable {
        let vision: Bool?
        let trainedForToolUse: Bool?
        let reasoning: Reasoning?
        enum CodingKeys: String, CodingKey { case vision, reasoning, trainedForToolUse = "trained_for_tool_use" }
    }

    struct Reasoning: Decodable, Sendable {
        let allowedOptions: [String]?
        let standard: String?
        enum CodingKeys: String, CodingKey { case allowedOptions = "allowed_options", standard = "default" }
    }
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