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
        XCTAssertEqual(Array(methods.prefix(3)), ["initialize", "notifications/initialized", "tools/call"])
    }
}
