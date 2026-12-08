//
//  MCPStdioTransportTests.swift
//  LocalMindTests
//
//  The stdio MCP client against a scripted server process — a few lines of
//  Python standing in for a real MCP server, so the timing-sensitive paths
//  (silent servers, server-initiated requests) run in seconds and without
//  npm or the network.
//
//  These exist because the live filesystem-server tests took fifteen
//  minutes to fail: the client advertised `roots` support, the server asked
//  for them, nothing answered, and requests stalled behind that.
//

import XCTest
@testable import LocalMind

final class MCPStdioTransportTests: XCTestCase {

    private var scriptDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let found = (try? MCPClient.resolveExecutable("python3")) != nil
        try XCTSkipUnless(found, "python3 not on PATH — skipping scripted stdio server tests")
        scriptDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalMindFakeMCP-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scriptDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        if let scriptDir { try? FileManager.default.removeItem(at: scriptDir) }
        super.tearDown()
    }

    /// A minimal MCP server. Modes:
    ///  - silent:  completes the handshake, then never answers anything.
    ///  - asks:    after `initialized`, sends the client a request of its own
    ///             (`ping`, and `roots/list` if the client claimed roots) and
    ///             won't serve tools/list until every one is answered — the
    ///             way the official filesystem server behaves.
    ///  - normal:  answers tools/list immediately.
    /// Every line the server receives is appended to `received.log`.
    private func fakeServer(mode: String) throws -> MCPClient {
        let script = scriptDir.appendingPathComponent("server.py")
        let log = scriptDir.appendingPathComponent("received.log")
        try """
        import sys, json
        mode = sys.argv[1]
        log = open(sys.argv[2], "a")
        waiting = set()
        deferred = []
        client_roots = False
        def send(obj):
            sys.stdout.write(json.dumps(obj) + "\\n"); sys.stdout.flush()
        def tools_reply(req_id):
            send({"jsonrpc": "2.0", "id": req_id, "result": {"tools": [
                {"name": "echo", "description": "Echo", "inputSchema": {"type": "object"}}]}})
        for line in sys.stdin:
            log.write(line); log.flush()
            msg = json.loads(line)
            method = msg.get("method")
            if method == "initialize":
                client_roots = "roots" in msg.get("params", {}).get("capabilities", {})
                send({"jsonrpc": "2.0", "id": msg["id"], "result": {
                    "protocolVersion": "2024-11-05", "capabilities": {"tools": {}},
                    "serverInfo": {"name": "fake", "version": "1"}}})
            elif method == "notifications/initialized" and mode == "asks":
                send({"jsonrpc": "2.0", "id": "srv-ping", "method": "ping"}); waiting.add("srv-ping")
                if client_roots:
                    send({"jsonrpc": "2.0", "id": "srv-roots", "method": "roots/list"}); waiting.add("srv-roots")
            elif method is None and "id" in msg:
                waiting.discard(msg["id"])
                if not waiting:
                    for req_id in deferred: tools_reply(req_id)
                    deferred = []
            elif method == "tools/list":
                if mode == "silent":
                    continue
                if waiting:
                    deferred.append(msg["id"])
                else:
                    tools_reply(msg["id"])
        """.write(to: script, atomically: true, encoding: .utf8)

        let config = MCPServerConfig(
            name: "Fake",
            transport: .stdio(command: "python3", args: ["-I", "-u", script.path, mode, log.path], env: nil),
            enabled: true
        )
        return MCPClient(config: config)
    }

    private var receivedLines: [[String: Any]] {
        let log = scriptDir.appendingPathComponent("received.log")
        let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        return text.split(separator: "\n").compactMap {
            try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
        }
    }

    func testManyConnectionsInARowAllHandshake() async throws {
        // The live filesystem tests failed intermittently on the handshake
        // itself — a reply the server had sent never reached the client.
        // Timing-dependent, so: many connections, each with a short bound.
        var failures: [String] = []
        for attempt in 1...25 {
            let client = try fakeServer(mode: "normal")
            await client.setInitializeTimeout(4)
            do {
                try await client.connect()
                let tools = try await client.listTools()
                if tools.isEmpty { failures.append("#\(attempt): no tools") }
            } catch {
                failures.append("#\(attempt): \(error.localizedDescription.prefix(80))")
            }
            await client.disconnect()
        }
        XCTAssertEqual(failures, [], "\(failures.count) of 25 connections failed")
    }

    func testASilentServerTimesOutOnSchedule() async throws {
        let client = try fakeServer(mode: "silent")
        await client.setInitializeTimeout(10)
        try await client.connect()
        await client.setRequestTimeout(2)
        defer { Task { await client.disconnect() } }

        let started = Date()
        do {
            _ = try await client.listTools()
            XCTFail("a server that never answers must not produce tools")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Timed out"), "got: \(error.localizedDescription)")
        }
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertLessThan(elapsed, 6, "a 2s timeout fired after \(elapsed)s — something is holding the client")
    }

    func testServerInitiatedRequestsAreAnswered() async throws {
        let client = try fakeServer(mode: "asks")
        try await client.connect()
        await client.setRequestTimeout(5)
        defer { Task { await client.disconnect() } }

        // The server withholds tools/list until its own requests are answered.
        let started = Date()
        let tools = try await client.listTools()
        XCTAssertEqual(tools.map(\.name), ["echo"])
        XCTAssertLessThan(Date().timeIntervalSince(started), 3,
                          "tools/list should be prompt once the server's requests are answered")

        let replies = receivedLines.filter { $0["method"] == nil && $0["id"] as? String != nil }
        let ping = replies.first { $0["id"] as? String == "srv-ping" }
        XCTAssertNotNil(ping?["result"], "a server ping must get a result back")
    }

    func testClientDoesNotClaimRootsItCannotServe() async throws {
        // LocalMind has no notion of workspace roots. Claiming support made
        // the filesystem server ask for them and stall until it gave up.
        let client = try fakeServer(mode: "normal")
        try await client.connect()
        defer { Task { await client.disconnect() } }

        let initialize = try XCTUnwrap(receivedLines.first { $0["method"] as? String == "initialize" })
        let capabilities = (initialize["params"] as? [String: Any])?["capabilities"] as? [String: Any] ?? [:]
        XCTAssertNil(capabilities["roots"], "advertised roots: \(capabilities)")
    }

    func testUnknownServerRequestGetsMethodNotFound() async throws {
        // Anything the client doesn't implement must still be answered —
        // with an error — or the server waits on it.
        let client = try fakeServer(mode: "normal")
        try await client.connect()
        defer { Task { await client.disconnect() } }

        await client.handleIncomingLineForTesting(#"{"jsonrpc":"2.0","id":77,"method":"sampling/createMessage","params":{}}"#)
        try await Task.sleep(for: .milliseconds(300))

        let reply = try XCTUnwrap(receivedLines.first { ($0["id"] as? Int) == 77 && $0["method"] == nil })
        let error = try XCTUnwrap(reply["error"] as? [String: Any])
        XCTAssertEqual(error["code"] as? Int, -32601)
    }
}

