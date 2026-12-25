//
//  LiveBackendIntegrationTests.swift
//  LocalMindTests
//
//  Exercises the real service classes against a real Ollama and a real MCP
//  server — no mocks anywhere in the path.
//
//  This layer exists because its absence hid a total failure of tool calling.
//  The mock backend used by the rest of the suite never encodes a request, so
//  a body that JSONSerialization refuses to write looked correct in every test
//  while crashing against an actual server. Anything that only breaks on the
//  wire belongs here.
//
//  Every test skips cleanly when the dependency isn't present, so the suite
//  still passes on a machine without Ollama or without a network.
//

import XCTest
@testable import LocalMind

/// Shared probes for the external dependencies these tests need.
enum LiveEnvironment {
    static let ollamaURL = URL(string: "http://localhost:11434")!
    /// Small and fast — fine for plain generation.
    static let chatModel = "qwen2.5-coder:3b"
    static let visionModel = "llava:latest"

    /// Models known to emit *native* `tool_calls`, most preferred first.
    ///
    /// This distinction matters and isn't obvious: a model can look like it's
    /// calling a tool while actually writing a fenced JSON blob into its normal
    /// text, which no client can execute. qwen2.5-coder:3b does exactly that.
    /// Only models that emit the real field can exercise the tool path.
    static let toolCapableModels = [
        "qwen3:8b", "qwen3", "llama3.1", "llama3.2", "mistral-nemo", "command-r", "firefunction-v2"
    ]

    /// The first available model that genuinely supports tool calling.
    static func toolCapableModel(from installed: [String]) -> String? {
        for candidate in toolCapableModels {
            if let match = installed.first(where: { $0 == candidate || $0.hasPrefix(candidate + ":") }) {
                return match
            }
        }
        return nil
    }

    static func ollamaModels() async -> [String] {
        var request = URLRequest(url: ollamaURL.appendingPathComponent("api/tags"))
        request.timeoutInterval = 5
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = json["models"] as? [[String: Any]] else { return [] }
        return models.compactMap { $0["name"] as? String }
    }

    static func requireOllama(_ model: String? = nil) async throws -> [String] {
        let models = await ollamaModels()
        try XCTSkipIf(models.isEmpty, "Ollama isn't running — skipping live backend test")
        if let model {
            try XCTSkipUnless(models.contains(model), "Model \(model) isn't pulled — skipping")
        }
        return models
    }

    // MARK: Any live chat backend

    /// A running backend with a chat model ready to answer.
    struct ChatBackend {
        let service: any AIServiceProtocol
        let model: String
        let label: String
    }

    /// Ollama when it has `chatModel`, otherwise an OpenAI-compatible server
    /// (LM Studio, …) with a model already loaded. Lets the end-to-end layer
    /// run on whichever local stack a machine actually has, instead of
    /// skipping wholesale on one without Ollama models.
    static func requireChatBackend() async throws -> ChatBackend {
        // One of Ollama's by name: TEST_RUNNER_LOCALMIND_OLLAMA_MODEL.
        if let named = ProcessInfo.processInfo.environment["LOCALMIND_OLLAMA_MODEL"] {
            let ollama = await MainActor.run { OllamaService(baseURL: LiveEnvironment.ollamaURL, model: named) }
            return ChatBackend(service: ollama, model: named, label: "Ollama · \(named)")
        }
        // The services' initializers are main-actor isolated.
        if await ollamaModels().contains(chatModel) {
            let ollama = await MainActor.run { OllamaService(baseURL: LiveEnvironment.ollamaURL, model: LiveEnvironment.chatModel) }
            return ChatBackend(service: ollama, model: chatModel, label: "Ollama · \(chatModel)")
        }
        if let server = await openAICompatibleServer() {
            let service = await MainActor.run {
                OpenAICompatibleService(baseURL: server.url, model: server.model, displayName: "Live")
            }
            return ChatBackend(service: service, model: server.model, label: "OpenAI-compatible · \(server.model)")
        }
        throw XCTSkip("No live chat backend: neither Ollama with \(chatModel) nor an OpenAI-compatible server with a loaded model")
    }

