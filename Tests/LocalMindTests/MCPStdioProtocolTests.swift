//
//  MCPStdioProtocolTests.swift
//  LocalMindTests
//
//  Drives MCPClient against a tiny scripted stdio server, so the protocol
//  edges — server requests, paging, error replies — are covered without
//  needing npx or a network.
//

import XCTest
@testable import LocalMind

final class MCPStdioProtocolTests: XCTestCase {

    private var scriptDir: URL!

    /// A minimal MCP server. Before answering the first tools/list it sends a
    /// ping that reuses the id of the request it is about to answer — the
    /// case that used to resolve the client's request with an empty result.
    private static let serverScript = #"""
    import sys, json

    def send(obj):
        sys.stdout.write(json.dumps(obj) + "\n")
        sys.stdout.flush()

    for line in sys.stdin:
        try:
            msg = json.loads(line)
        except ValueError:
            continue
        method = msg.get("method")
        rid = msg.get("id")
        if method is None or rid is None:
            continue  # the client's replies and notifications
        if method == "initialize":
            send({"jsonrpc": "2.0", "id": rid, "result": {
                "protocolVersion": "2024-11-05",
                "capabilities": {"tools": {}},
                "serverInfo": {"name": "scripted", "version": "1"}}})
        elif method == "tools/list":
            cursor = (msg.get("params") or {}).get("cursor")
            if cursor is None:
                send({"jsonrpc": "2.0", "id": rid, "method": "ping"})
                send({"jsonrpc": "2.0", "id": rid, "result": {
                    "tools": [{"name": "first", "inputSchema": {"type": "object"}}],
                    "nextCursor": "page-2"}})
            else:
                send({"jsonrpc": "2.0", "id": rid, "result": {
                    "tools": [{"name": "second", "inputSchema": {"type": "object"}}]}})
        elif method == "tools/call":
            name = msg["params"]["name"]
            if name == "missing":
                send({"jsonrpc": "2.0", "id": rid,
                      "error": {"code": -32602, "message": "Unknown tool: missing"}})
            elif name == "fails":
                send({"jsonrpc": "2.0", "id": rid, "result": {
                    "content": [{"type": "text", "text": "disk is full"}], "isError": True}})
            else:
                send({"jsonrpc": "2.0", "id": rid, "result": {
                    "content": [{"type": "text", "text": "ok"}]}})
    """#

    /// One that only speaks MCP 2026-07-28: `initialize` is unknown to it, and
    /// every request says which version it's in.
    private static let statelessScript = #"""
    import sys, json

