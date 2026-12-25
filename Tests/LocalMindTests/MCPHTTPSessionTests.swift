//
//  MCPHTTPSessionTests.swift
//  LocalMindTests
//
//  Drives MCPClient's Streamable HTTP transport against a tiny scripted
//  server on 127.0.0.1, so session handling is covered without a real
//  remote server.
//

import XCTest
@testable import LocalMind

/// A minimal Streamable HTTP MCP server's state. Each initialize opens a new
/// session; calling the `restart` tool forgets every session, the way a
/// restarted server would, so the next request with the old session id gets
/// a 404.
private final class ScriptedMCPSessions: @unchecked Sendable {
    private let lock = NSLock()
    private var session: String?
    private var inits = 0

    func respond(headers: String, body: String) -> String {
        lock.lock(); defer { lock.unlock() }
        guard let message = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any] else {
            return Self.response(status: 400, json: nil)
        }
        let method = message["method"] as? String
        let id = message["id"]

        if method == "initialize" {
            inits += 1
            session = "s\(inits)"
            return Self.response(status: 200, json: [
                "jsonrpc": "2.0", "id": id ?? NSNull(),
                "result": [
                    "protocolVersion": "2024-11-05",
                    "capabilities": ["tools": [String: Any]()],
                    "serverInfo": ["name": "scripted-http", "version": "1"]
                ]
            ], session: session)
        }
        guard Self.sessionID(in: headers) == session, session != nil else {
            return Self.response(status: 404, json: [
                "jsonrpc": "2.0", "error": ["code": -32001, "message": "Session not found"]
            ])
        }
        guard let id else { return Self.response(status: 202, json: nil) }
        if method == "tools/call" {
            let name = (message["params"] as? [String: Any])?["name"] as? String
            if name == "restart" { session = nil }
            let text = name == "count" ? "inits=\(inits)" : "ok"
            return Self.response(status: 200, json: [
                "jsonrpc": "2.0", "id": id,
                "result": ["content": [["type": "text", "text": text]]]
            ])
        }
        return Self.response(status: 200, json: ["jsonrpc": "2.0", "id": id, "result": [String: Any]()])
    }

    private static func sessionID(in headers: String) -> String? {
        for line in headers.split(separator: "\r\n") {
            let parts = line.split(separator: ":", maxSplits: 1)
            if parts.count == 2, parts[0].lowercased() == "mcp-session-id" {
                return parts[1].trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    private static func response(status: Int, json: [String: Any]?, session: String? = nil) -> String {
        let body = json.flatMap { try? JSONSerialization.data(withJSONObject: $0) }
            .map { String(decoding: $0, as: UTF8.self) } ?? ""
        var head = "HTTP/1.1 \(status) Scripted\r\n"
        head += "Content-Type: application/json\r\n"
        head += "Content-Length: \(body.utf8.count)\r\n"
        if let session { head += "Mcp-Session-Id: \(session)\r\n" }
        head += "Connection: close\r\n\r\n"
        return head + body
    }
}

/// The request a scripted server has yet to answer.
private final class Waiting: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int?
    var id: Int? {
        get { lock.lock(); defer { lock.unlock() }; return value }
        set { lock.lock(); value = newValue; lock.unlock() }
    }
}

final class MCPHTTPSessionTests: XCTestCase {

    private var server: ScriptedHTTPServer?

    override func tearDown() {
        server?.stop()
        server = nil
        super.tearDown()
    }

    private func connect() async throws -> MCPClient {
        let sessions = ScriptedMCPSessions()
        let server = try ScriptedHTTPServer(handler: { _, headers, body in
            sessions.respond(headers: headers, body: body)
        })
        try server.start()
        self.server = server
        let config = MCPServerConfig(
            name: "Scripted HTTP \(UUID().uuidString)",
            transport: .http(url: "http://127.0.0.1:\(server.port)/mcp", headers: nil),
            enabled: true
        )
        let client = MCPClient(config: config)
        try await client.connect()
        return client
    }

    func testRequestAfterTheServerForgetsTheSessionStartsANewOne() async throws {
        let client = try await connect()

        _ = try await client.callTool(name: "restart", arguments: [:])
        // The old session is gone; this used to fail with "HTTP 404".
        let after = try await client.callTool(name: "count", arguments: [:])
        XCTAssertEqual(after.compactMap(\.text), ["inits=2"])

        // And the new session keeps working.
        let again = try await client.callTool(name: "count", arguments: [:])
        XCTAssertEqual(again.compactMap(\.text), ["inits=2"])
        await client.disconnect()
    }

    /// Connects to a server whose tools answer with whatever `call` returns
    /// for a tool's name and request id.
    private func connect(call: @escaping @Sendable (_ tool: String, _ id: Int) -> String) async throws -> MCPClient {
        let server = try ScriptedHTTPServer(handler: { _, _, body in
            guard let message = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any],
                  let id = message["id"] as? Int else {
                return "HTTP/1.1 202 Accepted\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            }
            if message["method"] as? String == "server/discover" {
                return ScriptedHTTPServer.json("{}", status: 400)
            }
            if message["method"] as? String == "initialize" {
                return ScriptedHTTPServer.json(#"{"jsonrpc":"2.0","id":\#(id),"result":{"protocolVersion":"2024-11-05","capabilities":{"tools":{}},"serverInfo":{"name":"s","version":"1"}}}"#)
            }
            return call((message["params"] as? [String: Any])?["name"] as? String ?? "", id)
        })
        try server.start()
        self.server = server
        let client = MCPClient(config: MCPServerConfig(
            name: "Scripted HTTP \(UUID().uuidString)",
            transport: .http(url: "http://127.0.0.1:\(server.port)/mcp", headers: nil),
            enabled: true
        ))
        try await client.connect()
        return client
    }

    private static func eventStream(_ body: String) -> String {
        "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
    }

    private static func result(_ text: String, id: Int) -> String {
        #"{"jsonrpc":"2.0","id":\#(id),"result":{"content":[{"type":"text","text":"\#(text)"}]}}"#
    }

    func testAnAnswerAfterANotificationInTheSameStreamIsRead() async throws {
        let client = try await connect { _, id in
            Self.eventStream("""
            event: message
            data: {"jsonrpc":"2.0","method":"notifications/message","params":{"level":"info","data":"working"}}

            event: message
            data: \(Self.result("a\u{2028}b", id: id))


            """)
        }
        // The two used to be read as one message, and this timed out.
        let content = try await client.callTool(name: "slow", arguments: [:])
        XCTAssertEqual(content.compactMap(\.text), ["a\u{2028}b"])
        await client.disconnect()
    }

    func testRequestsAfterTheHandshakeNameTheAgreedVersion() async throws {
        let client = try await connect()
        _ = try await client.callTool(name: "count", arguments: [:])
        await client.disconnect()

        let posts = (server?.receivedHeaders ?? []).filter { $0.hasPrefix("POST ") }.map { $0.lowercased() }
        XCTAssertFalse(posts.dropFirst().first?.contains("mcp-protocol-version") ?? true, "nothing is agreed on yet")
        XCTAssertTrue(posts.last?.contains("mcp-protocol-version: 2024-11-05") ?? false, "the server's choice")
    }

    func testMessagesSentTogetherAreReadOneByOne() async throws {
        let client = try await connect { _, id in
            ScriptedHTTPServer.json("""
            [{"jsonrpc":"2.0","method":"notifications/message","params":{"level":"info","data":"x"}},\(Self.result("both", id: id))]
            """)
        }
        let content = try await client.callTool(name: "batch", arguments: [:])
        XCTAssertEqual(content.compactMap(\.text), ["both"])
        await client.disconnect()
    }

    func testFilesLinksAndPicturesFromAToolSayWhatTheyAre() throws {
        let answer = try JSONDecoder().decode(MCPCallToolResponse.self, from: Data("""
        {"content": [
            {"type": "resource", "resource": {"uri": "file:///a.txt", "mimeType": "text/plain", "text": "Hello"}},
            {"type": "resource", "resource": {"uri": "file:///a.bin", "blob": "AAAA"}},
            {"type": "resource_link", "uri": "https://example.com/b", "name": "b.md", "description": "Notes"},
            {"type": "image", "data": "AAAA", "mimeType": "image/png"},
            {"type": "text", "text": "Done"}
        ]}
        """.utf8))
        XCTAssertEqual(answer.content.map(\.text), [
            "Hello",
            "[A file that isn't text was returned: file:///a.bin]",
            "b.md - Notes: https://example.com/b",
            "[An image was returned, which can't be read here]",
            "Done",
        ])
    }

    func testAnAnswerThatIsOnlyDataIsReadAsText() throws {
        func text(_ json: String) throws -> [String?] {
            try JSONDecoder().decode(MCPCallToolResponse.self, from: Data(json.utf8)).content.map(\.text)
        }
        XCTAssertEqual(try text(#"{"structuredContent": {"count": 3}}"#), [#"{"count":3}"#])
        XCTAssertEqual(try text(#"{"content": [], "structuredContent": {"count": 3}}"#), [#"{"count":3}"#])
        XCTAssertEqual(try text(#"{"content": [{"type": "text", "text": "3"}], "structuredContent": {"count": 3}}"#), ["3"])
        XCTAssertEqual(try text(#"{"content": []}"#), [])
        XCTAssertThrowsError(try text("{}"))
    }

    func testStoppingACallReturnsAtOnceAndTellsTheServer() async throws {
        let client = try await connect { _, id in
            Thread.sleep(forTimeInterval: 1.5)
            return ScriptedHTTPServer.json(Self.result("late", id: id))
        }
        let call = Task { try await client.callTool(name: "slow", arguments: [:]) }
        try await Task.sleep(for: .milliseconds(200))
        let stopped = Date()
        call.cancel()
        do {
            _ = try await call.value
            XCTFail("a stopped call has no answer")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        XCTAssertLessThan(Date().timeIntervalSince(stopped), 1)

        var told = false
        for _ in 0..<100 where !told {
            told = server?.receivedBodies.contains { $0.contains("notifications/cancelled") || $0.contains("notifications\\/cancelled") } ?? false
            if !told { try await Task.sleep(for: .milliseconds(50)) }
        }
        XCTAssertTrue(told)
        await client.disconnect()
    }

    func testAFailedCallLeavesTheOthersRunning() async throws {
        let client = try await connect { tool, id in
            if tool == "bad" { return ScriptedHTTPServer.json(#"{"error":"boom"}"#, status: 500) }
            // Answer well after the failure (this blocks only the scripted
            // server's queue, which has sent the 500 by then).
            Thread.sleep(forTimeInterval: 0.5)
            return ScriptedHTTPServer.json(Self.result("done", id: id))
        }
        let bad = Task {
            do {
                _ = try await client.callTool(name: "bad", arguments: [:])
                XCTFail("expected an error")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains("500"), error.localizedDescription)
            }
        }
        let content = try await client.callTool(name: "good", arguments: [:])
        await bad.value
        XCTAssertEqual(content.compactMap(\.text), ["done"])
        await client.disconnect()
    }

    func testAStreamThatEndsWithoutAnAnswerFailsAtOnce() async throws {
        let client = try await connect { _, _ in Self.eventStream(": nothing\n\n") }
        do {
            _ = try await client.callTool(name: "silent", arguments: [:])
            XCTFail("expected an error")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("without answering"), error.localizedDescription)
        }
        await client.disconnect()
    }

    func testDisconnectEndsTheSessionOnTheServer() async throws {
        let client = try await connect()
        await client.disconnect()

        // The DELETE is fire-and-forget; give it a moment to arrive.
        var deletes: [String] = []
        for _ in 0..<40 {
            deletes = server?.receivedHeaders.filter { $0.hasPrefix("DELETE ") } ?? []
            if !deletes.isEmpty { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(deletes.count, 1)
        XCTAssertTrue(deletes.first?.lowercased().contains("mcp-session-id: s1") == true,
                      deletes.first ?? "no DELETE")
    }

    func testTheInitializedNotificationArrivesBeforeTheFirstRequest() async throws {
        let client = try await connect()
        _ = try await client.callTool(name: "count", arguments: [:])
        await client.disconnect()

        let methods = (server?.receivedBodies ?? []).compactMap { body -> String? in
            let json = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any]
            return json?["method"] as? String
        }
        XCTAssertEqual(Array(methods.prefix(4)), ["server/discover", "initialize", "notifications/initialized", "tools/call"])
    }

    /// A server that hangs up while a tool runs and gives the answer when
    /// asked for the rest. This used to end with "without answering".
    func testAnAnswerCutShortIsAskedForAgainFromWhereItStopped() async throws {
        let waiting = Waiting()
        let server = try ScriptedHTTPServer(handler: { _, headers, body in
            if headers.hasPrefix("GET ") {
                guard headers.lowercased().contains("last-event-id: e1"), let id = waiting.id else {
                    return ScriptedHTTPServer.json("{}", status: 405)
                }
                return Self.eventStream("id: e2\ndata: \(Self.result("the rest", id: id))\n\n")
            }
            guard let message = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any],
                  let id = message["id"] as? Int else {
                return "HTTP/1.1 202 Accepted\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            }
            switch message["method"] as? String {
            case "initialize":
                return ScriptedHTTPServer.json(#"{"jsonrpc":"2.0","id":\#(id),"result":{"protocolVersion":"2025-11-25","capabilities":{"tools":{}},"serverInfo":{"name":"s","version":"1"}}}"#)
            case "tools/call":
                waiting.id = id
                return Self.eventStream("id: e1\nretry: 50\ndata:\n\n")
            default:
                return ScriptedHTTPServer.json("{}", status: 400)
            }
        })
        try server.start()
        self.server = server
        let client = MCPClient(config: MCPServerConfig(
            name: "Scripted HTTP \(UUID().uuidString)",
            transport: .http(url: "http://127.0.0.1:\(server.port)/mcp", headers: nil), enabled: true
        ))
        try await client.connect()
        let content = try await client.callTool(name: "slow", arguments: [:])
        XCTAssertEqual(content.compactMap(\.text), ["the rest"])
        await client.disconnect()
    }

    func testAServerCanSayItsToolsChangedBetweenRequests() async throws {
        let server = try ScriptedHTTPServer(handler: { _, headers, body in
            if headers.hasPrefix("GET ") {
                return Self.eventStream("data: {\"jsonrpc\":\"2.0\",\"method\":\"notifications/tools/list_changed\"}\n\n")
            }
            guard body.contains("\"initialize\"") else { return ScriptedHTTPServer.json("{}", status: 400) }
            let id = ((try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any])?["id"] as? Int ?? 0
            return ScriptedHTTPServer.json(#"{"jsonrpc":"2.0","id":\#(id),"result":{"protocolVersion":"2025-11-25","capabilities":{"tools":{"listChanged":true}},"serverInfo":{"name":"s","version":"1"}}}"#)
        })
        try server.start()
        self.server = server
        let client = MCPClient(config: MCPServerConfig(
            name: "Scripted HTTP \(UUID().uuidString)",
            transport: .http(url: "http://127.0.0.1:\(server.port)/mcp", headers: nil), enabled: true
        ))
        let changed = expectation(description: "told")
        changed.assertForOverFulfill = false
        await client.setOnToolsChanged { changed.fulfill() }
        try await client.connect()
        await fulfillment(of: [changed], timeout: 10)
        await client.disconnect()
    }
}