    /// Ports to look for an OpenAI-compatible server on. LM Studio defaults
    /// to 1234 but the port is user-configurable; override with
    /// TEST_RUNNER_LOCALMIND_OPENAI_URL.
    static var openAICandidateURLs: [URL] {
        let environment = ProcessInfo.processInfo.environment
        if let raw = environment["LOCALMIND_OPENAI_URL"] ?? environment["TEST_RUNNER_LOCALMIND_OPENAI_URL"],
           let url = URL(string: raw) {
            return [url]
        }
        return [1234, 1235, 8080, 1337].compactMap { URL(string: "http://localhost:\($0)") }
    }

    /// The first reachable OpenAI-compatible server and the chat model to use
    /// on it: TEST_RUNNER_LOCALMIND_LIVE_MODEL if set, else a *loaded* chat
    /// model (tool-capable preferred). Never picks an unloaded one — on LM
    /// Studio that would silently start loading a model of arbitrary size.
    static func openAICompatibleServer(requireVision: Bool = false) async -> (url: URL, model: String)? {
        let environment = ProcessInfo.processInfo.environment
        let pinned = environment["LOCALMIND_LIVE_MODEL"] ?? environment["TEST_RUNNER_LOCALMIND_LIVE_MODEL"]
        for url in openAICandidateURLs {
            var probe = URLRequest(url: url.appendingPathComponent("v1/models"))
            probe.timeoutInterval = 3
            guard let (_, response) = try? await URLSession.shared.data(for: probe),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { continue }
            if let pinned, !requireVision { return (url, pinned) }
            if let model = await loadedLMStudioChatModel(at: url, requireVision: requireVision) {
                return (url, model)
            }
        }
        return nil
    }

    /// LM Studio's native API reports type, load state and capabilities,
    /// which the OpenAI-style list doesn't.
    private static func loadedLMStudioChatModel(at url: URL, requireVision: Bool) async -> String? {
        var request = URLRequest(url: url.appendingPathComponent("api/v0/models"))
        request.timeoutInterval = 3
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = json["data"] as? [[String: Any]] else { return nil }
        let loaded = models.filter { model in
            let type = model["type"] as? String
            let typeOK = requireVision ? type == "vlm" : (type == "llm" || type == "vlm")
            return typeOK && model["state"] as? String == "loaded"
        }
        let toolCapable = loaded.first { ($0["capabilities"] as? [String])?.contains("tool_use") == true }
        return (toolCapable ?? loaded.first)?["id"] as? String
    }

    /// Whether npx exists, which the filesystem MCP server needs.
    static func requireNPX() throws {
        let found = (try? MCPClient.resolveExecutable("npx")) != nil
        try XCTSkipUnless(found, "npx not on PATH — skipping live MCP test")
    }

    /// Live MCP tests are opt-in. Run them with:
    ///
    ///     TEST_RUNNER_LOCALMIND_LIVE_MCP=1 xcodebuild test \
    ///       -scheme LocalMind -destination 'platform=macOS' \
    ///       -parallel-testing-enabled NO \
    ///       -only-testing:LocalMindTests/LiveMCPTests
    ///
    /// The `TEST_RUNNER_` prefix is required — xcodebuild doesn't pass the
    /// shell's environment through to the test host, it forwards only
    /// variables with that prefix (and strips it).
    ///
    /// They're off by default because they spawn real `npx` servers inside a
    /// test host that is itself a full app instance, connecting to whatever
    /// MCP servers the developer has configured. A dozen node and python
    /// processes then compete for the machine, and a handshake that takes 2s
    /// in isolation blows past any reasonable timeout — non-determinism that
    /// has nothing to do with the code under test. `-parallel-testing-enabled
    /// NO` matters for the same reason.
    static func requireLiveMCPOptIn() throws {
        let environment = ProcessInfo.processInfo.environment
        let enabled = environment["LOCALMIND_LIVE_MCP"] == "1"
            || environment["TEST_RUNNER_LOCALMIND_LIVE_MCP"] == "1"
        try XCTSkipUnless(enabled, "Set TEST_RUNNER_LOCALMIND_LIVE_MCP=1 to run live MCP tests")
    }
}

// MARK: - Ollama, end to end

final class LiveOllamaTests: XCTestCase {

    private func service() -> OllamaService {
        OllamaService(baseURL: LiveEnvironment.ollamaURL, model: LiveEnvironment.chatModel)
    }

