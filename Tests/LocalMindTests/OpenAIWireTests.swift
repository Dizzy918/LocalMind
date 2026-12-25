//
//  OpenAIWireTests.swift
//  LocalMindTests
//
//  Drives OpenAICompatibleService against a real HTTP server running inside the
//  test process.
//
//  There's no LM Studio or llama.cpp to point at in CI, so this backend had no
//  coverage of the parts that only exist on the wire: URLSession streaming, SSE
//  framing, tool-call reassembly across chunks, usage parsing, and error
//  handling. A scripted local server exercises all of it deterministically —
//  including the malformed and hostile responses a real server occasionally
//  produces, which are awkward to provoke on demand from a live one.
//

import Foundation
import Network
import XCTest
@testable import LocalMind

/// A minimal HTTP/1.1 server that replays a canned response. Enough for
/// `POST /v1/chat/completions` and `GET /v1/models`.
final class ScriptedHTTPServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "scripted-http")
    /// Raw HTTP response bytes, chosen from the request's path, header
    /// block and body.
    private let respond: @Sendable (_ path: String, _ headers: String, _ body: String) -> String
    private(set) var port: UInt16 = 0
    /// Bodies the server received, for asserting what the client actually sent.
    private let lock = NSLock()
    private var _receivedBodies: [String] = []
    var receivedBodies: [String] {
        lock.lock(); defer { lock.unlock() }
        return _receivedBodies
    }
    /// Header blocks of every request, for asserting what the client sent.
    private var _receivedHeaders: [String] = []
    var receivedHeaders: [String] {
        lock.lock(); defer { lock.unlock() }
        return _receivedHeaders
    }

    /// A server that answers by request path alone.
    convenience init(respond: @escaping @Sendable (String) -> String) throws {
        try self.init(handler: { path, _, _ in respond(path) })
    }

    /// A server that answers from the whole request, for protocols that put
    /// what matters in headers and bodies.
    init(handler: @escaping @Sendable (_ path: String, _ headers: String, _ body: String) -> String) throws {
        self.respond = handler
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        listener = try NWListener(using: parameters, on: .any)
    }

    func start() throws {
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { [weak self] state in
            if case .ready = state {
                self?.port = self?.listener.port?.rawValue ?? 0
                ready.signal()
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.handle(connection)
        }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success else {
            throw NSError(domain: "ScriptedHTTPServer", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "listener never became ready"])
        }
    }

    func stop() { listener.cancel() }

    var baseURL: URL { URL(string: "http://127.0.0.1:\(port)")! }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(connection, buffer: Data())
    }

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, _ in
            guard let self else { return }
            var accumulated = buffer
            if let data { accumulated.append(data) }

            guard let text = String(data: accumulated, encoding: .utf8) else {
                if isComplete { connection.cancel() }
                return
            }

            // Wait for the full request: headers, then Content-Length bytes.
            guard let headerEnd = text.range(of: "\r\n\r\n") else {
                self.receive(connection, buffer: accumulated)
                return
            }
            let headers = String(text[..<headerEnd.lowerBound])
            let body = String(text[headerEnd.upperBound...])
            let expected = Self.contentLength(in: headers)
            if body.utf8.count < expected {
                self.receive(connection, buffer: accumulated)
                return
            }

            self.lock.lock()
            self._receivedHeaders.append(headers)
            if !body.isEmpty { self._receivedBodies.append(body) }
            self.lock.unlock()

            let path = headers.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
            let response = self.respond(path, headers, body)
            connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in
                connection.cancel()
            })
        }
    }

    private static func contentLength(in headers: String) -> Int {
        for line in headers.split(separator: "\r\n") where line.lowercased().hasPrefix("content-length:") {
            return Int(line.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) ?? 0
        }
        return 0
    }

    /// Wraps SSE `data:` frames in a complete chunked-free HTTP response.
    static func sse(_ frames: [String], ended: Bool = true) -> String {
        let body = frames.map { "data: \($0)\n\n" }.joined() + (ended ? "data: [DONE]\n\n" : "")
        return """
        HTTP/1.1 200 OK\r
        Content-Type: text/event-stream\r
        Content-Length: \(body.utf8.count)\r
        Connection: close\r
        \r
        \(body)
        """
    }

    static func json(_ body: String, status: Int = 200) -> String {
        """
        HTTP/1.1 \(status) OK\r
        Content-Type: application/json\r
        Content-Length: \(body.utf8.count)\r
        Connection: close\r
        \r
        \(body)
        """
    }
}

final class OpenAIWireTests: XCTestCase {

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

    private func collect(_ stream: AsyncThrowingStream<AIStreamChunk, Error>) async throws
        -> (text: String, calls: [AIToolCall], usage: AIUsage?) {
        var text = ""
        var calls: [AIToolCall] = []
        var usage: AIUsage?
        for try await chunk in stream {
            switch chunk {
            case .text(let piece): text += piece
            case .toolCall(let call): calls.append(call)
            case .toolCalls(let many): calls.append(contentsOf: many)
            case .usage(let value): usage = value
            case .toolRuns, .done: break
            }
        }
        return (text, calls, usage)
    }

