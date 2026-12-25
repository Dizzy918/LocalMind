//
//  MCPStatelessTests.swift
//  LocalMindTests
//
//  Servers that only speak MCP 2026-07-28, which has no `initialize`.
//

import XCTest
@testable import LocalMind

final class MCPStatelessTests: XCTestCase {

    func testHeadersFollowTheSpecsExamples() {
        XCTAssertEqual(MCPStateless.headerValue("us-west1"), "us-west1")
        XCTAssertEqual(MCPStateless.headerValue("Hello, 世界"), "=?base64?SGVsbG8sIOS4lueVjA==?=")
        XCTAssertEqual(MCPStateless.headerValue(" padded "), "=?base64?IHBhZGRlZCA=?=")
        XCTAssertEqual(MCPStateless.headerValue("line1\nline2"), "=?base64?bGluZTEKbGluZTI=?=")
        XCTAssertEqual(MCPStateless.headerValue("=?base64?literal?="), "=?base64?PT9iYXNlNjQ/bGl0ZXJhbD89?=")
    }

    func testMarkedArgumentsAreFoundAndSent() throws {
        let schema: [String: Any] = ["type": "object", "properties": [
            "region": ["type": "string", "x-mcp-header": "Region"],
            "query": ["type": "string"],
            "target": ["type": "object", "properties": [
                "shard": ["type": "integer", "x-mcp-header": "Shard"],
                "dry": ["type": "boolean", "x-mcp-header": "Dry"]
            ]]
        ]]
        let parameters = try XCTUnwrap(MCPStateless.headerParameters(inSchema: schema))
        XCTAssertEqual(parameters.map(\.path), [["target", "dry"], ["region"], ["target", "shard"]])
        let headers = MCPStateless.headers(
            method: "tools/call", name: "sql", parameters: parameters,
            arguments: ["region": "eu", "query": "SELECT 1", "target": ["shard": 7, "dry": false]]
        )
        XCTAssertEqual(headers, [
            "MCP-Protocol-Version": "2026-07-28", "Mcp-Method": "tools/call", "Mcp-Name": "sql",
            "Mcp-Param-Region": "eu", "Mcp-Param-Shard": "7", "Mcp-Param-Dry": "false"
        ])
        let fewer = MCPStateless.headers(method: "tools/call", name: "sql", parameters: parameters,
                                         arguments: ["region": NSNull()])
        XCTAssertEqual(fewer.count, 3, "an argument not given has no header")
    }

    func testMarksThatBreakTheRulesRuleTheToolOut() {
        let mark: [String: Any] = ["type": "string", "x-mcp-header": "Region"]
        func object(_ properties: [String: Any]) -> [String: Any] { ["type": "object", "properties": properties] }
        XCTAssertNil(MCPStateless.headerParameters(inSchema: object(["a": ["type": "number", "x-mcp-header": "A"]])))
        XCTAssertNil(MCPStateless.headerParameters(inSchema: object(["a": ["type": "string", "x-mcp-header": "A B"]])))
        XCTAssertNil(MCPStateless.headerParameters(inSchema: object(["a": ["type": "string", "x-mcp-header": ""]])))
        XCTAssertNil(MCPStateless.headerParameters(inSchema: object(["a": ["type": "array", "items": mark]])))
        XCTAssertNil(MCPStateless.headerParameters(inSchema: ["anyOf": [object(["a": mark])]]))
        XCTAssertNil(MCPStateless.headerParameters(inSchema: object([
            "a": mark, "b": ["type": "string", "x-mcp-header": "region"]
        ])), "the same header twice")
        // An argument that happens to have the mark's name is just an argument.
        XCTAssertEqual(MCPStateless.headerParameters(inSchema: object(["x-mcp-header": ["type": "string"]])), [])
        XCTAssertEqual(MCPStateless.headerParameters(inSchema: ["type": "object"]), [])
    }

    func testAToolThatAsksBackSaysWhat() {
        let asking: [String: Any] = ["resultType": "input_required", "inputRequests": [
            "login": ["method": "elicitation/create", "params": ["message": "Your GitHub username?"]]
        ]]
        XCTAssertEqual(MCPStateless.unansweredQuestion(in: asking)?.hasSuffix(": Your GitHub username?"), true)
        XCTAssertNil(MCPStateless.unansweredQuestion(in: ["resultType": "complete", "content": [Any]()]))
        XCTAssertNil(MCPStateless.unansweredQuestion(in: ["content": [Any]()]))
    }
}

/// The same, against scripted servers.
final class MCPStatelessConnectionTests: XCTestCase {
    private var server: ScriptedHTTPServer?

    override func tearDown() {
        server?.stop()
        server = nil
        super.tearDown()
    }