    func testAvailabilityAndModelListing() async throws {
        _ = try await LiveEnvironment.requireOllama()
        let ollama = service()

        let available = await ollama.checkAvailability()
        XCTAssertTrue(available)

        let models = try await ollama.listModels()
        XCTAssertFalse(models.isEmpty)
        // The decoder has to cope with whatever the daemon actually returns.
        XCTAssertTrue(models.allSatisfy { !$0.name.isEmpty })
        XCTAssertNotNil(models.first?.formattedSize)
    }

    func testStreamingProducesTextAndUsage() async throws {
        _ = try await LiveEnvironment.requireOllama(LiveEnvironment.chatModel)
        let ollama = service()

        var text = ""
        var usage: AIUsage?
        var sawDone = false

        for try await chunk in ollama.streamChat(
            messages: [ChatMessage(role: .user, content: "Reply with exactly: ready")],
            systemPrompt: "Answer in one word.",
            modelOverride: LiveEnvironment.chatModel,
            parameters: AIParameters(temperature: 0),
            tools: nil
        ) {
            switch chunk {
            case .text(let piece): text += piece
            case .usage(let value): usage = value
            case .done: sawDone = true
            default: break
            }
        }

        XCTAssertFalse(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "the model must actually answer")
        XCTAssertTrue(sawDone)
        // The real reason this test exists alongside the unit tests: these
        // counts come from the daemon, and nothing mocked can verify the
        // decoding of them.
        let reported = try XCTUnwrap(usage, "Ollama reports token counts on its final chunk")
        XCTAssertGreaterThan(reported.completionTokens ?? 0, 0)
        XCTAssertGreaterThan(reported.promptTokens ?? 0, 0)
        XCTAssertGreaterThan(reported.generationSeconds ?? 0, 0)
    }

