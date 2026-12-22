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