final class LineSplitterTests: XCTestCase {

    func testLinesSpanningReadsAreReassembled() {
        let splitter = LineSplitter()
        XCTAssertEqual(splitter.append(Data(#"{"id":1,"res"#.utf8)), [])
        XCTAssertEqual(splitter.append(Data("ult\":{}}\n{\"id\":2}\n{\"par".utf8)), [#"{"id":1,"result":{}}"#, #"{"id":2}"#])
        XCTAssertEqual(splitter.flush(), #"{"par"#)
        XCTAssertNil(splitter.flush())
    }

    func testCRLFIsTrimmed() {
        let splitter = LineSplitter()
        XCTAssertEqual(splitter.append(Data("a\r\nb\n".utf8)), ["a", "b"])
    }

    func testMultiByteCharacterSplitAcrossReadsSurvives() {
        // "é" is two bytes; a read boundary between them must not corrupt it.
        let bytes = Array("café\n".utf8)
        let splitter = LineSplitter()
        XCTAssertEqual(splitter.append(Data(bytes[0..<4])), [])
        XCTAssertEqual(splitter.append(Data(bytes[4...])), ["café"])
    }

    func testEmptyLinesArePreserved() {
        let splitter = LineSplitter()
        XCTAssertEqual(splitter.append(Data("\n\nx\n".utf8)), ["", "", "x"])
    }
}