    func testRequestWithToolsEncodesAndTheModelCallsThem() async throws {
        let installed = try await LiveEnvironment.requireOllama()
        guard let model = LiveEnvironment.toolCapableModel(from: installed) else { throw XCTSkip("no tool-capable model installed") }
        let ollama = await MainActor.run { OllamaService(baseURL: LiveEnvironment.ollamaURL, model: model) }

        // The exact failure that shipped: the schema is an AnyCodable, and
        // sending it unwrapped made JSONSerialization raise an Objective-C
        // exception that `try` cannot catch. If that regresses, this test
        // doesn't fail — the whole test process dies, which is louder.
        let schema = try JSONDecoder().decode(AnyCodable.self, from: Data("""
        {"type":"object",
         "properties":{"city":{"type":"string","description":"City name"}},
         "required":["city"]}
        """.utf8))
        let tool = AITool(id: "get_weather", name: "get_weather",
                          description: "Get the current weather for a city", inputSchema: schema)

        var calls: [AIToolCall] = []
        for try await chunk in ollama.streamChat(
            messages: [ChatMessage(role: .user, content: "What's the weather in Paris? Use the tool.")],
            systemPrompt: "You must use the provided tool.",
            modelOverride: model,
            parameters: AIParameters(temperature: 0),
            tools: [tool]
        ) {
            switch chunk {
            case .toolCall(let call): calls.append(call)
            case .toolCalls(let many): calls.append(contentsOf: many)
            default: break
            }
        }

        let call = try XCTUnwrap(calls.first, "the model should have called the tool")
        XCTAssertEqual(call.name, "get_weather")
        // Ollama sends arguments as an object; the service normalises them to a
        // JSON string so every backend looks the same downstream.
        let parsed = try XCTUnwrap(
            call.arguments.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any],
            "arguments must be a JSON object string"
        )
        XCTAssertNotNil(parsed["city"])
    }

    func testToolResultsAreFedBackAndAnswered() async throws {
        let installed = try await LiveEnvironment.requireOllama()
        guard let model = LiveEnvironment.toolCapableModel(from: installed) else { throw XCTSkip("no tool-capable model installed") }
        let ollama = await MainActor.run { OllamaService(baseURL: LiveEnvironment.ollamaURL, model: model) }

        // Round two of the loop: an assistant turn carrying tool_calls, then a
        // .tool message with the result. This is the message shape
        // streamChatWithTools builds, verified against a real server.
        var assistantTurn = ChatMessage(role: .assistant, content: "")
        assistantTurn.toolCalls = [AIToolCall(id: "call_1", name: "get_inventory", arguments: "{\"item\":\"apples\"}")]
        var toolTurn = ChatMessage(role: .tool, content: "apples: 42 in stock")
        toolTurn.toolCallID = "call_1"

        var answer = ""
        for try await chunk in ollama.streamChat(
            messages: [
                ChatMessage(role: .user, content: "How many apples are in stock?"),
                assistantTurn,
                toolTurn
            ],
            systemPrompt: "Answer using the tool result. Be brief.",
            modelOverride: LiveEnvironment.chatModel,
            parameters: AIParameters(temperature: 0),
            tools: nil
        ) {
            if case .text(let piece) = chunk { answer += piece }
        }

        XCTAssertTrue(answer.strippingThinkBlocks.contains("42"),
                      "the model must actually use the tool result, not ignore it — got: \(answer.prefix(200))")
    }

    func testGenerateOnceReturnsCompleteText() async throws {
        _ = try await LiveEnvironment.requireOllama(LiveEnvironment.chatModel)
        let ollama = service()

        let reply = try await ollama.generateOnce(
            prompt: "Reply with exactly the word: pong",
            systemPrompt: "Reply with one word only.",
            modelOverride: LiveEnvironment.chatModel,
            parameters: AIParameters(temperature: 0),
            tools: nil
        )
        XCTAssertFalse(reply.strippingThinkBlocks.isEmpty)
    }

    func testUnknownModelSurfacesAReadableError() async throws {
        _ = try await LiveEnvironment.requireOllama()
        let ollama = service()

        do {
            for try await _ in ollama.streamChat(
                messages: [ChatMessage(role: .user, content: "hi")],
                systemPrompt: nil,
                modelOverride: "definitely-not-a-real-model:0b",
                parameters: nil,
                tools: nil
            ) {}
            XCTFail("a missing model should error rather than stream nothing")
        } catch let error as AIServiceError {
            // The user-facing text has to name the problem.
            let described = error.localizedDescription + (error.recoverySuggestion ?? "")
            XCTAssertFalse(described.isEmpty)
        }
    }

    func testCancellationStopsGeneration() async throws {
        _ = try await LiveEnvironment.requireOllama(LiveEnvironment.chatModel)
        let ollama = service()

        let task = Task {
            var pieces = 0
            for try await chunk in ollama.streamChat(
                messages: [ChatMessage(role: .user, content: "Count slowly from 1 to 200, one number per line.")],
                systemPrompt: nil,
                modelOverride: LiveEnvironment.chatModel,
                parameters: nil,
                tools: nil
            ) {
                if case .text = chunk { pieces += 1 }
            }
            return pieces
        }

        try await Task.sleep(nanoseconds: 1_500_000_000)
        task.cancel()
        _ = try? await task.value
        // Reaching here without hanging is the assertion: a cancelled stream
        // must terminate rather than run to completion in the background.
        XCTAssertTrue(task.isCancelled)
    }

    func testVisionModelAcceptsAnImage() async throws {
        let models = try await LiveEnvironment.requireOllama()
        try XCTSkipUnless(models.contains(LiveEnvironment.visionModel), "llava not pulled — skipping vision test")

        // A tiny generated PNG; the point is that image encoding reaches the
        // server intact, not what the model says about it.
        let size = 32
        let image = NSImage(size: NSSize(width: size, height: size))
        image.lockFocus()
        NSColor.red.setFill()
        NSRect(x: 0, y: 0, width: size, height: size).fill()
        image.unlockFocus()
        let tiff = try XCTUnwrap(image.tiffRepresentation)
        let png = try XCTUnwrap(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))

        let ollama = await MainActor.run { OllamaService(baseURL: LiveEnvironment.ollamaURL, model: LiveEnvironment.visionModel) }
        var answer = ""
        for try await chunk in ollama.streamChat(
            messages: [ChatMessage(role: .user, content: "What colour is this image?", imageData: png)],
            systemPrompt: nil,
            modelOverride: LiveEnvironment.visionModel,
            parameters: AIParameters(temperature: 0),
            tools: nil
        ) {
            if case .text(let piece) = chunk { answer += piece }
        }
        XCTAssertFalse(answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       "a vision request must round-trip and produce a response")
    }
}