    // MARK: - Streaming basics

    func testStreamedTextIsConcatenatedInOrder() async throws {
        let service = try startServer { _ in
            ScriptedHTTPServer.sse([
                #"{"choices":[{"delta":{"content":"Hello"}}]}"#,
                #"{"choices":[{"delta":{"content":", "}}]}"#,
                #"{"choices":[{"delta":{"content":"world"}}]}"#
            ])
        }
        let result = try await collect(service.streamChat(
            messages: [ChatMessage(role: .user, content: "hi")],
            systemPrompt: nil, modelOverride: nil, parameters: nil, tools: nil
        ))
        XCTAssertEqual(result.text, "Hello, world")
    }

    func testUsageIsReadFromAFinalChunkWithoutChoices() async throws {
        // The shape that previously failed to decode and threw the counts away.
        let service = try startServer { _ in
            ScriptedHTTPServer.sse([
                #"{"choices":[{"delta":{"content":"hi"}}]}"#,
                #"{"id":"x","usage":{"prompt_tokens":12,"completion_tokens":34}}"#
            ])
        }
        let result = try await collect(service.streamChat(
            messages: [ChatMessage(role: .user, content: "hi")],
            systemPrompt: nil, modelOverride: nil, parameters: nil, tools: nil
        ))
        XCTAssertEqual(result.text, "hi")
        XCTAssertEqual(result.usage?.promptTokens, 12)
        XCTAssertEqual(result.usage?.completionTokens, 34)
    }

    func testLengthFinishIsReportedEvenWithoutADelta() async throws {
        // Some servers close with a bare finish_reason; it used to fail to
        // decode, and the cut-off answer looked finished.
        let service = try startServer { _ in
            ScriptedHTTPServer.sse([
                #"{"choices":[{"delta":{"content":"partial"}}]}"#,
                #"{"choices":[{"index":0,"finish_reason":"length"}]}"#
            ])
        }
        let result = try await collect(service.streamChat(
            messages: [ChatMessage(role: .user, content: "hi")],
            systemPrompt: nil, modelOverride: nil, parameters: nil, tools: nil
        ))
        XCTAssertEqual(result.text, "partial")
        XCTAssertEqual(result.usage?.reachedLengthLimit, true)
    }

    // MARK: - Tool-call reassembly on the wire

    func testFragmentedToolCallIsReassembledAcrossChunks() async throws {
        // Exactly how OpenAI streams a tool call: name in the first fragment,
        // arguments dribbled out a few characters at a time.
        let service = try startServer { _ in
            ScriptedHTTPServer.sse([
                #"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_a","function":{"name":"get_weather","arguments":""}}]}}]}"#,
                #"{"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"{\"ci"}}]}}]}"#,
                #"{"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"ty\":\"Paris\"}"}}]}}]}"#
            ])
        }
        let result = try await collect(service.streamChat(
            messages: [ChatMessage(role: .user, content: "weather?")],
            systemPrompt: nil, modelOverride: nil, parameters: nil, tools: nil
        ))

        XCTAssertEqual(result.calls.count, 1, "fragments must merge into one call, not three broken ones")
        XCTAssertEqual(result.calls.first?.name, "get_weather")
        XCTAssertEqual(result.calls.first?.id, "call_a")
        XCTAssertEqual(result.calls.first?.arguments, "{\"city\":\"Paris\"}")
    }

    func testParallelToolCallsStaySeparate() async throws {
        let service = try startServer { _ in
            ScriptedHTTPServer.sse([
                #"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"a","function":{"name":"first","arguments":"{"}}]}}]}"#,
                #"{"choices":[{"delta":{"tool_calls":[{"index":1,"id":"b","function":{"name":"second","arguments":"{"}}]}}]}"#,
                #"{"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"}"}}]}}]}"#,
                #"{"choices":[{"delta":{"tool_calls":[{"index":1,"function":{"arguments":"}"}}]}}]}"#
            ])
        }
        let result = try await collect(service.streamChat(
            messages: [ChatMessage(role: .user, content: "do both")],
            systemPrompt: nil, modelOverride: nil, parameters: nil, tools: nil
        ))
        XCTAssertEqual(result.calls.map(\.name), ["first", "second"])
        XCTAssertTrue(result.calls.allSatisfy { $0.arguments == "{}" })
    }

    // MARK: - Servers that don't stream

