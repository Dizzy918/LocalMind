//
//  MCPServiceTests.swift
//  LocalMindTests
//
//  MCPService with servers added, against a scripted HTTP MCP server: the
//  names tools are offered under, where a call goes, and what's remembered
//  of a server once it's gone.
//

import XCTest
@testable import LocalMind

@MainActor
final class MCPServiceTests: XCTestCase {

    private var testDir: URL!
    private var suiteName = ""
    private var defaults: UserDefaults!
    private var service: MCPService!
    private var servers: [ScriptedHTTPServer] = []

    override func setUp() {
        super.setUp()
        testDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalMindMCPService-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: testDir, withIntermediateDirectories: true)
        suiteName = "LocalMindMCPService-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        service = makeService()
    }

    override func tearDown() {
        servers.forEach { $0.stop() }
        servers = []
        service = nil
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: testDir)
        super.tearDown()
    }

    private func makeService() -> MCPService {
        let service = MCPService(dataStore: DataStore(baseDirectoryOverride: testDir), defaults: defaults)
        // Prompts stay in-window; no alert blocks the run.
        service.approvalPresenters = 1
        return service
    }

    /// One saved server this version can't read used to lose all of them.
    func testOneDamagedServerLeavesTheOthersListed() throws {
        let good = MCPServerConfig(name: "Notes", transport: .http(url: "http://127.0.0.1:1/mcp", headers: nil), enabled: false)
        let entry = try XCTUnwrap(String(data: JSONEncoder().encode(good), encoding: .utf8))
        let saved = Data("[{\"name\": \"Odd\", \"enabled\": true, \"transport\": {\"type\": \"carrier-pigeon\"}}, \(entry)]".utf8)
        defaults.set(saved, forKey: "mcpServerConfigs")
        XCTAssertEqual(makeService().allConfigs, [good])
        XCTAssertEqual(defaults.data(forKey: "mcpServerConfigs.unreadable"), saved)
    }

    /// A server offering `tools`, each answering "<label>:<tool>".
    private func config(_ name: String, tools: [String], label: String? = nil) throws -> MCPServerConfig {
        let label = label ?? name
        let server = try ScriptedHTTPServer(handler: { _, _, body in
            guard let message = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any],
                  let id = message["id"] as? Int else {
                return "HTTP/1.1 202 Accepted\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            }
            let result: [String: Any]
            switch message["method"] as? String {
            case "initialize":
                result = ["protocolVersion": "2024-11-05", "capabilities": ["tools": [String: Any]()],
                          "serverInfo": ["name": "scripted", "version": "1"]]
            case "tools/list":
                result = ["tools": tools.map { ["name": $0, "description": $0, "inputSchema": ["type": "object"]] as [String: Any] }]
            case "tools/call":
                let tool = (message["params"] as? [String: Any])?["name"] as? String ?? "?"
                result = ["content": [["type": "text", "text": "\(label):\(tool)"]]]
            default:
                result = [:]
            }
            let reply = (try? JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "result": result])) ?? Data()
            return ScriptedHTTPServer.json(String(decoding: reply, as: UTF8.self))
        })
        try server.start()
        servers.append(server)
        return MCPServerConfig(name: name, transport: .http(url: "http://127.0.0.1:\(server.port)/mcp", headers: nil), enabled: true)
    }

    private var toolNames: [String] { service.availableTools.map(\.name) }

    private func call(_ tool: String) async throws -> String {
        try await service.callTool(name: tool, arguments: [:]).compactMap(\.text).joined()
    }

    func testToolsAreOfferedInTheOrderServersWereAdded() async throws {
        for name in ["Zebra", "Apple", "Mango", "Banana"] {
            await service.addServer(try config(name, tools: ["b", "a"]))
        }
        let expected = ["zebra__b", "zebra__a", "apple__b", "apple__a", "mango__b", "mango__a", "banana__b", "banana__a"]
        XCTAssertEqual(toolNames, expected)
        await service.refreshTools()
        XCTAssertEqual(toolNames, expected)
        XCTAssertEqual(service.toolCount(for: "Mango"), 2)
        await service.disconnectAll()
    }

    /// One that never answered used to keep the others' tools away until it
    /// was given up on.
    func testASilentServerHoldsUpNobodyElse() async throws {
        await service.addServer(try config("Quick", tools: ["a"]))
        let silent = try ScriptedHTTPServer(handler: { _, _, body in
            guard let message = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any],
                  let id = message["id"] as? Int else { return "HTTP/1.1 202 Accepted\r\nContent-Length: 0\r\n\r\n" }
            guard message["method"] as? String == "initialize" else {
                if message["method"] as? String == "tools/list" { Thread.sleep(forTimeInterval: 4) }
                return ScriptedHTTPServer.json("{}", status: 400)
            }
            return ScriptedHTTPServer.json(#"{"jsonrpc":"2.0","id":\#(id),"result":{"protocolVersion":"2025-11-25","capabilities":{"tools":{}},"serverInfo":{"name":"s","version":"1"}}}"#)
        })
        try silent.start()
        servers.append(silent)
        let slow = MCPServerConfig(name: "Silent", transport: .http(url: "http://127.0.0.1:\(silent.port)/mcp", headers: nil), enabled: true)
        let adding = Task { await service.addServer(slow) }
        try await Task.sleep(for: .milliseconds(300))
        let start = Date()
        await service.addServer(try config("Later", tools: ["b"]))
        XCTAssertEqual(toolNames, ["quick__a", "later__b"])
        await service.setToolEnabled(false, server: "Quick", tool: "a")
        XCTAssertEqual(toolNames, ["later__b"])
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
        await adding.value
        await service.disconnectAll()
    }

    func testACallReachesTheRightServerUnderTheToolsOwnName() async throws {
        defaults.set(false, forKey: "mcpRequireApproval")
        await service.addServer(try config("My Notes", tools: ["pages.read"], label: "first"))
        await service.addServer(try config("my-notes", tools: ["pages.read"], label: "second"))

        let names = toolNames
        XCTAssertEqual(names.count, 2)
        XCTAssertEqual(Set(names).count, 2, "two servers, two names")
        let first = try await call(names[0])
        let second = try await call(names[1])
        XCTAssertEqual(first, "first:pages.read")
        XCTAssertEqual(second, "second:pages.read")
        XCTAssertEqual(service.auditLog.count, 2)
        await service.disconnectAll()
    }

    func testAModelsCallsAreEachAnsweredInOrder() async throws {
        defaults.set(false, forKey: "mcpRequireApproval")
        await service.addServer(try config("Files", tools: ["read"]))
        let manager = AIServiceManager(defaults: defaults)
        manager.setMCPService(service)

        let results = await manager.runToolCalls([
            AIToolCall(id: "1", name: "files__read", arguments: "{\"path\":\"a.txt\"}"),
            AIToolCall(id: "2", name: "files__read", arguments: "{\"path\":"),
            AIToolCall(id: "3", name: "files__gone", arguments: "{}"),
            AIToolCall(id: "4", name: "files__read", arguments: "")
        ])
        XCTAssertEqual(results.map(\.toolCallId), ["1", "2", "3", "4"])
        XCTAssertEqual(results.map(\.isError), [false, true, true, false])
        XCTAssertEqual(results[0].content, "Files:read")
        XCTAssertTrue(results[1].content.contains("valid JSON"))
        XCTAssertEqual(service.auditLog.count, 3, "unreadable arguments never reach the tool")
        await service.disconnectAll()
    }

    /// Ollama drops the oldest messages to fit its window, so a whole page
    /// from a tool pushed out the question it was fetched for.
    func testALongToolResultReachesTheModelCutAndTheTranscriptWhole() async throws {
        defaults.set(false, forKey: "mcpRequireApproval")
        let page = String(repeating: "A long page of text. ", count: 3000)
        await service.addServer(try config("Web", tools: ["fetch"], label: page))
        let manager = AIServiceManager(defaults: defaults)
        manager.setMCPService(service)
        let mock = MockAIService()
        mock.scriptedRounds = [
            [.toolCalls([AIToolCall(id: "1", name: "web__fetch", arguments: "{}")])],
            [.text("Done.")]
        ]

        let outcome = try await manager.streamChatWithTools(
            service: mock,
            messages: [ChatMessage(role: .user, content: "What does it say?")],
            systemPrompt: "s",
            modelOverride: nil,
            parameters: AIParameters(contextLength: 4096),
            tools: manager.tools(for: nil),
            onDelta: { _ in }
        )
        let sent = try XCTUnwrap(mock.streamCalls.last?.messageContents)
        XCTAssertEqual(sent.first, "What does it say?")
        XCTAssertLessThan(sent.reduce(0) { $0 + TokenEstimator.estimate($1) }, 4096)
        XCTAssertEqual(outcome.toolRuns.first?.result, "\(page):fetch")
        await service.disconnectAll()
    }

    func testAToolTurnedOffIsNotOffered() async throws {
        await service.addServer(try config("Files", tools: ["read", "write"]))
        await service.setToolEnabled(false, server: "Files", tool: "write")
        XCTAssertEqual(toolNames, ["files__read"])

        // Remembered by the next launch.
        XCTAssertFalse(makeService().isToolEnabled(server: "Files", tool: "write"))
        await service.setToolEnabled(true, server: "Files", tool: "write")
        XCTAssertEqual(toolNames, ["files__read", "files__write"])
        await service.disconnectAll()
    }

    func testARemovedServersApprovalsGoWithIt() async throws {
        defaults.set(["": ["notes__read", "other__read"]], forKey: "mcpAutoApprovedToolsByProfile")
        service = makeService()
        await service.addServer(try config("Notes", tools: ["read"]))
        await service.addServer(try config("Other", tools: ["read"]))
        XCTAssertEqual(service.toolNamesNotRequiringApproval, ["notes__read", "other__read"])

        let notes = try XCTUnwrap(service.allConfigs.first { $0.name == "Notes" })
        await service.removeServer(notes)
        XCTAssertEqual(toolNames, ["other__read"])

        // Another server under the old name has to ask.
        await service.addServer(try config("Notes", tools: ["read"]))
        XCTAssertEqual(service.toolNamesNotRequiringApproval, ["other__read"])
        XCTAssertEqual(makeService().approvedToolCount, 1)
        await service.disconnectAll()
    }

    func testPointingAServerElsewhereForgetsItsApprovals() async throws {
        defaults.set(["": ["notes__read"]], forKey: "mcpAutoApprovedToolsByProfile")
        service = makeService()
        var notes = try config("Notes", tools: ["read"])
        await service.addServer(notes)

        // The same place with a new header is the same server.
        guard case .http(let url, _) = notes.transport else { return XCTFail("an HTTP server") }
        notes.transport = .http(url: url, headers: ["X-Team": "a"])
        await service.addServer(notes)
        XCTAssertEqual(service.toolNamesNotRequiringApproval, ["notes__read"])

        await service.addServer(try config("Notes", tools: ["read"]))
        XCTAssertEqual(service.allConfigs.count, 1)
        XCTAssertEqual(service.toolNamesNotRequiringApproval, [])
        await service.disconnectAll()
    }

    func testServersAreRememberedAndCanBeSwitchedOff() async throws {
        let files = try config("Files", tools: ["read"])
        await service.addServer(files)
        guard case .connected = service.connectionStates["Files"] else { return XCTFail("not connected") }
        await service.toggleServer(files)
        XCTAssertEqual(toolNames, [])

        let relaunched = makeService()
        XCTAssertEqual(relaunched.allConfigs.map(\.name), ["Files"])
        XCTAssertEqual(relaunched.allConfigs.map(\.enabled), [false])
    }

    func testCallingAToolNoServerHasFails() async {
        do {
            _ = try await call("nobody__tool")
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(service.auditLog.last?.status, .error)
        }
    }
}
