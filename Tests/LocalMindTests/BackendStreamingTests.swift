//
//  BackendStreamingTests.swift
//  LocalMindTests
//
//  Reasoning fields, error reporting and server-address handling for the
//  Ollama and OpenAI-compatible backends, against the scripted HTTP server
//  from OpenAIWireTests.
//

import Foundation
import XCTest
@testable import LocalMind

/// Drains a stream into its text, failing on nothing.
private func streamedText(_ stream: AsyncThrowingStream<AIStreamChunk, Error>) async throws -> String {
    var text = ""
    for try await chunk in stream {
        if case .text(let piece) = chunk { text += piece }
    }
    return text
}

private let hello = [ChatMessage(role: .user, content: "hi")]

// MARK: - Shared helpers

final class ReasoningTaggerTests: XCTestCase {

    func testReasoningThenAnswerIsWrappedOnce() {
        var tagger = ReasoningTagger()
        var out = tagger.reasoning("a")
        out += tagger.reasoning("b")
        out += tagger.answer("c")
        out += tagger.answer("d")
        out += tagger.close()
        XCTAssertEqual(out, "<think>ab</think>cd")
    }

    func testAnswerAloneIsUntouched() {
        var tagger = ReasoningTagger()
        XCTAssertEqual(tagger.answer("plain") + tagger.close(), "plain")
    }

    func testEmptyFragmentsOpenNothing() {
        var tagger = ReasoningTagger()
        XCTAssertEqual(tagger.reasoning(""), "")
        XCTAssertFalse(tagger.isOpen)
        XCTAssertEqual(tagger.close(), "")
    }
}

final class ReasoningMarksTests: XCTestCase {

    /// `reply` read whole, and a character at a time.
    private func read(_ reply: String) -> [String] {
        [[reply], reply.map(String.init)].map { pieces in
            var marks = ReasoningMarks()
            return pieces.map { marks.read($0) }.joined() + marks.finish()
        }
    }

    func testOtherModelsReasoningIsToldFromTheAnswer() {
        let replies = [
            "[THINK]Two and two.[/THINK]Four.",
            "<|channel>thoughtTwo and two.<channel|>Four.",
            "<|channel|>analysis<|message|>Two and two.<|end|><|start|>assistant<|channel|>final<|message|>Four.",
            "\n<thinking>Two and two.</thinking>Four."
        ]
        for reply in replies {
            XCTAssertEqual(read(reply), Array(repeating: "<think>Two and two.</think>Four.", count: 2), reply)
        }
        XCTAssertEqual(read("[THINK]Still going"), Array(repeating: "<think>Still going", count: 2))
    }

    func testOrdinaryRepliesAreLeftAlone() {
        for reply in ["Four.", "", "[THINK", "[1] is a list.", "Mistral writes [THINK] before it thinks.", " <b>Hi</b>", "<think>A</think>B"] {
            XCTAssertEqual(read(reply), [reply, reply])
        }
    }
}

final class ServerErrorTextTests: XCTestCase {

    func testTheTipFitsTheError() {
        for message in ["model requires more system memory (5.6 GiB) than is available (3.2 GiB)",
                        "Failed to load model: insufficient system resources", "CUDA out of memory"] {
            XCTAssertTrue(ServerErrorText.tip(for: message).contains("smaller"), message)
        }
        for message in ["the request exceeds the available context size, try increasing it",
                        "This model's maximum context length is 4096 tokens",
                        "The number of tokens to keep from the initial prompt is greater than the context length"] {
            XCTAssertTrue(ServerErrorText.tip(for: message).contains("new chat"), message)
        }
        XCTAssertTrue(ServerErrorText.tip(for: "No models loaded. Please load a model").contains("Load a model"))
        XCTAssertTrue(ServerErrorText.tip(for: "boom").contains("Try again"))
        XCTAssertTrue(ServerErrorText.tip(for: "invalid context").contains("Try again"))
    }