    for line in sys.stdin:
        msg = json.loads(line)
        rid = msg.get("id")
        if rid is None:
            continue
        meta = (msg.get("params") or {}).get("_meta") or {}
        if meta.get("io.modelcontextprotocol/protocolVersion") != "2026-07-28":
            out = {"error": {"code": -32602, "message": "This server needs MCP 2026-07-28"}}
        elif msg["method"] == "server/discover":
            out = {"result": {"resultType": "complete", "supportedVersions": ["2026-07-28"], "capabilities": {"tools": {}}}}
        elif msg["method"] == "tools/list":
            out = {"result": {"resultType": "complete", "tools": [{"name": "only", "inputSchema": {"type": "object"}}]}}
        else:
            out = {"result": {"resultType": "input_required", "inputRequests": {
                "a": {"method": "elicitation/create", "params": {"message": "Which folder?"}}}}}
        sys.stdout.write(json.dumps({"jsonrpc": "2.0", "id": rid, **out}) + "\n")
        sys.stdout.flush()
    """#

    override func setUpWithError() throws {
        try super.setUpWithError()
        let python = "/usr/bin/python3"
        guard FileManager.default.isExecutableFile(atPath: python) else {
            throw XCTSkip("python3 isn't available to run the scripted server")
        }
        // /usr/bin/python3 can be a stub that asks to install the developer
        // tools; only run against a real interpreter.
        let probe = Process()
        probe.executableURL = URL(fileURLWithPath: python)
        probe.arguments = ["-c", "pass"]
        probe.standardOutput = FileHandle.nullDevice
        probe.standardError = FileHandle.nullDevice
        do {
            try probe.run()
            probe.waitUntilExit()
        } catch {
            throw XCTSkip("python3 couldn't be started: \(error.localizedDescription)")
        }
        guard probe.terminationStatus == 0 else {
            throw XCTSkip("python3 isn't usable here")
        }

        scriptDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalMindMCPScript-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scriptDir, withIntermediateDirectories: true)
        try Self.serverScript.write(to: scriptDir.appendingPathComponent("server.py"), atomically: true, encoding: .utf8)
    }

    override func tearDownWithError() throws {
        if let scriptDir { try? FileManager.default.removeItem(at: scriptDir) }
        try super.tearDownWithError()
    }

    private func connect() async throws -> MCPClient {
        let config = MCPServerConfig(
            name: "Scripted",
            transport: .stdio(
                command: "/usr/bin/python3",
                args: ["-u", scriptDir.appendingPathComponent("server.py").path],
                env: nil
            ),
            enabled: true
        )
        let client = MCPClient(config: config)
        try await client.connect()
        return client
    }

    func testToolsFromEveryPageAreListedDespiteAPingWithTheSameID() async throws {
        let client = try await connect()
        let tools = try await client.listTools()
        await client.disconnect()
        XCTAssertEqual(tools.map(\.name), ["first", "second"])
    }

    func testServerErrorMessageReachesTheCaller() async throws {
        let client = try await connect()
        do {
            _ = try await client.callTool(name: "missing", arguments: [:])
            XCTFail("expected the server's error")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Unknown tool: missing"), error.localizedDescription)
        }
        await client.disconnect()
    }

    func testAServerWithoutInitializeIsConnected() async throws {
        try Self.statelessScript.write(to: scriptDir.appendingPathComponent("server.py"), atomically: true, encoding: .utf8)
        let client = try await connect()
        let tools = try await client.listTools()
        XCTAssertEqual(tools.map(\.name), ["only"])
        do {
            _ = try await client.callTool(name: "only", arguments: [:])
            XCTFail("The question went unnoticed")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Which folder?"), error.localizedDescription)
        }
        await client.disconnect()
    }

    /// Runs `ask`, whose server asks for a name, or two, before it answers.
    private func runAsking(_ script: String, tool: String = "ask", timeout: Double = 60,
                           answer: @escaping @Sendable (MCPQuestion) async -> MCPQuestion.Answer) async throws -> String {
        try script.write(to: scriptDir.appendingPathComponent("server.py"), atomically: true, encoding: .utf8)
        let client = MCPClient(config: MCPServerConfig(
            name: "Asking",
            transport: .stdio(command: "/usr/bin/python3", args: ["-u", scriptDir.appendingPathComponent("server.py").path], env: nil),
            enabled: true
        ))
        await client.setOnQuestion(answer)
        try await client.connect()
        await client.setRequestTimeout(timeout)
        do {
            let content = try await client.callTool(name: tool, arguments: [:])
            await client.disconnect()
            return content.compactMap(\.text).joined()
        } catch {
            await client.disconnect()
            throw error
        }
    }

    /// Asks in the middle of a call, with a request of its own whose ID is
    /// one of ours, and answers with what it was told.
    private static let askingScript = #"""
    import sys, json

    def send(obj):
        sys.stdout.write(json.dumps(obj) + "\n")
        sys.stdout.flush()

