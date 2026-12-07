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

final class MCPHTTPSessionTests: XCTestCase {

    /// A minimal Streamable HTTP MCP server. Each initialize opens a new
    /// session; calling the `restart` tool forgets every session, the way a
    /// restarted server would, so the next request with the old session id
    /// gets a 404. It prints its port on its first line.
    private static let serverScript = #"""
    import json, sys
    from http.server import BaseHTTPRequestHandler, HTTPServer

    state = {"session": None, "inits": 0}

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def reply(self, status, obj=None, session=None):
            body = b"" if obj is None else json.dumps(obj).encode()
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            if session:
                self.send_header("Mcp-Session-Id", session)
            self.end_headers()
            self.wfile.write(body)

        def do_POST(self):
            length = int(self.headers.get("Content-Length", "0"))
            msg = json.loads(self.rfile.read(length) or b"{}")
            method, rid = msg.get("method"), msg.get("id")
            if method == "initialize":
                state["inits"] += 1
                state["session"] = "s%d" % state["inits"]
                return self.reply(200, {"jsonrpc": "2.0", "id": rid, "result": {
                    "protocolVersion": "2024-11-05", "capabilities": {"tools": {}},
                    "serverInfo": {"name": "scripted-http", "version": "1"}}},
                    session=state["session"])
            if self.headers.get("Mcp-Session-Id") != state["session"]:
                return self.reply(404, {"jsonrpc": "2.0", "error": {"code": -32001, "message": "Session not found"}})
            if rid is None:
                return self.reply(202)
            if method == "tools/call":
                name = msg["params"]["name"]
                if name == "restart":
                    state["session"] = None
                text = "inits=%d" % state["inits"] if name == "count" else "ok"
                return self.reply(200, {"jsonrpc": "2.0", "id": rid, "result": {
                    "content": [{"type": "text", "text": text}]}})
            return self.reply(200, {"jsonrpc": "2.0", "id": rid, "result": {}})

    server = HTTPServer(("127.0.0.1", 0), Handler)
    print(server.server_address[1], flush=True)
    server.serve_forever()
    """#

    private var scriptDir: URL!
    private var serverProcess: Process?

    override func setUpWithError() throws {
        try super.setUpWithError()
        let python = "/usr/bin/python3"
        guard FileManager.default.isExecutableFile(atPath: python) else {
            throw XCTSkip("python3 isn't available to run the scripted server")
        }
        let probe = Process()
        probe.executableURL = URL(fileURLWithPath: python)
        probe.arguments = ["-c", "import http.server"]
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
            .appendingPathComponent("LocalMindMCPHTTP-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scriptDir, withIntermediateDirectories: true)
        try Self.serverScript.write(to: scriptDir.appendingPathComponent("server.py"), atomically: true, encoding: .utf8)
    }

    override func tearDownWithError() throws {
        serverProcess?.terminate()
        serverProcess?.waitUntilExit()
        if let scriptDir { try? FileManager.default.removeItem(at: scriptDir) }
        try super.tearDownWithError()
    }

    /// Starts the scripted server and returns the port it listens on.
    private func startServer() async throws -> Int {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-u", scriptDir.appendingPathComponent("server.py").path]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        try process.run()
        serverProcess = process
        for await line in PipeLines.stream(from: out.fileHandleForReading) {
            if let port = Int(line.trimmingCharacters(in: .whitespaces)) { return port }
        }
        throw XCTSkip("the scripted HTTP server didn't start")
    }

    private func connect(port: Int) async throws -> MCPClient {
        let config = MCPServerConfig(
            name: "Scripted HTTP \(UUID().uuidString)",
            transport: .http(url: "http://127.0.0.1:\(port)/mcp", headers: nil),
            enabled: true
        )
        let client = MCPClient(config: config)
        try await client.connect()
        return client
    }

    func testRequestAfterTheServerForgetsTheSessionStartsANewOne() async throws {
        let port = try await startServer()
        let client = try await connect(port: port)

        _ = try await client.callTool(name: "restart", arguments: [:])
        // The old session is gone; this used to fail with "HTTP 404".
        let after = try await client.callTool(name: "count", arguments: [:])
        XCTAssertEqual(after.compactMap(\.text), ["inits=2"])

        // And the new session keeps working.
        let again = try await client.callTool(name: "count", arguments: [:])
        XCTAssertEqual(again.compactMap(\.text), ["inits=2"])
        await client.disconnect()
    }
}