    func testCommonErrorShapes() {
        XCTAssertEqual(ServerErrorText.message(in: #"{"error":"model not loaded"}"#), "model not loaded")
        XCTAssertEqual(ServerErrorText.message(in: #"{"error":{"message":"No models loaded","type":"x"}}"#), "No models loaded")
        XCTAssertEqual(ServerErrorText.message(in: #"{"message":"bad request"}"#), "bad request")
        XCTAssertEqual(ServerErrorText.message(in: #"{"detail":"Not Found"}"#), "Not Found")
        XCTAssertEqual(ServerErrorText.message(in: "plain text failure"), "plain text failure")
    }

    func testUselessBodiesGiveNil() {
        XCTAssertNil(ServerErrorText.message(in: ""))
        XCTAssertNil(ServerErrorText.message(in: "<html><body>502</body></html>"))
        XCTAssertNil(ServerErrorText.message(in: "[1,2,3]"))
    }

    func testOnlyATopLevelErrorKeyCountsInAStream() {
        XCTAssertEqual(ServerErrorText.streamedError(in: #"{"error":{"message":"Context overflow"}}"#), "Context overflow")
        XCTAssertNil(ServerErrorText.streamedError(in: #"{"choices":[{"delta":{"content":"the \"error\" was mine"}}]}"#))
        XCTAssertNil(ServerErrorText.streamedError(in: #"{"choices":[],"error":null}"#))
        XCTAssertNil(ServerErrorText.streamedError(in: "not json \"error\""))
    }
}

// MARK: - OpenAI-compatible

final class OpenAICompatibleStreamingTests: XCTestCase {

    private var server: ScriptedHTTPServer!

    override func tearDown() {
        server?.stop()
        server = nil
        super.tearDown()
    }

    private func startServer(_ respond: @escaping @Sendable (String) -> String) throws -> OpenAICompatibleService {
        server = try ScriptedHTTPServer(respond: respond)
        try server.start()
        return OpenAICompatibleService(baseURL: server.baseURL, model: "test-model", displayName: "Scripted")
    }

    private func stream(_ service: OpenAICompatibleService) -> AsyncThrowingStream<AIStreamChunk, Error> {
        service.streamChat(messages: hello, systemPrompt: nil, modelOverride: nil, parameters: nil, tools: nil)
    }

    func testReasoningContentBecomesAThinkBlock() async throws {
        // llama.cpp and LM Studio send reasoning apart from the answer.
        let service = try startServer { _ in
            ScriptedHTTPServer.sse([
                #"{"choices":[{"delta":{"reasoning_content":"Let me "}}]}"#,
                #"{"choices":[{"delta":{"reasoning_content":"think."}}]}"#,
                #"{"choices":[{"delta":{"content":"Answer."}}]}"#
            ])
        }
        let text = try await streamedText(stream(service))
        XCTAssertEqual(text, "<think>Let me think.</think>Answer.")
        let split = text.separatingThinkBlocks
        XCTAssertEqual(split.reasoning, "Let me think.")
        XCTAssertEqual(split.answer, "Answer.")
    }

    func testReasoningFieldIsAlsoRead() async throws {
        // Ollama's OpenAI endpoint and vLLM call it `reasoning`.
        let service = try startServer { _ in
            ScriptedHTTPServer.sse([
                #"{"choices":[{"delta":{"reasoning":"hmm"}}]}"#,
                #"{"choices":[{"delta":{"content":"Yes."}}]}"#
            ])
        }
        let text = try await streamedText(stream(service))
        XCTAssertEqual(text, "<think>hmm</think>Yes.")
    }

    func testAStreamThatEndsWhileThinkingIsClosed() async throws {
        let service = try startServer { _ in
            ScriptedHTTPServer.sse([#"{"choices":[{"delta":{"reasoning_content":"still going"}}]}"#])
        }
        let text = try await streamedText(stream(service))
        XCTAssertEqual(text, "<think>still going</think>")
    }

    func testOneShotGenerationLeavesReasoningOut() async throws {
        let service = try startServer { _ in
            ScriptedHTTPServer.sse([
                #"{"choices":[{"delta":{"reasoning_content":"pondering"}}]}"#,
                #"{"choices":[{"delta":{"content":"Rust Borrow Checker Help"}}]}"#
            ])
        }
        let title = try await service.generateOnce(prompt: "title?", systemPrompt: nil, modelOverride: nil, parameters: nil, tools: nil)
        XCTAssertEqual(title, "Rust Borrow Checker Help")
    }

    func testErrorFrameMidStreamThrowsItsMessage() async throws {
        let service = try startServer { _ in
            ScriptedHTTPServer.sse([
                #"{"choices":[{"delta":{"content":"Partial"}}]}"#,
                #"{"error":{"message":"Context length exceeded"}}"#
            ])
        }
        do {
            _ = try await streamedText(stream(service))
            XCTFail("an error frame must not end the answer silently")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Context length exceeded"), error.localizedDescription)
        }
    }

    func testErrorBodyIsShownInsteadOfABareStatus() async throws {
        let service = try startServer { _ in
            ScriptedHTTPServer.json(#"{"error":{"message":"No models loaded. Please load a model."}}"#, status: 400)
        }
        do {
            _ = try await streamedText(stream(service))
            XCTFail("expected an error")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("No models loaded"), error.localizedDescription)
        }
    }

    func testUnknownModelIsReportedAsModelNotFound() async throws {
        let service = try startServer { _ in
            ScriptedHTTPServer.json(#"{"error":"model 'ghost' not found"}"#, status: 404)
        }
        do {
            _ = try await streamedText(stream(service))
            XCTFail("expected an error")
        } catch AIServiceError.modelNotFound(let detail) {
            XCTAssertTrue(detail.contains("ghost"), detail)
        } catch {
            XCTFail("expected modelNotFound, got \(error)")
        }
    }

    func testDataLinesWithoutASpaceAreRead() async throws {
        // The space after "data:" is optional in SSE, and some servers drop it.
        let body = "data:{\"choices\":[{\"delta\":{\"content\":\"tight\"}}]}\n\ndata:[DONE]\n\n"
        let service = try startServer { _ in
            "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
        }
        let text = try await streamedText(stream(service))
        XCTAssertEqual(text, "tight")
    }

    func testBaseURLAcceptsWhatPeoplePaste() {
        func root(_ text: String) -> String? { OpenAICompatibleService.baseURL(from: text)?.absoluteString }
        XCTAssertEqual(root("http://localhost:1234/v1"), "http://localhost:1234")
        XCTAssertEqual(root("http://localhost:1234/v1/"), "http://localhost:1234")
        XCTAssertEqual(root("http://localhost:1234/"), "http://localhost:1234")
        XCTAssertEqual(root("localhost:1234"), "http://localhost:1234")
        XCTAssertEqual(root("  http://127.0.0.1:8080 \n"), "http://127.0.0.1:8080")
        XCTAssertEqual(root("https://box.local:8443/v1"), "https://box.local:8443")
        XCTAssertNil(root(""))
        XCTAssertNil(root("   "))
        // http where the server is nearby, https where macOS insists on it.
        XCTAssertEqual(root("mac-studio:1234"), "http://mac-studio:1234")
        XCTAssertEqual(root("192.168.1.20:1234/v1"), "http://192.168.1.20:1234")
        XCTAssertEqual(root("api.example.com/v1"), "https://api.example.com")
    }

    func testTheReasonAServerDidNotConnectIsGiven() async throws {
        let url = try XCTUnwrap(URL(string: "http://example.com"))
        let service = await MainActor.run { OpenAICompatibleService(baseURL: url, model: "m", displayName: "Box") }
        let result = await service.probe()
        XCTAssertEqual(result, .needsHTTPS)
        func problem(_ result: OpenAICompatibleService.ProbeResult) -> String? {
            OpenAICompatibleService.problem(result, backendName: "Box", baseURL: url, sentToken: false)
        }
        XCTAssertNil(problem(.available))
        XCTAssertTrue(problem(.needsHTTPS)?.contains("https://") == true)
        XCTAssertTrue(problem(.unavailable)?.contains("http://example.com") == true)
        XCTAssertTrue(problem(.needsAuthentication)?.contains("token") == true)
    }

    func testAServerAddressEndingInV1StillConnects() async throws {
        server = try ScriptedHTTPServer { path in
            path == "/v1/models"
                ? ScriptedHTTPServer.json(#"{"data":[{"id":"m1"}]}"#)
                : ScriptedHTTPServer.json(#"{"error":"no route"}"#, status: 404)
        }
        try server.start()
        let pasted = try XCTUnwrap(URL(string: server.baseURL.absoluteString + "/v1"))
        let service = await MainActor.run { OpenAICompatibleService(baseURL: pasted, model: "m1", displayName: "LM Studio") }
        let up = await service.checkAvailability()
        XCTAssertTrue(up)
        let models = try await service.listModels()
        XCTAssertEqual(models.map(\.id), ["m1"])
    }
}

// MARK: - Ollama

final class OllamaStreamingTests: XCTestCase {

    private var server: ScriptedHTTPServer!

    override func tearDown() {
        server?.stop()
        server = nil
        super.tearDown()
    }

    /// Ollama streams newline-delimited JSON objects.
    private func startServer(lines: [String], status: Int = 200) throws -> OllamaService {
        let body = lines.joined(separator: "\n") + "\n"
        server = try ScriptedHTTPServer { _ in ScriptedHTTPServer.json(body, status: status) }
        try server.start()
        return OllamaService(baseURL: server.baseURL, model: "test-model")
    }

    private func stream(_ service: OllamaService) -> AsyncThrowingStream<AIStreamChunk, Error> {
        service.streamChat(messages: hello, systemPrompt: nil, modelOverride: nil, parameters: nil, tools: nil)
    }

    func testPlainAnswerStreams() async throws {
        let service = try startServer(lines: [
            #"{"message":{"role":"assistant","content":"Hel"},"done":false}"#,
            #"{"message":{"role":"assistant","content":"lo"},"done":false}"#,
            #"{"message":{"role":"assistant","content":""},"done":true,"eval_count":2}"#
        ])
        let text = try await streamedText(stream(service))
        XCTAssertEqual(text, "Hello")
    }

    func testWarmingUpLoadsTheModelWithoutAskingItAnything() async throws {
        let service = try startServer(lines: [#"{"done":true,"done_reason":"load"}"#])
        await service.warmUp(model: nil, contextLength: 8192)
        await service.warmUp(model: "gpt-oss:120b-cloud", contextLength: 8192)
        XCTAssertEqual(server.receivedBodies.count, 1, "a cloud model has nothing to load")
        let sent = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(server.receivedBodies[0].utf8)) as? [String: Any])
        XCTAssertEqual(sent["model"] as? String, "test-model")
        XCTAssertNil(sent["prompt"])
        XCTAssertNotNil(sent["keep_alive"])
        XCTAssertEqual((sent["options"] as? [String: Any])?["num_ctx"] as? Int, 8192)
        let isLoaded = await service.waitUntilLoaded(model: nil, contextLength: 8192)
        XCTAssertTrue(isLoaded)
        let isCloudLoaded = await service.waitUntilLoaded(model: "gpt-oss:120b-cloud", contextLength: 8192)
        XCTAssertFalse(isCloudLoaded, "nothing to tell about it")
    }

    func testWhatAnAnswerWaitsForIsSaidInWords() {
        XCTAssertEqual(FirstWordWait.Stage.loading.text(model: "google/gemma-3-12b", seconds: 12), "Loading gemma-3-12b… 12 s")
        XCTAssertEqual(FirstWordWait.Stage.waiting.text(model: nil, seconds: 75), "Waiting for the model… 1 min 15 s")
        XCTAssertEqual(FirstWordWait.Stage.reading.text(model: "qwen3.5:9b", seconds: 4), "Reading your message… 4 s")
    }

    func testOnlyAModelLMStudioHasntLoadedIsAskedForAWord() async throws {
        server = try ScriptedHTTPServer(handler: { path, _, _ in
            switch path {
            case "/api/v0/models":
                return ScriptedHTTPServer.json(#"{"data":[{"id":"idle","type":"llm","state":"not-loaded"},{"id":"ready","type":"llm","state":"loaded"}]}"#)
            case "/v1/chat/completions":
                return ScriptedHTTPServer.json(#"{"choices":[]}"#)
            default:
                return ScriptedHTTPServer.json(#"{"error":"no route"}"#, status: 404)
            }
        })
        try server.start()
        let url = server.baseURL
        let service = await MainActor.run { OpenAICompatibleService(baseURL: url, model: "ready", displayName: "LM Studio") }
        await service.warmUp(model: nil, contextLength: nil)
        XCTAssertFalse(server.receivedBodies.contains { $0.contains("max_tokens") }, "it's in memory already")
        await service.warmUp(model: "idle", contextLength: nil)
        let asked = server.receivedBodies.filter { $0.contains("max_tokens") }
        XCTAssertEqual(asked.count, 1)
        XCTAssertTrue(asked.first?.contains("idle") == true)
        let isReady = await service.waitUntilLoaded(model: nil, contextLength: nil)
        XCTAssertTrue(isReady)
        let isUnknownReady = await service.waitUntilLoaded(model: "elsewhere", contextLength: nil)
        XCTAssertFalse(isUnknownReady)
    }

    func testAModelThatCantUseToolsAnswersWithoutThem() async throws {
        server = try ScriptedHTTPServer(handler: { _, _, body in
            body.contains("\"tools\"")
                ? ScriptedHTTPServer.json(#"{"error":"registry.ollama.ai/library/gemma3:4b does not support tools"}"#, status: 400)
                : ScriptedHTTPServer.json(#"{"message":{"role":"assistant","content":"Hello"},"done":true}"#)
        })
        try server.start()
        let url = server.baseURL
        let service = await MainActor.run { OllamaService(baseURL: url, model: "gemma3:4b") }
        let tool = AITool(id: "search", name: "search", description: "Searches", inputSchema: AnyCodable(["type": "object"]))
        for _ in 0..<2 {
            var text = ""
            for try await chunk in service.streamChat(
                messages: [ChatMessage(role: .user, content: "hi")],
                systemPrompt: nil, modelOverride: nil, parameters: nil, tools: [tool]
            ) {
                if case .text(let piece) = chunk { text += piece }
            }
            XCTAssertEqual(text, "Hello")
        }
        XCTAssertEqual(server.receivedBodies.count, 3, "the second message isn't refused first")
    }

    func testNamingAChatDoesntWaitForAThinkingModelToThink() async throws {
        server = try ScriptedHTTPServer(handler: { path, _, body in
            if path == "/api/show" { return ScriptedHTTPServer.json(#"{"capabilities":["completion","thinking"]}"#) }
            if body.contains("picky"), body.contains("\"think\"") {
                return ScriptedHTTPServer.json(#"{"error":"think value false is not supported"}"#, status: 400)
            }
            return ScriptedHTTPServer.json(#"{"message":{"role":"assistant","content":"Trip"},"done":true}"#)
        })
        try server.start()
        let url = server.baseURL
        let service = await MainActor.run { OllamaService(baseURL: url, model: "qwen3:8b") }
        _ = await service.capabilities(of: ["qwen3:8b", "picky:1b"].map { OllamaModel(name: $0, size: nil, digest: nil) })

        let title = try await service.generateOnce(prompt: "Title?", systemPrompt: nil, modelOverride: nil, parameters: nil, tools: nil)
        XCTAssertEqual(title, "Trip")
        XCTAssertTrue(server.receivedBodies.last?.contains(#""think":false"#) ?? false)

        // Left to think, it's told how long only where it can be told.
        for try await _ in service.streamChat(
            messages: [ChatMessage(role: .user, content: "hi")], systemPrompt: nil, modelOverride: nil,
            parameters: AIParameters(thinksBriefly: true), tools: nil
        ) {}
        XCTAssertFalse(server.receivedBodies.last?.contains(#""think""#) ?? true)

        // By its short name too.
        _ = await service.capabilities(of: [OllamaModel(name: "glimmer:latest", size: nil, digest: nil)])
        _ = try await service.generateOnce(prompt: "Title?", systemPrompt: nil, modelOverride: "glimmer", parameters: nil, tools: nil)
        XCTAssertTrue(server.receivedBodies.last?.contains(#""think":false"#) ?? false)

        // One that won't have it is asked again without.
        let other = try await service.generateOnce(prompt: "Title?", systemPrompt: nil, modelOverride: "picky:1b", parameters: nil, tools: nil)
        XCTAssertEqual(other, "Trip")

        // A chat's answer is left to think.
        for try await _ in service.streamChat(
            messages: [ChatMessage(role: .user, content: "hi")], systemPrompt: nil, modelOverride: nil, parameters: nil, tools: nil
        ) {}
        XCTAssertFalse(server.receivedBodies.last?.contains("think") ?? true)

        // Unless it was asked not to.
        for try await _ in service.streamChat(
            messages: [ChatMessage(role: .user, content: "hi")], systemPrompt: nil, modelOverride: nil,
            parameters: AIParameters(thinksFirst: false), tools: nil
        ) {}
        XCTAssertTrue(server.receivedBodies.last?.contains(#""think":false"#) ?? false)
    }

    /// Glimmer lists how long it can think, with no way not to.
    func testAModelThatAlwaysThinksIsToldToDoItBriefly() async throws {
        server = try ScriptedHTTPServer(handler: { path, _, _ in
            path == "/api/show"
                ? ScriptedHTTPServer.json(#"{"capabilities":["completion","thinking"],"thinking":{"values":["low","medium","high"],"default":"high"}}"#)
                : ScriptedHTTPServer.json(#"{"message":{"role":"assistant","content":"Hi"},"done":true}"#)
        })
        try server.start()
        let url = server.baseURL
        let service = await MainActor.run { OllamaService(baseURL: url, model: "glimmer") }
        _ = await service.capabilities(of: [OllamaModel(name: "glimmer:latest", size: nil, digest: nil)])
        let canBeBrief = await service.thinksBriefly("glimmer")
        XCTAssertTrue(canBeBrief)
        for (parameters, sent) in [(AIParameters(thinksFirst: false), true), (AIParameters(thinksBriefly: true), true), (AIParameters(), false)] {
            for try await _ in service.streamChat(
                messages: [ChatMessage(role: .user, content: "hi")], systemPrompt: nil, modelOverride: nil, parameters: parameters, tools: nil
            ) {}
            XCTAssertEqual(server.receivedBodies.last?.contains(#""think":"low""#), sent)
        }
    }

    func testAToolsResultNamesTheTool() async throws {
        server = try ScriptedHTTPServer(handler: { _, _, _ in
            ScriptedHTTPServer.json(#"{"message":{"role":"assistant","content":"Hello"},"done":true}"#)
        })
        try server.start()
        var call = ChatMessage(role: .assistant, content: "")
        call.toolCalls = [AIToolCall(id: "1", name: "weather", arguments: "{}")]
        var result = ChatMessage(role: .tool, content: "Sunny")
        result.toolCallID = "1"
        let url = server.baseURL
        let plain = await MainActor.run { OllamaService(baseURL: url, model: "m") }
        for try await _ in plain.streamChat(
            messages: [ChatMessage(role: .user, content: "hi"), call, result],
            systemPrompt: nil, modelOverride: nil, parameters: nil, tools: nil
        ) {}
        XCTAssertTrue(server.receivedBodies.last?.contains(#""tool_name":"weather""#) ?? false)
    }

    func testWhatWasThoughtBeforeAToolCallGoesBackAsThinking() async throws {
        server = try ScriptedHTTPServer(handler: { _, _, _ in
            ScriptedHTTPServer.json(#"{"message":{"role":"assistant","content":"","thinking":"Look it up."},"done":true}"#)
        })
        try server.start()
        let url = server.baseURL
        let service = await MainActor.run { OllamaService(baseURL: url, model: "m") }
        var call = ChatMessage(role: .assistant, content: "<think>Look it up.</think>")
        call.toolCalls = [AIToolCall(id: "1", name: "weather", arguments: "{}")]
        for messages in [hello, hello + [call]] {
            for try await _ in service.streamChat(
                messages: messages, systemPrompt: nil, modelOverride: nil, parameters: nil, tools: nil
            ) {}
        }
        let body = try XCTUnwrap(server.receivedBodies.last)
        XCTAssertTrue(body.contains(#""thinking":"Look it up.""#), body)
        XCTAssertFalse(body.contains("<think>") || body.contains("u003c"), body)
    }

    func testWhatAModelCanDoIsAskedOnce() async throws {
        server = try ScriptedHTTPServer(handler: { path, _, body in
            guard path == "/api/show" else {
                return ScriptedHTTPServer.json(#"{"message":{"role":"assistant","content":"Hello"},"done":true}"#)
            }
            if body.contains("old") { return ScriptedHTTPServer.json(#"{"license":"MIT"}"#) }
            return body.contains("nomic")
                ? ScriptedHTTPServer.json(#"{"capabilities":["embedding"]}"#)
                : ScriptedHTTPServer.json(#"{"capabilities":["completion","vision"]}"#)
        })
        try server.start()
        let url = server.baseURL
        let service = await MainActor.run { OllamaService(baseURL: url, model: "gemma3:4b") }
        let models = ["gemma3:4b", "nomic-embed-text:latest", "old:7b"].map { OllamaModel(name: $0, size: nil, digest: "d-\($0)") }
        let known = await service.capabilities(of: models)
        XCTAssertEqual(known, ["gemma3:4b": ["completion", "vision"], "nomic-embed-text:latest": ["embedding"]])
        _ = await service.capabilities(of: Array(models.prefix(2)))
        XCTAssertEqual(server.receivedBodies.count, 3)

        // And its first message isn't sent with tools only to be refused.
        let offered = await service.offersTools(to: nil)
        XCTAssertFalse(offered)
    }

    /// Ollama cuts a context down to what the model was made for; asking for
    /// more, LocalMind counted on room that wasn't there.
    func testNoMoreContextIsAskedForThanTheModelHas() async throws {
        server = try ScriptedHTTPServer(handler: { path, _, body in
            guard path == "/api/show" else {
                return ScriptedHTTPServer.json(#"{"message":{"role":"assistant","content":"Hello"},"done":true}"#)
            }
            return body.contains("gemma2")
                ? ScriptedHTTPServer.json(#"{"capabilities":["completion"],"model_info":{"general.architecture":"gemma2","gemma2.context_length":8192,"gemma2.rope.freq_base":10000.5,"tokenizer.ggml.tokens":null}}"#)
                : ScriptedHTTPServer.json(#"{"capabilities":["completion"]}"#)
        })
        try server.start()
        let url = server.baseURL
        let service = await MainActor.run { OllamaService(baseURL: url, model: "gemma2:9b") }
        _ = await service.capabilities(of: ["gemma2:9b", "other:7b"].map { OllamaModel(name: $0, size: nil, digest: "d-\($0)") })
        let limits = await service.contextLimits()
        XCTAssertEqual(limits, ["gemma2:9b": 8192])

        for (model, asked, sent) in [(nil, 32768, 8192), (nil, 4096, 4096), ("other:7b", 32768, 32768)] as [(String?, Int, Int)] {
            for try await _ in service.streamChat(
                messages: [ChatMessage(role: .user, content: "hi")], systemPrompt: nil, modelOverride: model,
                parameters: AIParameters(contextLength: asked), tools: nil
            ) {}
            XCTAssertTrue(server.receivedBodies.last?.contains("\"num_ctx\":\(sent)") ?? false, server.receivedBodies.last ?? "")
        }
    }

    /// Current Ollama lists what each model can do, and cloud models with it.
    func testTheModelListItselfSaysWhatModelsCanDo() async throws {
        server = try ScriptedHTTPServer(handler: { path, _, _ in
            switch path {
            case "/api/tags":
                return ScriptedHTTPServer.json(#"""
                {"models":[
                  {"name":"gpt-oss:120b-cloud","size":384,"digest":"c","remote_host":"https://ollama.com:443","remote_model":"gpt-oss:120b","capabilities":["completion","thinking"]},
                  {"name":"my-copy","size":384,"digest":"c2","remote_host":"https://ollama.com:443"},
                  {"name":"qwen3:8b","size":5225376047,"digest":"q","capabilities":["completion","tools","thinking"]}
                ]}
                """#)
            case "/api/show": return ScriptedHTTPServer.json(#"{"model_info":{"qwen3.context_length":40960}}"#)
            default: return ScriptedHTTPServer.json(#"{"message":{"role":"assistant","content":"Trip"},"done":true}"#)
            }
        })
        try server.start()
        let url = server.baseURL
        let service = await MainActor.run { OllamaService(baseURL: url, model: "qwen3:8b") }
        let models = try await service.listModels()
        XCTAssertEqual(models.map(\.runsInCloud), [true, true, false])
        XCTAssertEqual(models.map(\.formattedSize), ["in the cloud", "in the cloud", "5.2 GB"])

        _ = await service.capabilities(of: models)
        _ = await service.capabilities(of: models)
        let asked = server.receivedBodies.filter { $0.contains("qwen3:8b") || $0.contains("cloud") || $0.contains("my-copy") }
        XCTAssertEqual(asked.count, 1, "only the local model, once")
        let limits = await service.contextLimits()
        XCTAssertEqual(limits, ["qwen3:8b": 40960])

        _ = try await service.generateOnce(prompt: "Title?", systemPrompt: nil, modelOverride: nil, parameters: nil, tools: nil)
        XCTAssertTrue(server.receivedBodies.last?.contains(#""think":false"#) ?? false, "known to think from the list")
    }

    func testCloudModelsAreToldByNameAndNeverPickedUnasked() {
        for name in ["gpt-oss:120b-cloud", "kimi-k2:cloud", "someone/model:7b-Cloud"] {
            XCTAssertTrue(OllamaModel.isCloudName(name), name)
        }
        for name in ["qwen3:8b", "cloud", "cloud-writer:7b", "cloud/llama3:8b", "mycloud"] {
            XCTAssertFalse(OllamaModel.isCloudName(name), name)
        }
        let installed = ["gpt-oss:120b-cloud", "llama3.2:3b"]
        XCTAssertEqual(AIServiceManager.reconciledModel(selected: "gone", installed: installed), "llama3.2:3b")
        XCTAssertEqual(AIServiceManager.reconciledModel(selected: "gpt-oss:120b-cloud", installed: installed), "gpt-oss:120b-cloud", "chosen")
        XCTAssertNil(AIServiceManager.reconciledModel(selected: "gone", installed: ["gpt-oss:120b-cloud"]))
        XCTAssertNil(AIServiceManager.reconciledModel(selected: "gone", installed: ["my-copy"], local: []))
    }

    func testOnlyARefusalOfToolsAltogetherCounts() {
        XCTAssertTrue(ServerErrorText.refusesTools(#"{"error":"phi3 does not support tools"}"#))
        XCTAssertTrue(ServerErrorText.refusesTools(#"{"error":{"message":"tools param requires --jinja flag"}}"#))
        XCTAssertFalse(ServerErrorText.refusesTools(#"{"error":"Invalid schema for tool 'search'"}"#))
        XCTAssertFalse(ServerErrorText.refusesTools(#"{"error":"context length exceeded"}"#))
        XCTAssertFalse(ServerErrorText.refusesTools(""))
    }

    func testThinkingFieldBecomesAThinkBlock() async throws {
        let service = try startServer(lines: [
            #"{"message":{"role":"assistant","content":"","thinking":"Weighing "},"done":false}"#,
            #"{"message":{"role":"assistant","content":"","thinking":"it up."},"done":false}"#,
            #"{"message":{"role":"assistant","content":"Done."},"done":false}"#,
            #"{"message":{"role":"assistant","content":""},"done":true}"#
        ])
        let text = try await streamedText(stream(service))
        XCTAssertEqual(text, "<think>Weighing it up.</think>Done.")
        XCTAssertEqual(text.separatingThinkBlocks.answer, "Done.")
    }

    func testErrorLineMidStreamThrows() async throws {
        let service = try startServer(lines: [
            #"{"message":{"role":"assistant","content":"Start"},"done":false}"#,
            #"{"error":"llama runner process has terminated"}"#
        ])
        do {
            _ = try await streamedText(stream(service))
            XCTFail("an error line must not end the answer silently")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("runner process"), error.localizedDescription)
        }
    }

    func testOneShotGenerationLeavesInlineReasoningOut() async throws {
        let service = try startServer(lines: [
            #"{"message":{"role":"assistant","content":"<think>\nOkay, a title.\n</think>\n\n"},"done":false}"#,
            #"{"message":{"role":"assistant","content":"Sourdough Starter Tips"},"done":false}"#,
            #"{"message":{"role":"assistant","content":""},"done":true}"#
        ])
        let title = try await service.generateOnce(prompt: "title?", systemPrompt: nil, modelOverride: nil, parameters: nil, tools: nil)
        XCTAssertEqual(title, "Sourdough Starter Tips")
    }
}

// MARK: - Model capabilities

final class VisionModelHeuristicTests: XCTestCase {

    func testKnownVisionFamiliesAreRecognised() {
        for model in ["llava:13b", "llama3.2-vision:11b", "gemma3:12b", "qwen2.5vl:7b", "minicpm-v:8b",
                      "moondream:latest", "Qwen2.5-VL-7B-Instruct", "qwen3-vl:8b", "granite3.2-vision",
                      "qwen3.5:9b", "gemma4:12b"] {
            XCTAssertTrue(AIServiceManager.modelLikelySupportsImages(model), model)
        }
    }

    func testTextOnlyModelsAreNot() {
        for model in ["qwen3:8b", "llama3.1:8b", "deepseek-r1:14b", "mistral:7b", "phi4"] {
            XCTAssertFalse(AIServiceManager.modelLikelySupportsImages(model), model)
        }
    }
}

// MARK: - Model downloads

extension OllamaStreamingTests {

    private func drain(_ stream: AsyncThrowingStream<OllamaPullProgress, Error>) async throws -> [OllamaPullProgress] {
        var progress: [OllamaPullProgress] = []
        for try await step in stream { progress.append(step) }
        return progress
    }

    func testCompletedPullFinishes() async throws {
        let service = try startServer(lines: [
            #"{"status":"pulling manifest"}"#,
            #"{"status":"pulling abc","total":100,"completed":50}"#,
            #"{"status":"success"}"#
        ])
        let progress = try await drain(service.pullModel("tiny"))
        XCTAssertEqual(progress.last?.status, "success")
    }

    func testPullThatBreaksOffIsAnError() async throws {
        let service = try startServer(lines: [
            #"{"status":"pulling manifest"}"#,
            #"{"status":"pulling abc","total":100,"completed":50}"#
        ])
        do {
            _ = try await drain(service.pullModel("tiny"))
            XCTFail("a download that never reported success must not look finished")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("stopped before it finished"), "\(error)")
        }
    }

    func testPullReportsTheServersReason() async throws {
        let service = try startServer(
            lines: [#"{"error":"pull model manifest: file does not exist"}"#],
            status: 500
        )
        do {
            _ = try await drain(service.pullModel("no-such-model"))
            XCTFail("expected an error")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("file does not exist"), "\(error)")
        }
    }

    func testStreamedPullErrorIsReported() async throws {
        let service = try startServer(lines: [
            #"{"status":"pulling manifest"}"#,
            #"{"error":"max retries exceeded"}"#
        ])
        do {
            _ = try await drain(service.pullModel("tiny"))
            XCTFail("expected an error")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("max retries exceeded"), "\(error)")
        }
    }
}