// MARK: - OpenAI-compatible server (LM Studio, llama.cpp, …), end to end

/// The same wire-level checks as `LiveOllamaTests`, for the other backend
/// family. Its request and response shapes are entirely separate code — SSE
/// framing, tool calls streamed as fragments, string-encoded arguments, image
/// parts — so passing against Ollama says nothing about this path.
final class LiveOpenAICompatibleTests: XCTestCase {

    private func live() async throws -> (service: OpenAICompatibleService, model: String) {
        guard let server = await LiveEnvironment.openAICompatibleServer() else {
            throw XCTSkip("No OpenAI-compatible server with a loaded model")
        }
        let service = await MainActor.run {
            OpenAICompatibleService(baseURL: server.url, model: server.model, displayName: "Live")
        }
        return (service, server.model)
    }

    func testAvailabilityAndModelListing() async throws {
        let (service, model) = try await live()
        let available = await service.checkAvailability()
        XCTAssertTrue(available)
        let models = try await service.listModels()
        XCTAssertTrue(models.contains { $0.id == model }, "the loaded model must be listed")
    }

    func testStreamingProducesText() async throws {
        let (service, model) = try await live()
        var text = ""
        var sawDone = false
        for try await chunk in service.streamChat(
            messages: [ChatMessage(role: .user, content: "Reply with exactly: ready")],
            systemPrompt: "Answer in one word.",
            modelOverride: model,
            parameters: AIParameters(temperature: 0),
            tools: nil
        ) {
            switch chunk {
            case .text(let piece): text += piece
            case .done: sawDone = true
            default: break
            }
        }
        XCTAssertFalse(text.strippingThinkBlocks.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       "the model must actually answer")
        XCTAssertTrue(sawDone)
    }