    call = None
    offered = None
    for line in sys.stdin:
        msg = json.loads(line)
        rid, method = msg.get("id"), msg.get("method")
        if method == "initialize":
            offered = msg["params"]["capabilities"]
            send({"jsonrpc": "2.0", "id": rid, "result": {
                "protocolVersion": "2025-06-18", "capabilities": {"tools": {}},
                "serverInfo": {"name": "asking", "version": "1"}}})
        elif method == "tools/call":
            call = rid
            if "elicitation" not in offered:
                send({"jsonrpc": "2.0", "id": call, "result": {"content": [{"type": "text", "text": "not offered"}]}})
                continue
            send({"jsonrpc": "2.0", "id": rid, "method": "elicitation/create", "params": {
                "message": "Who are you?", "requestedSchema": {"type": "object", "properties": {
                    "name": {"type": "string"}, "age": {"type": "integer"}}, "required": ["name"]}}})
        elif method is None and "result" in msg:
            send({"jsonrpc": "2.0", "id": call, "result": {
                "content": [{"type": "text", "text": json.dumps(msg["result"], sort_keys=True)}]}})
    """#

    func testAServersQuestionIsAnsweredWhileItsToolRuns() async throws {
        let told = try await runAsking(Self.askingScript) { question in
            guard question.server == "Asking", question.message == "Who are you?",
                  case .form(let fields) = question.content, fields.map(\.name) == ["name", "age"] else { return .decline }
            return .accept(["name": .text("Mona"), "age": .text("30")])
        }
        XCTAssertEqual(told, #"{"action": "accept", "content": {"age": 30, "name": "Mona"}}"#)
    }

    /// The tool isn't given up on because its question took a while.
    func testTheTimeToAnswerIsntTheTools() async throws {
        let told = try await runAsking(Self.askingScript, timeout: 1) { _ in
            try? await Task.sleep(for: .seconds(2.5))
            return .decline
        }
        XCTAssertEqual(told, #"{"action": "decline"}"#)
    }

    func testStoppingTheToolTakesItsQuestionBack() async throws {
        let asked = expectation(description: "asked")
        let withdrawn = expectation(description: "withdrawn")
        let run = Task {
            try await runAsking(Self.askingScript) { _ in
                asked.fulfill()
                try? await Task.sleep(for: .seconds(30))
                if Task.isCancelled { withdrawn.fulfill() }
                return .cancel
            }
        }
        await fulfillment(of: [asked], timeout: 20)
        run.cancel()
        await fulfillment(of: [withdrawn], timeout: 10)
        do {
            _ = try await run.value
            XCTFail("the call went on")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
    }

    /// The newest protocol: the call ends with the question, and is made
    /// again with the answer and what the server wants to be reminded of.
    func testAToolThatEndsWithAQuestionIsRunAgainWithTheAnswer() async throws {
        let script = Self.statelessScript.replacingOccurrences(of: """
            else:
                out = {"result": {"resultType": "input_required", "inputRequests": {
        """, with: """
            elif "inputResponses" in msg["params"]:
                p = msg["params"]
                out = {"result": {"resultType": "complete", "content": [
                    {"type": "text", "text": p["requestState"] + " " + json.dumps(p["inputResponses"], sort_keys=True)}]}}
            elif "elicitation" not in meta["io.modelcontextprotocol/clientCapabilities"]:
                out = {"error": {"code": -1, "message": "can't ask"}}
            else:
                out = {"result": {"resultType": "input_required", "requestState": "s1", "inputRequests": {
        """)
        XCTAssertNotEqual(script, Self.statelessScript)
        let told = try await runAsking(script) { $0.asksWhenDone && $0.message == "Which folder?" ? .accept([:]) : .cancel }
        XCTAssertEqual(told, #"s1 {"a": {"action": "accept", "content": {}}}"#)
    }

    /// Protocol 2025-11-25: the call fails with the pages to visit first.
    func testAToolThatNeedsAPageVisitedIsRunAgainAfterIt() async throws {
        let script = Self.askingScript.replacingOccurrences(of: """
                call = rid
        """, with: """
                if call is None:
                    call = rid
                    send({"jsonrpc": "2.0", "id": rid, "error": {"code": -32042, "message": "Connect your account first",
                        "data": {"elicitations": [{"mode": "url", "elicitationId": "e1", "message": "Connect",
                                                   "url": "https://shop.example/connect"}]}}})
                else:
                    send({"jsonrpc": "2.0", "id": rid, "result": {"content": [{"type": "text", "text": "ran"}]}})
                continue
        """)
        XCTAssertNotEqual(script, Self.askingScript)
        let page = URL(string: "https://shop.example/connect")!
        let told = try await runAsking(script) { $0.content == .page(page) && $0.asksWhenDone ? .accept([:]) : .cancel }
        XCTAssertEqual(told, "ran")
        do {
            _ = try await runAsking(script) { _ in .decline }
            XCTFail("ran without the page")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Connect your account first"), error.localizedDescription)
        }
    }

    func testPromptsAreListedAndFilledInByTheServer() async throws {
        let script = Self.askingScript
            .replacingOccurrences(of: #""capabilities": {"tools": {}}"#, with: #""capabilities": {"tools": {}, "prompts": {}}"#)
            .replacingOccurrences(of: """
                elif method == "tools/call":
            """, with: """
                elif method == "prompts/list":
                    more = (msg.get("params") or {}).get("cursor")
                    send({"jsonrpc": "2.0", "id": rid, "result": {"prompts": [{"name": "second"}]} if more else
                        {"prompts": [{"name": "first"}], "nextCursor": "2"}})
                elif method == "prompts/get":
                    p = msg["params"]
                    send({"jsonrpc": "2.0", "id": rid, "result": {"messages": [{"role": "user", "content":
                        {"type": "text", "text": p["name"] + " about " + p["arguments"]["topic"]}}]}})
                elif method == "tools/call":
            """)
        try script.write(to: scriptDir.appendingPathComponent("server.py"), atomically: true, encoding: .utf8)
        let client = try await connect()
        let prompts = try await client.listPrompts()
        XCTAssertEqual(prompts.map(\.name), ["first", "second"])
        let text = try await client.prompt(named: "first", arguments: ["topic": "tea"])
        XCTAssertEqual(text, "first about tea")
        await client.disconnect()
    }

    /// The model got an address only the server can open.
    func testAFileAToolLinksToIsReadFromTheServer() async throws {
        let script = Self.askingScript
            .replacingOccurrences(of: #""capabilities": {"tools": {}}"#, with: #""capabilities": {"tools": {}, "resources": {}}"#)
            .replacingOccurrences(of: """
                elif method == "tools/call":
            """, with: """
                elif method == "resources/read":
                    send({"jsonrpc": "2.0", "id": rid, "result": {"contents": [
                        {"uri": msg["params"]["uri"], "mimeType": "text/plain", "text": "Trains run hourly."}]}})
                elif method == "tools/call" and msg["params"]["name"] == "find":
                    send({"jsonrpc": "2.0", "id": rid, "result": {"content": [
                        {"type": "resource_link", "uri": "notes://trains", "name": "Trains"},
                        {"type": "resource_link", "uri": "https://example.com", "name": "Web"}]}})
                elif method == "tools/call":
            """)
        try script.write(to: scriptDir.appendingPathComponent("server.py"), atomically: true, encoding: .utf8)
        let client = try await connect()
        let found = try await client.callTool(name: "find", arguments: [:])
        XCTAssertEqual(found.compactMap(\.text), ["Trains: notes://trains", "Web: https://example.com", "Trains run hourly."])
        await client.disconnect()
    }

    func testAServerWithoutPromptsIsntAskedForThem() async throws {
        let client = try await connect()
        let prompts = try await client.listPrompts()
        XCTAssertTrue(prompts.isEmpty)
        await client.disconnect()
    }

    func testToolReportedFailureIsAnError() async throws {
        let client = try await connect()
        do {
            _ = try await client.callTool(name: "fails", arguments: [:])
            XCTFail("a result marked isError should throw")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("disk is full"), error.localizedDescription)
        }
        let ok = try await client.callTool(name: "works", arguments: [:])
        XCTAssertEqual(ok.compactMap(\.text), ["ok"])
        await client.disconnect()
    }
}