    /// Refuses whatever a 2026-07-28 server must: a request without its
    /// `_meta`, or whose headers don't say what its body does.
    private static func respond(headers: String, body: String, supported: String) -> String {
        guard let message = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any],
              let method = message["method"] as? String, let id = message["id"] as? Int else {
            return reply(400, "{}")
        }
        func refuse(_ status: Int, _ code: Int, _ text: String, data: String = "null") -> String {
            reply(status, #"{"jsonrpc":"2.0","id":\#(id),"error":{"code":\#(code),"message":"\#(text)","data":\#(data)}}"#)
        }
        func answer(_ result: String) -> String { reply(200, #"{"jsonrpc":"2.0","id":\#(id),"result":\#(result)}"#) }

        var sent: [String: String] = [:]
        for line in headers.components(separatedBy: "\r\n") {
            guard let colon = line.firstIndex(of: ":") else { continue }
            sent[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let params = message["params"] as? [String: Any] ?? [:]
        let meta = params["_meta"] as? [String: Any] ?? [:]
        guard let version = meta["io.modelcontextprotocol/protocolVersion"] as? String,
              meta["io.modelcontextprotocol/clientCapabilities"] is [String: Any] else {
            return refuse(400, -32602, "Missing _meta")
        }
        guard version == supported else {
            return refuse(400, -32022, "Unsupported protocol version", data: #"{"supported":["\#(supported)"]}"#)
        }
        guard sent["mcp-protocol-version"] == version, sent["mcp-method"] == method, sent["mcp-session-id"] == nil,
              sent["mcp-name"] == params["name"] as? String else {
            return refuse(400, -32020, "Header mismatch")
        }
        switch method {
        case "server/discover":
            return answer(#"{"resultType":"complete","supportedVersions":["\#(supported)"],"capabilities":{"tools":{}},"_meta":{"io.modelcontextprotocol/serverInfo":{"name":"modern","version":"3"}}}"#)
        case "tools/list":
            return answer(#"{"resultType":"complete","ttlMs":0,"cacheScope":"private","tools":[{"name":"sql","inputSchema":{"type":"object","properties":{"region":{"type":"string","x-mcp-header":"Region"}}}},{"name":"broken","inputSchema":{"type":"object","properties":{"n":{"type":"number","x-mcp-header":"N"}}}}]}"#)
        case "tools/call":
            let region = (params["arguments"] as? [String: Any])?["region"] as? String
            guard sent["mcp-param-region"] == region else { return refuse(400, -32020, "Region header missing") }
            return answer(#"{"resultType":"complete","content":[{"type":"text","text":"ran in \#(region ?? "nowhere")"}]}"#)
        default:
            return refuse(404, -32601, "Method not found")
        }
    }

    private static func reply(_ status: Int, _ body: String) -> String {
        "HTTP/1.1 \(status) Scripted\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
    }

    private func client(supported: String) throws -> MCPClient {
        let server = try ScriptedHTTPServer(handler: { _, headers, body in
            Self.respond(headers: headers, body: body, supported: supported)
        })
        try server.start()
        self.server = server
        return MCPClient(config: MCPServerConfig(
            name: "Stateless \(UUID().uuidString)",
            transport: .http(url: "http://127.0.0.1:\(server.port)/mcp", headers: nil), enabled: true
        ))
    }

    /// LocalMind only knew to begin with `initialize`, which these refuse.
    func testAServerWithoutInitializeIsConnectedAndItsToolsRun() async throws {
        let client = try client(supported: MCPStateless.version)
        try await client.connect()
        guard case .connected(let info, _) = await client.connectionState else { return XCTFail("not connected") }
        XCTAssertEqual(info.name, "modern")

        let tools = try await client.listTools()
        XCTAssertEqual(tools.map(\.name), ["sql"], "the tool with an invalid mark is left out")
        let result = try await client.callTool(name: "sql", arguments: ["region": "eu"])
        XCTAssertEqual(result.compactMap(\.text), ["ran in eu"])
        await client.disconnect()
    }

    func testAServerOnAYetNewerVersionSaysSo() async throws {
        let client = try client(supported: "2031-01-01")
        do {
            try await client.connect()
            XCTFail("connected")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("2031-01-01"), error.localizedDescription)
        }
    }

    /// Such a server refuses `initialize` with something unhelpful; asked
    /// that way first, it never said that a sign-in was all it wanted.
    func testAServerThatWantsASignInSaysSo() async throws {
        let server = try ScriptedHTTPServer(handler: { _, _, body in
            guard body.contains("server/discover") || body.contains("server\\/discover") else {
                return Self.reply(400, #"{"error":{"message":"Missing MCP-Protocol-Version header"}}"#)
            }
            return "HTTP/1.1 401 Unauthorized\r\nWWW-Authenticate: Bearer scope=\"notes\"\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        })
        try server.start()
        self.server = server
        let name = "Locked \(UUID().uuidString)"
        let client = MCPClient(config: MCPServerConfig(
            name: name, transport: .http(url: "http://127.0.0.1:\(server.port)/mcp", headers: nil), enabled: true
        ))
        do {
            try await client.connect()
            XCTFail("connected")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("sign in"), error.localizedDescription)
        }
        let challenge = await MCPOAuthService.shared.challenges[name]
        XCTAssertEqual(challenge?.scopes, ["notes"])
        await MCPOAuthService.shared.forget(serverName: name)
    }

    /// An older server's own complaint is what's shown, not our second try.
    func testAnOlderServersRefusalIsKept() async throws {
        let server = try ScriptedHTTPServer(handler: { _, _, body in
            Self.reply(400, body.contains("server/discover") ? #"{"error":"what?"}"# : #"{"error":{"message":"Set your API key first"}}"#)
        })
        try server.start()
        self.server = server
        let client = MCPClient(config: MCPServerConfig(
            name: "Older \(UUID().uuidString)",
            transport: .http(url: "http://127.0.0.1:\(server.port)/mcp", headers: nil), enabled: true
        ))
        do {
            try await client.connect()
            XCTFail("connected")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Set your API key first"), error.localizedDescription)
        }
    }
}