    func testRequestWithToolsEncodesAndTheModelCallsThem() async throws {
        let (service, model) = try await live()
        let schema = try JSONDecoder().decode(AnyCodable.self, from: Data("""
        {"type":"object",
         "properties":{"city":{"type":"string","description":"City name"}},
         "required":["city"]}
        """.utf8))
        let tool = AITool(id: "get_weather", name: "get_weather",
                          description: "Get the current weather for a city", inputSchema: schema)

        var calls: [AIToolCall] = []
        for try await chunk in service.streamChat(
            messages: [ChatMessage(role: .user, content: "What's the weather in Paris? Use the tool.")],
            systemPrompt: "You must use the provided tool.",
            modelOverride: model,
            parameters: AIParameters(temperature: 0),
            tools: [tool]
        ) {
            switch chunk {
            case .toolCall(let call): calls.append(call)
            case .toolCalls(let many): calls.append(contentsOf: many)
            default: break
            }
        }

        let call = try XCTUnwrap(calls.first, "the model should have called the tool")
        XCTAssertEqual(call.name, "get_weather")
        XCTAssertFalse(call.id.isEmpty, "the call id is what ties the result back to the call")
        // Streamed as fragments; reassembled they must form one JSON object.
        let parsed = try XCTUnwrap(
            call.arguments.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any],
            "arguments must reassemble into a JSON object — got: \(call.arguments)"
        )
        XCTAssertNotNil(parsed["city"])
    }

    func testToolResultsAreFedBackAndAnswered() async throws {
        let (service, model) = try await live()
        var assistantTurn = ChatMessage(role: .assistant, content: "")
        assistantTurn.toolCalls = [AIToolCall(id: "call_1", name: "get_inventory", arguments: "{\"item\":\"apples\"}")]
        var toolTurn = ChatMessage(role: .tool, content: "apples: 42 in stock")
        toolTurn.toolCallID = "call_1"

        var answer = ""
        for try await chunk in service.streamChat(
            messages: [ChatMessage(role: .user, content: "How many apples are in stock?"), assistantTurn, toolTurn],
            systemPrompt: "Answer using the tool result. Be brief.",
            modelOverride: model,
            parameters: AIParameters(temperature: 0),
            tools: nil
        ) {
            if case .text(let piece) = chunk { answer += piece }
        }
        XCTAssertTrue(answer.strippingThinkBlocks.contains("42"),
                      "the model must use the tool result — got: \(answer.prefix(200))")
    }

    @MainActor
    func testFullToolLoopThroughTheManager() async throws {
        // The whole loop as the app runs it: the model calls a tool, the
        // manager executes it (here with no MCP service, so the result is a
        // well-formed error), feeds it back, and the model answers.
        let (service, model) = try await live()
        let manager = AIServiceManager()
        manager.setServiceForTesting(service)
        let schema = try JSONDecoder().decode(AnyCodable.self, from: Data(#"{"type":"object","properties":{"city":{"type":"string"}},"required":["city"]}"#.utf8))
        let tool = AITool(id: "get_weather", name: "get_weather", description: "Get the current weather for a city", inputSchema: schema)

        let outcome = try await manager.streamChatWithTools(
            service: service,
            messages: [ChatMessage(role: .user, content: "What's the weather in Paris? Use the tool.")],
            systemPrompt: "You must use the provided tool. If it fails, say so briefly.",
            modelOverride: model,
            parameters: AIParameters(temperature: 0),
            tools: [tool],
            maxToolRounds: 2,
            onDelta: { _ in }
        )
        XCTAssertFalse(outcome.toolRuns.isEmpty, "the tool round must be recorded")
        XCTAssertTrue(outcome.toolRuns.allSatisfy(\.isError), "no MCP service is connected, so the run is an error result")
        XCTAssertFalse(outcome.text.strippingThinkBlocks.isEmpty,
                       "after the failed tool the model must still produce an answer, not hang or go silent")
        XCTAssertFalse(manager.hasActiveRequests)
    }

    @MainActor
    func testDetectionPicksTheLoadedChatModelNotTheFirstListed() async throws {
        // The real connection flow, with isolated settings: preferred backend
        // OpenAI-compatible at the live server's URL, nothing chosen yet.
        guard let server = await LiveEnvironment.openAICompatibleServer() else {
            throw XCTSkip("No OpenAI-compatible server with a loaded model")
        }
        let suite = "LocalMindLiveDetect-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(AIBackend.openAICompatible.rawValue, forKey: "preferredBackend")
        defaults.set(server.url.absoluteString, forKey: "openAIServerURL")

        let manager = AIServiceManager(defaults: defaults)
        await manager.detectAndConnect()
        XCTAssertEqual(manager.currentBackend, .openAICompatible)

        let service = try XCTUnwrap(manager.currentService as? OpenAICompatibleService)
        let loaded = await service.preferredLoadedChatModel()
        try XCTSkipIf(loaded == nil, "server has no LM Studio-style native listing")
        XCTAssertEqual(manager.selectedOpenAIModel, loaded,
                       "the default must be a model that's actually loaded, not the first one listed")
    }

    func testGenerateOnceReturnsCompleteText() async throws {
        let (service, model) = try await live()
        let reply = try await service.generateOnce(
            prompt: "Reply with exactly the word: pong",
            systemPrompt: "Reply with one word only.",
            modelOverride: model,
            parameters: AIParameters(temperature: 0),
            tools: nil
        )
        XCTAssertFalse(reply.strippingThinkBlocks.isEmpty)
    }

    func testUnknownModelErrorsReadablyOrIsServed() async throws {
        // Servers differ here: llama.cpp and Jan refuse an unknown model, while
        // LM Studio answers with whatever model is loaded. Either is fine; what
        // isn't is a silent empty stream or a bare status code.
        let (service, _) = try await live()
        var text = ""
        do {
            for try await chunk in service.streamChat(
                messages: [ChatMessage(role: .user, content: "Reply with: hi")],
                systemPrompt: nil,
                modelOverride: "definitely-not-a-real-model-0b",
                parameters: AIParameters(temperature: 0, maxTokens: 64),
                tools: nil
            ) {
                if case .text(let piece) = chunk { text += piece }
            }
            XCTAssertFalse(text.strippingThinkBlocks.isEmpty,
                           "if the server accepts the request it must answer, not stream nothing")
        } catch {
            XCTAssertFalse(error.localizedDescription.contains("non-200"),
                           "the server's reason must come through — got: \(error.localizedDescription)")
        }
    }

    func testCancellationStopsGeneration() async throws {
        let (service, model) = try await live()
        let started = Date()
        let task = Task {
            var pieces = 0
            for try await chunk in service.streamChat(
                messages: [ChatMessage(role: .user, content: "Count slowly from 1 to 500, one number per line.")],
                systemPrompt: nil, modelOverride: model, parameters: nil, tools: nil
            ) {
                if case .text = chunk { pieces += 1 }
            }
            return pieces
        }
        try await Task.sleep(nanoseconds: 1_500_000_000)
        task.cancel()
        _ = try? await task.value
        XCTAssertLessThan(Date().timeIntervalSince(started), 10,
                          "a cancelled stream must stop promptly rather than run to completion")
    }

    func testVisionModelAcceptsAnImage() async throws {
        guard let server = await LiveEnvironment.openAICompatibleServer(requireVision: true) else {
            throw XCTSkip("No vision model loaded on the OpenAI-compatible server")
        }
        let service = await MainActor.run {
            OpenAICompatibleService(baseURL: server.url, model: server.model, displayName: "Live")
        }
        let size = 64
        let image = NSImage(size: NSSize(width: size, height: size))
        image.lockFocus()
        NSColor.red.setFill()
        NSRect(x: 0, y: 0, width: size, height: size).fill()
        image.unlockFocus()
        let tiff = try XCTUnwrap(image.tiffRepresentation)
        let png = try XCTUnwrap(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))

        var answer = ""
        for try await chunk in service.streamChat(
            messages: [ChatMessage(role: .user, content: "What colour is this image? One word.", imageData: png)],
            systemPrompt: nil, modelOverride: server.model,
            parameters: AIParameters(temperature: 0), tools: nil
        ) {
            if case .text(let piece) = chunk { answer += piece }
        }
        XCTAssertTrue(answer.strippingThinkBlocks.lowercased().contains("red"),
                      "the image must reach the model intact — got: \(answer.prefix(200))")
    }
}