    private static let wholeAnswer = #"""
    {"object":"chat.completion","choices":[{"index":0,"message":{"role":"assistant","content":"All at once",
    "tool_calls":[{"id":"a","type":"function","function":{"name":"first","arguments":"{}"}},
    {"type":"function","function":{"name":"second","arguments":"{}"}}]},"finish_reason":"length"}],
    "usage":{"prompt_tokens":3,"completion_tokens":4}}
    """#

    func testAnAnswerSentInOnePieceIsRead() async throws {
        let service = try startServer { _ in ScriptedHTTPServer.json(Self.wholeAnswer) }
        let result = try await collect(service.streamChat(
            messages: [ChatMessage(role: .user, content: "hi")],
            systemPrompt: nil, modelOverride: nil, parameters: nil, tools: nil
        ))
        XCTAssertEqual(result.text, "All at once")
        XCTAssertEqual(result.calls.map(\.name), ["first", "second"])
        XCTAssertEqual(result.usage?.reachedLengthLimit, true)
    }

    func testAServerThatRefusesToStreamIsAskedForTheWholeAnswer() async throws {
        server = try ScriptedHTTPServer(handler: { _, _, body in
            let asked = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any]
            return asked?["stream"] as? Bool == true
                ? ScriptedHTTPServer.json(#"{"error":{"message":"'stream' is not supported"}}"#, status: 400)
                : ScriptedHTTPServer.json(Self.wholeAnswer)
        })
        try server.start()
        let url = server.baseURL
        let service = await MainActor.run { OpenAICompatibleService(baseURL: url, model: "test-model", displayName: "Scripted") }
        let result = try await collect(service.streamChat(
            messages: [ChatMessage(role: .user, content: "hi")],
            systemPrompt: nil, modelOverride: nil, parameters: nil, tools: nil
        ))
        XCTAssertEqual(result.text, "All at once")
    }

    func testAServerWithoutToolSupportAnswersWithoutThem() async throws {
        server = try ScriptedHTTPServer(handler: { _, _, body in
            body.contains("\"tools\"") || body.contains("tool_choice")
                ? ScriptedHTTPServer.json(#"{"error":{"code":500,"message":"tools param requires --jinja flag"}}"#, status: 500)
                : ScriptedHTTPServer.sse([#"{"choices":[{"delta":{"content":"fine"}}]}"#])
        })
        try server.start()
        let url = server.baseURL
        let service = await MainActor.run { OpenAICompatibleService(baseURL: url, model: "test-model", displayName: "Scripted") }
        let tool = AITool(id: "read", name: "read", description: "Read a file", inputSchema: AnyCodable(["type": "object"]))
        let result = try await collect(service.streamChat(
            messages: [ChatMessage(role: .user, content: "hi")],
            systemPrompt: nil, modelOverride: nil, parameters: nil, tools: [tool]
        ))
        XCTAssertEqual(result.text, "fine")
    }

    func testOnlyARefusalOfStreamingItselfCounts() {
        XCTAssertTrue(OpenAICompatibleService.refusesStreaming(#"{"error":"Streaming isn't supported"}"#))
        XCTAssertFalse(OpenAICompatibleService.refusesStreaming(#"{"error":"Unknown field stream_options"}"#))
        XCTAssertFalse(OpenAICompatibleService.refusesStreaming(#"{"error":"Context length exceeded"}"#))
        XCTAssertFalse(OpenAICompatibleService.refusesStreaming(""))
    }

    // MARK: - Hostile and malformed responses

    func testMalformedFramesAreSkippedWithoutLosingGoodOnes() async throws {
        let service = try startServer { _ in
            ScriptedHTTPServer.sse([
                #"{"choices":[{"delta":{"content":"good"}}]}"#,
                "{not json at all",
                #"{"unexpected":"shape"}"#,
                #"{"choices":[{"delta":{"content":" news"}}]}"#
            ])
        }
        let result = try await collect(service.streamChat(
            messages: [ChatMessage(role: .user, content: "hi")],
            systemPrompt: nil, modelOverride: nil, parameters: nil, tools: nil
        ))
        XCTAssertEqual(result.text, "good news", "a bad frame must not abort the stream")
    }

    func testNonOKStatusThrows() async throws {
        let service = try startServer { _ in
            ScriptedHTTPServer.json(#"{"error":"model not loaded"}"#, status: 500)
        }
        do {
            _ = try await collect(service.streamChat(
                messages: [ChatMessage(role: .user, content: "hi")],
                systemPrompt: nil, modelOverride: nil, parameters: nil, tools: nil
            ))
            XCTFail("a 500 should surface as an error")
        } catch {
            XCTAssertFalse(error.localizedDescription.isEmpty)
        }
    }

    func testServerErrorTextReachesTheUser() async throws {
        let service = try startServer { _ in
            ScriptedHTTPServer.json(#"{"error":{"message":"Context length of 4096 exceeded"}}"#, status: 400)
        }
        do {
            _ = try await collect(service.streamChat(
                messages: [ChatMessage(role: .user, content: "hi")],
                systemPrompt: nil, modelOverride: nil, parameters: nil, tools: nil
            ))
            XCTFail("a 400 should surface as an error")
        } catch {
            // Was "OpenAI-compatible server returned non-200 status" — true,
            // and useless to someone deciding what to change.
            XCTAssertTrue(error.localizedDescription.contains("Context length of 4096 exceeded"),
                          "got: \(error.localizedDescription)")
        }
    }

    /// A server that crashed part way hung up, and half an answer looked whole.
    func testAnAnswerCutOffByTheServerSaysSo() async throws {
        server = try ScriptedHTTPServer(handler: { _, _, body in
            ScriptedHTTPServer.sse([#"{"choices":[{"delta":{"content":"Half"}}]}"#], ended: body.contains("whole"))
        })
        try server.start()
        let service = await OpenAICompatibleService(baseURL: server.baseURL, model: "test-model", displayName: "Scripted")
        func ask(_ text: String) async throws -> String {
            try await collect(service.streamChat(
                messages: [ChatMessage(role: .user, content: text)],
                systemPrompt: nil, modelOverride: nil, parameters: nil, tools: nil
            )).text
        }
        // Nothing to go by yet: this could be a server that never says.
        let first = try await ask("cut")
        XCTAssertEqual(first, "Half")
        let second = try await ask("whole")
        XCTAssertEqual(second, "Half")
        do {
            _ = try await ask("cut")
            XCTFail("half an answer isn't an answer")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("before the answer was finished"), error.localizedDescription)
        }
    }

    func testUsageIsRequestedSoLMStudioReportsIt() async throws {
        // LM Studio only sends a usage chunk when asked; without this every
        // tokens/sec figure for its users was an estimate.
        let service = try startServer { _ in ScriptedHTTPServer.sse([#"{"choices":[{"delta":{"content":"ok"}}]}"#]) }
        _ = try await collect(service.streamChat(
            messages: [ChatMessage(role: .user, content: "hi")],
            systemPrompt: nil, modelOverride: nil, parameters: nil, tools: nil
        ))
        let body = try XCTUnwrap(server.receivedBodies.first)
        XCTAssertTrue(body.contains("include_usage"), "got: \(body.prefix(300))")
    }

    func testStrictServerThatRejectsUsageGetsARetryWithoutIt() async throws {
        let counter = Counter()
        let service = try startServer { _ in
            // First request (with stream_options) is refused, as a strict
            // server would; everything after succeeds.
            counter.increment() == 1
                ? ScriptedHTTPServer.json(#"{"error":{"message":"Unrecognized request argument: stream_options"}}"#, status: 400)
                : ScriptedHTTPServer.sse([#"{"choices":[{"delta":{"content":"fine"}}]}"#])
        }
        let first = try await collect(service.streamChat(
            messages: [ChatMessage(role: .user, content: "hi")],
            systemPrompt: nil, modelOverride: nil, parameters: nil, tools: nil
        ))
        XCTAssertEqual(first.text, "fine", "the message must still be answered")

        _ = try await collect(service.streamChat(
            messages: [ChatMessage(role: .user, content: "again")],
            systemPrompt: nil, modelOverride: nil, parameters: nil, tools: nil
        ))
        let bodies = server.receivedBodies
        XCTAssertEqual(bodies.count, 3, "one refused request, its retry, then the next message")
        XCTAssertTrue(bodies[0].contains("stream_options"))
        XCTAssertFalse(bodies[1].contains("stream_options"), "the retry drops the field")
        XCTAssertFalse(bodies[2].contains("stream_options"), "and it isn't asked for again")
    }

    func testSeparateReasoningFieldBecomesAThinkBlock() async throws {
        // LM Studio's shape for a thinking model: reasoning_content first,
        // then the answer in content.
        let service = try startServer { _ in ScriptedHTTPServer.sse([
            #"{"choices":[{"delta":{"role":"assistant"}}]}"#,
            #"{"choices":[{"delta":{"reasoning_content":"17 times 3"}}]}"#,
            #"{"choices":[{"delta":{"reasoning_content":" is 51."}}]}"#,
            #"{"choices":[{"delta":{"content":"51"}}]}"#
        ]) }
        let result = try await collect(service.streamChat(
            messages: [ChatMessage(role: .user, content: "17*3?")],
            systemPrompt: nil, modelOverride: nil, parameters: nil, tools: nil
        ))
        XCTAssertEqual(result.text, "<think>17 times 3 is 51.</think>51",
                       "reasoning must reach the chat (it was dropped, leaving it blank while the model thought)")
        let split = result.text.separatingThinkBlocks
        XCTAssertEqual(split.reasoning, "17 times 3 is 51.")
        XCTAssertEqual(split.answer, "51")
    }

    func testReasoningBeforeAToolCallIsClosed() async throws {
        let service = try startServer { _ in ScriptedHTTPServer.sse([
            #"{"choices":[{"delta":{"reasoning":"I should look it up."}}]}"#,
            #"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c1","type":"function","function":{"name":"lookup","arguments":"{}"}}]}}]}"#
        ]) }
        let result = try await collect(service.streamChat(
            messages: [ChatMessage(role: .user, content: "go")],
            systemPrompt: nil, modelOverride: nil, parameters: nil, tools: nil
        ))
        XCTAssertEqual(result.text, "<think>I should look it up.</think>")
        XCTAssertEqual(result.calls.map(\.name), ["lookup"])
    }

    func testReasoningGoesBackInTheFieldItCameIn() async throws {
        for field in ["reasoning", "reasoning_content"] {
            let service = try startServer { _ in ScriptedHTTPServer.sse([
                #"{"choices":[{"delta":{"\#(field)":"I should look it up."}}]}"#
            ]) }
            var call = ChatMessage(role: .assistant, content: "<think>I should look it up.</think>One moment.")
            call.toolCalls = [AIToolCall(id: "c1", name: "lookup", arguments: "{}")]
            let question = ChatMessage(role: .user, content: "go")
            for messages in [[question], [question, call]] {
                _ = try await collect(service.streamChat(
                    messages: messages, systemPrompt: nil, modelOverride: nil, parameters: nil, tools: nil
                ))
            }
            let body = try XCTUnwrap(server.receivedBodies.last)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any])
            let sent = try XCTUnwrap((object["messages"] as? [[String: Any]])?.last)
            XCTAssertEqual(sent[field] as? String, "I should look it up.")
            XCTAssertEqual(sent["content"] as? String, "One moment.")
            server.stop()
        }
    }

    /// OpenAI's own newer models, which refused every message.
    func testASettingTheModelRefusesIsLeftOut() async throws {
        server = try ScriptedHTTPServer(handler: { _, _, body in
            for (field, code) in [("max_tokens", "unsupported_parameter"), ("temperature", "unsupported_value")] where body.contains("\"\(field)\"") {
                return ScriptedHTTPServer.json(
                    #"{"error":{"message":"'\#(field)' is not supported with this model.","type":"invalid_request_error","param":"\#(field)","code":"\#(code)"}}"#,
                    status: 400
                )
            }
            return ScriptedHTTPServer.sse([#"{"choices":[{"delta":{"content":"Hello"}}]}"#])
        })
        try server.start()
        let service = await OpenAICompatibleService(baseURL: server.baseURL, model: "m")
        for expected in [4, 5] {
            let result = try await collect(service.streamChat(
                messages: [ChatMessage(role: .user, content: "hi")], systemPrompt: nil, modelOverride: nil,
                parameters: AIParameters(temperature: 0.7, topP: nil, maxTokens: 200, contextLength: nil), tools: nil
            ))
            XCTAssertEqual(result.text, "Hello")
            XCTAssertEqual(server.receivedBodies.count, expected, "the second message isn't refused first")
        }
        let last = try XCTUnwrap(server.receivedBodies.last)
        XCTAssertTrue(last.contains(#""max_completion_tokens":200"#), last)

        XCTAssertNil(OpenAICompatibleService.refusedField(in: #"{"error":{"param":"messages","code":"unsupported_value"}}"#))
        XCTAssertNil(OpenAICompatibleService.refusedField(in: #"{"error":{"param":"temperature","code":"decimal_above_max_value","message":"Expected at most 2"}}"#))
        XCTAssertNil(OpenAICompatibleService.refusedField(in: "nope"))
    }

    func testOneShotGenerationReturnsTheAnswerOnly() async throws {
        // Titles are taken from the first line of a one-shot reply; with the
        // reasoning included that line was "<think>".
        let service = try startServer { _ in ScriptedHTTPServer.sse([
            #"{"choices":[{"delta":{"reasoning_content":"The user asks about sorting."}}]}"#,
            #"{"choices":[{"delta":{"content":"Python Sorting Help"}}]}"#
        ]) }
        let reply = try await service.generateOnce(
            prompt: "title?", systemPrompt: nil, modelOverride: nil, parameters: nil, tools: nil
        )
        XCTAssertEqual(reply, "Python Sorting Help")
    }

    /// Naming a chat took a thinking model as long as an answer. llama.cpp
    /// and vLLM can be told not to; others may refuse the field.
    func testOneShotAnswersSkipTheThinkingWhereTheServerCan() async throws {
        for (owner, skips) in [("llamacpp", true), ("vllm", true), ("someone", false)] {
            let server = try ScriptedHTTPServer { path in
                path == "/v1/models"
                    ? ScriptedHTTPServer.json(#"{"data":[{"id":"m","owned_by":"\#(owner)"}]}"#)
                    : ScriptedHTTPServer.sse([#"{"choices":[{"delta":{"content":"Title"}}]}"#])
            }
            try server.start()
            defer { server.stop() }
            let service = await OpenAICompatibleService(baseURL: server.baseURL, model: "m")
            _ = try await service.listModels()
            _ = try await service.generateOnce(prompt: "title?", systemPrompt: nil, modelOverride: nil, parameters: nil, tools: nil)
            _ = try await collect(service.streamChat(
                messages: [ChatMessage(role: .user, content: "hi")],
                systemPrompt: nil, modelOverride: nil, parameters: nil, tools: nil
            ))
            let bodies = server.receivedBodies
            XCTAssertEqual(bodies.count, 2)
            XCTAssertEqual(bodies.first?.contains("enable_thinking"), skips, owner)
            XCTAssertEqual(bodies.last?.contains("enable_thinking"), false, "an answer in a chat thinks as usual")
        }
    }

    /// LM Studio says which models think and can be told not to. One that
    /// refuses after all is asked again without.
    func testLMStudioIsToldNotToThinkWhereItsModelCanDoWithout() async throws {
        func model(_ key: String, _ options: String, _ standard: String) -> String {
            #"{"key":"\#(key)","type":"llm","capabilities":{"reasoning":{"allowed_options":[\#(options)],"default":"\#(standard)"}}}"#
        }
        let models = [model("gemma", #""off","on""#, "on"), model("r1", #""on""#, "on"), model("plain", #""off","on""#, "off"), model("picky", #""off","on""#, "on"),
                      model("levels", #""off","low","high""#, "high")]
        server = try ScriptedHTTPServer(handler: { path, _, body in
            if path == "/api/v1/models" { return ScriptedHTTPServer.json(#"{"models":[\#(models.joined(separator: ","))]}"#) }
            if body.contains("picky"), body.contains("reasoning_effort") {
                return ScriptedHTTPServer.json(#"{"error":"Invalid reasoning effort"}"#, status: 400)
            }
            return ScriptedHTTPServer.sse([#"{"choices":[{"delta":{"content":"Hi"}}]}"#])
        })
        try server.start()
        let service = await OpenAICompatibleService(baseURL: server.baseURL, model: "gemma")
        _ = await service.nativeModelListing()
        func body(_ model: String, thinksFirst: Bool?) async throws -> String {
            let text = try await collect(service.streamChat(
                messages: [ChatMessage(role: .user, content: "hi")], systemPrompt: nil, modelOverride: model,
                parameters: AIParameters(thinksFirst: thinksFirst), tools: nil
            )).text
            XCTAssertEqual(text, "Hi", model)
            return server.receivedBodies.last ?? ""
        }
        // One with more to choose from can think briefly.
        for (model, isTold) in [("levels", true), ("gemma", false)] {
            _ = try await collect(service.streamChat(
                messages: [ChatMessage(role: .user, content: "hi")], systemPrompt: nil, modelOverride: model,
                parameters: AIParameters(thinksBriefly: true), tools: nil
            ))
            XCTAssertEqual(server.receivedBodies.last?.contains(#""reasoning_effort":"low""#), isTold, model)
        }
        let told = try await body("gemma", thinksFirst: false)
        XCTAssertTrue(told.contains(#""reasoning_effort":"none""#), told)
        for (model, thinksFirst) in [("gemma", nil), ("r1", false), ("plain", false), ("picky", false)] as [(String, Bool?)] {
            let left = try await body(model, thinksFirst: thinksFirst)
            XCTAssertFalse(left.contains("reasoning_effort"), left)
        }
    }

    func testEmptyStreamCompletesInsteadOfHanging() async throws {
        let service = try startServer { _ in ScriptedHTTPServer.sse([]) }
        let result = try await collect(service.streamChat(
            messages: [ChatMessage(role: .user, content: "hi")],
            systemPrompt: nil, modelOverride: nil, parameters: nil, tools: nil
        ))
        XCTAssertEqual(result.text, "")
        XCTAssertTrue(result.calls.isEmpty)
    }

    func testToolCallWithNoNameIsDropped() async throws {
        let service = try startServer { _ in
            ScriptedHTTPServer.sse([
                #"{"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"{}"}}]}}]}"#
            ])
        }
        let result = try await collect(service.streamChat(
            messages: [ChatMessage(role: .user, content: "hi")],
            systemPrompt: nil, modelOverride: nil, parameters: nil, tools: nil
        ))
        XCTAssertTrue(result.calls.isEmpty, "a nameless call can't be executed and must not be emitted")
    }

    // MARK: - What we send

    func testToolSchemaAndToolMessagesReachTheServerIntact() async throws {
        let service = try startServer { _ in
            ScriptedHTTPServer.sse([#"{"choices":[{"delta":{"content":"ok"}}]}"#])
        }
        let schema = try JSONDecoder().decode(AnyCodable.self, from: Data(
            #"{"type":"object","properties":{"path":{"type":"string"}},"required":["path"]}"#.utf8
        ))
        var assistantTurn = ChatMessage(role: .assistant, content: "")
        assistantTurn.toolCalls = [AIToolCall(id: "call_1", name: "read", arguments: "{\"path\":\"/tmp\"}")]
        var toolTurn = ChatMessage(role: .tool, content: "file contents")
        toolTurn.toolCallID = "call_1"

        _ = try await collect(service.streamChat(
            messages: [ChatMessage(role: .user, content: "read it"), assistantTurn, toolTurn],
            systemPrompt: "sys",
            modelOverride: nil,
            parameters: AIParameters(temperature: 0.4),
            tools: [AITool(id: "read", name: "read", description: "Read a file", inputSchema: schema)]
        ))

        let body = try XCTUnwrap(server.receivedBodies.first)
        let json = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any]
        )

        // The schema survived unwrapping and is a real nested object, not a
        // string or a mangled wrapper.
        let tools = try XCTUnwrap(json["tools"] as? [[String: Any]])
        let parameters = try XCTUnwrap((tools[0]["function"] as? [String: Any])?["parameters"] as? [String: Any])
        XCTAssertEqual(parameters["type"] as? String, "object")
        XCTAssertNotNil(parameters["properties"])

        // Tool correlation fields are present so the server can match result
        // to call.
        let messages = try XCTUnwrap(json["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.first?["role"] as? String, "system")
        let toolMessage = try XCTUnwrap(messages.first { $0["role"] as? String == "tool" })
        XCTAssertEqual(toolMessage["tool_call_id"] as? String, "call_1")
        let assistantMessage = try XCTUnwrap(messages.first { $0["role"] as? String == "assistant" })
        XCTAssertNotNil(assistantMessage["tool_calls"])
    }

    /// A tool's result can only be text there: a server refused one with a
    /// picture in it.
    func testAToolsPicturesFollowItsResults() async throws {
        let service = try startServer { _ in ScriptedHTTPServer.sse([#"{"choices":[{"delta":{"content":"ok"}}]}"#]) }
        var assistantTurn = ChatMessage(role: .assistant, content: "")
        assistantTurn.toolCalls = [AIToolCall(id: "1", name: "shot", arguments: "{}"), AIToolCall(id: "2", name: "read", arguments: "{}")]
        var shot = ChatMessage(role: .tool, content: "[Picture 1]")
        shot.toolCallID = "1"
        shot.images = [Data([0xFF, 0xD8, 0xFF])]
        var read = ChatMessage(role: .tool, content: "text")
        read.toolCallID = "2"
        _ = try await collect(service.streamChat(
            messages: [ChatMessage(role: .user, content: "look"), assistantTurn, shot, read],
            systemPrompt: nil, modelOverride: nil, parameters: .default, tools: nil
        ))
        let body = try XCTUnwrap(server.receivedBodies.first)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any])
        let messages = try XCTUnwrap(json["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.map { $0["role"] as? String }, ["user", "assistant", "tool", "tool", "user"])
        XCTAssertEqual(messages[2]["content"] as? String, "[Picture 1]")
        let parts = try XCTUnwrap(messages[4]["content"] as? [[String: Any]])
        XCTAssertEqual(parts.map { $0["type"] as? String }, ["text", "image_url"])
    }

    func testModelListingParses() async throws {
        let service = try startServer { _ in
            ScriptedHTTPServer.json(#"{"data":[{"id":"m1","object":"model"},{"id":"m2"}]}"#)
        }
        let models = try await service.listModels()
        XCTAssertEqual(models.map(\.id), ["m1", "m2"])
    }

    func testAvailabilityReflectsServerHealth() async throws {
        let healthy = try startServer { _ in ScriptedHTTPServer.json(#"{"data":[]}"#) }
        let up = await healthy.checkAvailability()
        XCTAssertTrue(up)
        server.stop()

        // Nothing listening on that port any more.
        let down = await healthy.checkAvailability()
        XCTAssertFalse(down)
    }

    // MARK: - API token (LM Studio "Require authentication")

    private func authorizationHeader(in headers: String) -> String? {
        headers.split(separator: "\r\n")
            .first { $0.lowercased().hasPrefix("authorization:") }
            .map { String($0.dropFirst("authorization:".count)).trimmingCharacters(in: .whitespaces) }
    }

    func testAPITokenIsSentAsBearerOnEveryRequest() async throws {
        server = try ScriptedHTTPServer { path in
            path.contains("chat/completions")
                ? ScriptedHTTPServer.sse([#"{"choices":[{"index":0,"delta":{"content":"hi"}}]}"#])
                : ScriptedHTTPServer.json(#"{"data":[]}"#)
        }
        try server.start()
        let url = server.baseURL
        let service = await MainActor.run {
            OpenAICompatibleService(baseURL: url, model: "m", displayName: "LM Studio", apiKey: "  sk-lm-secret \n")
        }

        let up = await service.checkAvailability()
        XCTAssertTrue(up)
        _ = try await service.listModels()
        _ = try await collect(service.streamChat(
            messages: [ChatMessage(role: .user, content: "hey")],
            systemPrompt: nil, modelOverride: nil, parameters: nil, tools: nil
        ))

        let sent = server.receivedHeaders.map(authorizationHeader(in:))
        XCTAssertEqual(sent.count, 3)
        XCTAssertTrue(sent.allSatisfy { $0 == "Bearer sk-lm-secret" }, "\(sent)")
    }

    func testTheNativeModelListingCarriesTheToken() async throws {
        server = try ScriptedHTTPServer { _ in ScriptedHTTPServer.json(#"{"data":[{"id":"m","type":"llm","state":"loaded"}]}"#) }
        try server.start()
        let url = server.baseURL
        let service = await MainActor.run { OpenAICompatibleService(baseURL: url, apiKey: "sk-lm-secret") }
        let model = await service.preferredLoadedChatModel()
        XCTAssertEqual(model, "m")
        XCTAssertEqual(server.receivedHeaders.map(authorizationHeader(in:)), ["Bearer sk-lm-secret"])
    }

    func testNoAuthorizationHeaderWithoutAToken() async throws {
        server = try ScriptedHTTPServer { _ in ScriptedHTTPServer.json(#"{"data":[]}"#) }
        try server.start()
        let url = server.baseURL
        let service = await MainActor.run { OpenAICompatibleService(baseURL: url, apiKey: "   ") }
        _ = await service.checkAvailability()
        XCTAssertEqual(server.receivedHeaders.count, 1)
        XCTAssertNil(authorizationHeader(in: server.receivedHeaders[0]))
    }

    func testUnauthorizedServerIsReportedAsNeedingAToken() async throws {
        let service = try startServer { _ in
            ScriptedHTTPServer.json(#"{"error":"unauthorized"}"#, status: 401)
        }
        let result = await service.probe()
        XCTAssertEqual(result, .needsAuthentication)
        let up = await service.checkAvailability()
        XCTAssertFalse(up)
        do {
            _ = try await service.listModels()
            XCTFail("expected an error")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("API token"), error.localizedDescription)
        }
    }

    func testRejectedTokenSaysToCheckItRatherThanAddOne() async throws {
        server = try ScriptedHTTPServer { _ in
            ScriptedHTTPServer.json(#"{"error":"invalid key"}"#, status: 401)
        }
        try server.start()
        let url = server.baseURL
        let service = await MainActor.run { OpenAICompatibleService(baseURL: url, apiKey: "sk-wrong") }
        do {
            _ = try await service.listModels()
            XCTFail("expected an error")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("rejected the API token"), error.localizedDescription)
            XCTAssertTrue(error.localizedDescription.contains("Settings → Providers"), error.localizedDescription)
        }
        var streamError: Error?
        do {
            for try await _ in service.streamChat(messages: [ChatMessage(role: .user, content: "hi")], systemPrompt: nil, modelOverride: nil, parameters: nil, tools: nil) {}
        } catch { streamError = error }
        XCTAssertTrue(streamError?.localizedDescription.contains("rejected the API token") == true, "\(String(describing: streamError))")
    }

    func testAuthFailureMessageNamesTheFix() {
        XCTAssertEqual(
            OpenAICompatibleService.authFailureMessage(backendName: "LM Studio", sentToken: false),
            "LM Studio needs an API token. Add it in Settings → Providers → OpenAI-Compatible Server."
        )
        XCTAssertTrue(OpenAICompatibleService.authFailureMessage(backendName: "LM Studio", sentToken: true).hasPrefix("LM Studio rejected the API token."))
    }

    func testTokenScopeMatchesHostAndPortOnly() {
        let lmStudio = URL(string: "http://localhost:1234")!
        XCTAssertTrue(AIServiceManager.sameServer(lmStudio, URL(string: "http://127.0.0.1:1234/")!))
        XCTAssertFalse(AIServiceManager.sameServer(lmStudio, URL(string: "http://localhost:8080")!))
        XCTAssertFalse(AIServiceManager.sameServer(lmStudio, URL(string: "http://192.168.1.5:1234")!))
    }
}

final class BackendPollIntervalTests: XCTestCase {
    func testPollsQuicklyOnlyWhileLookingForABackend() {
        XCTAssertEqual(AIServiceManager.pollInterval(current: .none, preferred: nil), .seconds(3))
        XCTAssertEqual(AIServiceManager.pollInterval(current: .ollama, preferred: .openAICompatible), .seconds(3),
                       "still waiting for the preferred backend")
        XCTAssertEqual(AIServiceManager.pollInterval(current: .ollama, preferred: .ollama), .seconds(10))
        XCTAssertEqual(AIServiceManager.pollInterval(current: .ollama, preferred: nil), .seconds(10))
        XCTAssertEqual(AIServiceManager.pollInterval(current: .ollama, preferred: AIBackend.none), .seconds(10))
    }

    func testSlowsDownAfterAMinuteOfLooking() {
        let quick = AIServiceManager.quickSearchPolls
        XCTAssertEqual(AIServiceManager.pollInterval(current: .none, preferred: nil, searchPolls: quick - 1), .seconds(3))
        XCTAssertEqual(AIServiceManager.pollInterval(current: .none, preferred: nil, searchPolls: quick), .seconds(10),
                       "with no server installed, no probing every 3 seconds all day")
        XCTAssertEqual(AIServiceManager.pollInterval(current: .ollama, preferred: .openAICompatible, searchPolls: quick), .seconds(10))
        XCTAssertTrue(AIServiceManager.isLooking(current: .none, preferred: nil))
        XCTAssertTrue(AIServiceManager.isLooking(current: .ollama, preferred: .openAICompatible))
        XCTAssertFalse(AIServiceManager.isLooking(current: .ollama, preferred: nil))
    }
}

/// Thread-safe request counter for scripted servers.
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func increment() -> Int {
        lock.lock(); defer { lock.unlock() }
        value += 1
        return value
    }
}