// MARK: - Full generation pipeline against a live backend

@MainActor
final class LiveGenerationPipelineTests: XCTestCase {

    private var testDir: URL!
    private var dataStore: DataStore!
    private var aiManager: AIServiceManager!
    private var generationService: ChatGenerationService!

    override func setUp() {
        super.setUp()
        testDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalMindLive-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: testDir, withIntermediateDirectories: true)
        dataStore = DataStore(baseDirectoryOverride: testDir)
        aiManager = AIServiceManager()
        generationService = ChatGenerationService(dataStore: dataStore, aiManager: aiManager)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: testDir)
        super.tearDown()
    }

    private func waitForFinish(_ id: UUID, timeout: TimeInterval = 120) async {
        let start = Date()
        while generationService.isStreaming(id), Date().timeIntervalSince(start) < timeout {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    func testWholePipelineProducesAStoredAnswerWithRealStats() async throws {
        let backend = try await LiveEnvironment.requireChatBackend()
        aiManager.setServiceForTesting(backend.service)

        var conversation = Conversation(
            title: "Live",
            messages: [ChatMessage(role: .user, content: "Say hello in one short sentence.")]
        )
        conversation.modelOverride = backend.model
        dataStore.saveConversation(conversation)

        generationService.start(conversationID: conversation.id)
        await waitForFinish(conversation.id)

        let stored = try XCTUnwrap(dataStore.conversations.first { $0.id == conversation.id })
        let answer = try XCTUnwrap(stored.messages.last)
        XCTAssertEqual(answer.role, .assistant)
        XCTAssertFalse(answer.content.isEmpty)
        XCTAssertFalse(answer.content.hasPrefix("⚠️"), "the pipeline shouldn't error against a healthy backend")

        // Stats measured by the backend, not estimated — the whole point of
        // running this against a real daemon.
        XCTAssertTrue(answer.hasMeasuredTokens)
        XCTAssertGreaterThan(answer.tokensPerSecond ?? 0, 0)
        XCTAssertGreaterThan(answer.generationSeconds ?? 0, 0)
    }
}

// MARK: - MCP against a real server process

final class LiveMCPTests: XCTestCase {

    /// Spawns the official filesystem server over stdio, scoped to a temp dir.
    private func connectFilesystemServer(root: URL) async throws -> MCPClient {
        try LiveEnvironment.requireLiveMCPOptIn()
        try LiveEnvironment.requireNPX()
        let config = MCPServerConfig(
            name: "LiveFilesystem",
            transport: .stdio(
                command: "npx",
                args: ["-y", "@modelcontextprotocol/server-filesystem", root.path],
                env: nil
            ),
            enabled: true
        )
        let client = MCPClient(config: config)
        do {
            try await client.connect()
        } catch {
            throw XCTSkip("Couldn't start the filesystem MCP server (offline npx cache?): \(error.localizedDescription)")
        }
        return client
    }

    private func makeSandbox() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalMindMCP-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "hello from localmind".write(to: dir.appendingPathComponent("note.txt"), atomically: true, encoding: .utf8)
        return dir
    }

    func testHandshakeListsToolsWithUsableSchemas() async throws {
        let sandbox = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: sandbox) }
        let client = try await connectFilesystemServer(root: sandbox)
        defer { Task { await client.disconnect() } }

        let tools = try await client.listTools()
        XCTAssertFalse(tools.isEmpty)
        XCTAssertTrue(tools.contains { $0.name == "read_text_file" || $0.name == "read_file" })

        // Every advertised schema must survive the trip into a request body.
        // This is the exact conversion that was broken.
        for tool in tools {
            let unwrapped = tool.inputSchema.jsonValue
            XCTAssertTrue(
                JSONSerialization.isValidJSONObject(["parameters": unwrapped]),
                "schema for \(tool.name) can't be serialised — tool calling would crash"
            )
        }
    }

    func testCallingAToolReturnsRealContent() async throws {
        let sandbox = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: sandbox) }
        let client = try await connectFilesystemServer(root: sandbox)
        defer { Task { await client.disconnect() } }

        let content = try await client.callTool(
            name: "list_directory",
            arguments: ["path": sandbox.path]
        )
        let text = content.compactMap(\.text).joined(separator: "\n")
        XCTAssertTrue(text.contains("note.txt"), "the server should list the file we created")
    }

    func testToolErrorsSurfaceInsteadOfHanging() async throws {
        let sandbox = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: sandbox) }
        let client = try await connectFilesystemServer(root: sandbox)
        defer { Task { await client.disconnect() } }

        // Outside the allowed root: the server must refuse, and that refusal
        // has to come back rather than leaving the request pending forever.
        do {
            let content = try await client.callTool(name: "read_text_file", arguments: ["path": "/etc/passwd"])
            let text = content.compactMap(\.text).joined()
            XCTAssertTrue(text.lowercased().contains("denied") || text.lowercased().contains("outside")
                          || text.lowercased().contains("not allowed") || text.lowercased().contains("error"),
                          "a refused path should say so; got: \(text.prefix(120))")
        } catch {
            // An error response is equally acceptable — what matters is that
            // it terminates.
            XCTAssertFalse(error.localizedDescription.isEmpty)
        }
    }

    func testLaunchingAMissingServerFailsQuicklyWithAUsefulMessage() async throws {
        let config = MCPServerConfig(
            name: "Nonexistent",
            transport: .stdio(command: "localmind-definitely-not-installed", args: [], env: nil),
            enabled: true
        )
        let client = MCPClient(config: config)

        let start = Date()
        do {
            try await client.connect()
            XCTFail("connecting to a missing executable should throw")
        } catch {
            let elapsed = Date().timeIntervalSince(start)
            XCTAssertLessThan(elapsed, 10, "a missing binary must fail fast, not hang the UI on 'Connecting…'")
            XCTAssertTrue(error.localizedDescription.lowercased().contains("find")
                          || error.localizedDescription.lowercased().contains("not"),
                          "the message should explain what's missing: \(error.localizedDescription)")
        }
    }

    func testDisconnectUnblocksPendingWork() async throws {
        let sandbox = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: sandbox) }
        let client = try await connectFilesystemServer(root: sandbox)

        await client.disconnect()
        // After teardown, further calls must fail rather than wait on a
        // continuation nobody will ever resume.
        do {
            _ = try await client.listTools()
            XCTFail("a disconnected client shouldn't answer")
        } catch {
            XCTAssertFalse(error.localizedDescription.isEmpty)
        }
    }
}
