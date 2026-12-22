//
//  MCPApprovalTests.swift
//  LocalMindTests
//
//  The tool-approval prompt: answered in order, and withdrawn when the
//  answer that asked for it is stopped.
//

import XCTest
@testable import LocalMind

@MainActor
final class MCPApprovalTests: XCTestCase {

    private var testDir: URL!
    private var service: MCPService!
    private var savedRequirement: Any?

    override func setUp() {
        super.setUp()
        testDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalMindApproval-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: testDir, withIntermediateDirectories: true)
        savedRequirement = UserDefaults.standard.object(forKey: "mcpRequireApproval")
        UserDefaults.standard.set(true, forKey: "mcpRequireApproval")
        service = MCPService(dataStore: DataStore(baseDirectoryOverride: testDir))
        // A chat view is "on screen", so prompts stay in-window and no
        // standalone alert blocks the test run.
        service.approvalPresenters = 1
    }

    override func tearDown() {
        if let savedRequirement {
            UserDefaults.standard.set(savedRequirement, forKey: "mcpRequireApproval")
        } else {
            UserDefaults.standard.removeObject(forKey: "mcpRequireApproval")
        }
        try? FileManager.default.removeItem(at: testDir)
        service = nil
        super.tearDown()
    }

    /// A tool name no real "always allow" list contains.
    private func toolName() -> String { "test_tool_\(UUID().uuidString)" }

    private func waitForPrompt(timeout: TimeInterval = 2) async {
        let start = Date()
        while service.pendingApproval == nil, Date().timeIntervalSince(start) < timeout {
            await Task.yield()
        }
    }

    func testAllowingRunsTheTool() async {
        let ask = Task { await service.requestApproval(toolName: toolName(), serverName: "s", arguments: [:]) }
        await waitForPrompt()
        service.pendingApproval?.respond(.allowOnce)
        let approved = await ask.value
        XCTAssertTrue(approved)
        XCTAssertNil(service.pendingApproval)
    }

    func testAlwaysAllowAnswersTheSameToolsWaitingCalls() async {
        let tool = toolName()
        let first = Task { await service.requestApproval(toolName: tool, serverName: "s", arguments: [:]) }
        await waitForPrompt()
        let second = Task { await service.requestApproval(toolName: tool, serverName: "s", arguments: [:]) }
        try? await Task.sleep(nanoseconds: 50_000_000)
        service.pendingApproval?.respond(.allowAlways)
        let answers = await [first.value, second.value]
        XCTAssertEqual(answers, [true, true])
        XCTAssertNil(service.pendingApproval)
    }

    func testAPreviewSaysHowMuchItLeavesOut() {
        XCTAssertEqual(MCPService.previewArguments(["path": "/tmp/a"]), #"{"path":"/tmp/a"}"#)
        let long = MCPService.previewArguments(["c": String(repeating: "x", count: 600)])
        XCTAssertTrue(long.hasSuffix("x… (108 more characters)"), long)
    }

    func testThePromptNamesTheToolAndItsArgumentsPlainly() {
        let arguments: [String: Any] = ["to": "Kyoto", "from": "Tokyo", "seats": 2, "quiet": true, "via": ["Nagoya"], "note": ""]
        XCTAssertEqual(MCPService.readableArguments(arguments), """
        from: Tokyo
        note: (empty)
        quiet: true
        seats: 2
        to: Kyoto
        via: ["Nagoya"]
        """)
        XCTAssertEqual(MCPService.readableArguments([:]), "No arguments.")
        let request = MCPToolApprovalRequest(toolName: "trains__find_trains", serverName: "Trains", argumentsPreview: "from: Tokyo") { _ in }
        XCTAssertEqual(request.message, "Trains wants to run “find_trains”.\n\nfrom: Tokyo")
    }

    func testTextInAnArgumentCantPassForAnotherOne() {
        XCTAssertEqual(MCPService.readableArguments(["command": "ls\npath: /tmp", "a\nb": "1"]), "a b: 1\ncommand: ls\n    path: /tmp")
        let long = MCPService.readableArguments(["c": String(repeating: "x", count: 600)])
        XCTAssertTrue(long.hasSuffix("x… (103 more characters)"), long)
    }

    func testAToolsOwnNameHasNoServerPrefix() {
        XCTAssertEqual(MCPService.displayName(ofTool: "my-files__read__all"), "read__all")
        XCTAssertEqual(MCPService.displayName(ofTool: "search_web"), "search_web")
        XCTAssertEqual(MCPService.displayName(ofTool: "__init"), "__init")
        XCTAssertEqual(MCPService.displayName(ofTool: "files__"), "files__")
    }

    func testAlwaysAllowHoldsOnlyForTheProfileThatChoseIt() async {
        let savedProfile = UserDefaults.standard.string(forKey: "activeProfileID")
        defer {
            if let savedProfile {
                UserDefaults.standard.set(savedProfile, forKey: "activeProfileID")
            } else {
                UserDefaults.standard.removeObject(forKey: "activeProfileID")
            }
        }
        let alice = UUID().uuidString, bob = UUID().uuidString
        let tool = toolName()

        UserDefaults.standard.set(alice, forKey: "activeProfileID")
        let ask = Task { await service.requestApproval(toolName: tool, serverName: "s", arguments: [:]) }
        await waitForPrompt()
        service.pendingApproval?.respond(.allowAlways)
        let firstAnswer = await ask.value
        XCTAssertTrue(firstAnswer)
        let unprompted = await service.requestApproval(toolName: tool, serverName: "s", arguments: [:])
        XCTAssertTrue(unprompted, "Alice isn't asked again")

        UserDefaults.standard.set(bob, forKey: "activeProfileID")
        XCTAssertEqual(service.approvedToolCount, 0)
        let bobAsks = Task { await service.requestApproval(toolName: tool, serverName: "s", arguments: [:]) }
        await waitForPrompt()
        XCTAssertNotNil(service.pendingApproval, "Bob is asked")
        service.pendingApproval?.respond(.deny)
        let bobAnswer = await bobAsks.value
        XCTAssertFalse(bobAnswer)

        UserDefaults.standard.set(alice, forKey: "activeProfileID")
        XCTAssertEqual(service.approvedToolCount, 1)
        service.resetApprovedTools()
        XCTAssertEqual(service.approvedToolCount, 0)
    }

    func testOnlyAClickAllowsAToolOverOtherApps() {
        let request = MCPToolApprovalRequest(toolName: "files__write", serverName: "Files", argumentsPreview: "{}") { _ in }
        XCTAssertFalse(request.message.contains("says"), "nothing is said for a server that doesn't")
        let alert = MCPService.approvalAlert(for: request)
        XCTAssertEqual(alert.buttons.map(\.title), ["Allow once", "Always allow this tool", "Deny"])
        XCTAssertFalse(alert.buttons.contains { $0.keyEquivalent == "\r" }, "Return typed in another app isn't an answer")
        XCTAssertEqual(alert.buttons.last?.keyEquivalent, "\u{1b}")
    }

    func testStoppingTheAnswerWithdrawsItsPrompt() async {
        let ask = Task { await service.requestApproval(toolName: toolName(), serverName: "s", arguments: [:]) }
        await waitForPrompt()
        XCTAssertNotNil(service.pendingApproval)

        ask.cancel()
        let approved = await ask.value
        XCTAssertFalse(approved, "a stopped answer's tool call must not be approved")

        let start = Date()
        while service.pendingApproval != nil, Date().timeIntervalSince(start) < 2 {
            await Task.yield()
        }
        XCTAssertNil(service.pendingApproval, "the prompt must not stay on screen")
    }

    func testAnAlreadyStoppedAnswerIsNotPrompted() async {
        let ask = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await service.requestApproval(toolName: toolName(), serverName: "s", arguments: [:])
        }
        let approved = await ask.value
        XCTAssertFalse(approved)
        XCTAssertNil(service.pendingApproval)
    }

    func testWithdrawingAQueuedPromptLeavesTheCurrentOne() async {
        let first = Task { await service.requestApproval(toolName: toolName(), serverName: "s", arguments: [:]) }
        await waitForPrompt()
        let shownID = service.pendingApproval?.id

        let second = Task { await service.requestApproval(toolName: toolName(), serverName: "s", arguments: [:]) }
        for _ in 0..<20 { await Task.yield() }
        second.cancel()
        let secondApproved = await second.value
        XCTAssertFalse(secondApproved)
        XCTAssertEqual(service.pendingApproval?.id, shownID, "withdrawing a queued prompt must not skip the one showing")

        service.pendingApproval?.respond(.allowOnce)
        let firstApproved = await first.value
        XCTAssertTrue(firstApproved)
        XCTAssertNil(service.pendingApproval, "nothing should be left queued")
    }

    func testQueuedPromptsAreShownInTurn() async {
        let first = Task { await service.requestApproval(toolName: toolName(), serverName: "s", arguments: [:]) }
        await waitForPrompt()
        let second = Task { await service.requestApproval(toolName: toolName(), serverName: "s", arguments: [:]) }
        for _ in 0..<20 { await Task.yield() }

        let firstID = service.pendingApproval?.id
        service.pendingApproval?.respond(.deny)
        let firstApproved = await first.value
        XCTAssertFalse(firstApproved)

        XCTAssertNotNil(service.pendingApproval)
        XCTAssertNotEqual(service.pendingApproval?.id, firstID)
        service.pendingApproval?.respond(.allowOnce)
        let secondApproved = await second.value
        XCTAssertTrue(secondApproved)
    }

    /// Hints are the server's word, so the prompt says whose they are.
    func testThePromptSaysWhatTheToolDoes() throws {
        func tool(_ extra: String) throws -> MCPTool {
            try JSONDecoder().decode(MCPTool.self, from: Data(#"{"name":"rm","inputSchema":{"type":"object"}\#(extra)}"#.utf8))
        }
        func message(_ tool: MCPTool) -> String {
            MCPToolApprovalRequest(toolName: "files__rm", serverName: "Files", argumentsPreview: "path: /a", tool: tool) { _ in }.message
        }
        let deletes = try tool(#","description":"\nRemoves a file. Use it with care.\nMore.","annotations":{"destructiveHint":true}"#)
        XCTAssertEqual(message(deletes), """
            Files wants to run “rm”.
            Its description: “Removes a file.”
            Files says it can delete or overwrite things.

            path: /a
            """)
        // A tool that only reads can't destroy, whatever the other hint says.
        XCTAssertEqual(try tool(#","annotations":{"readOnlyHint":true,"destructiveHint":true}"#).effect, .onlyReads)
        XCTAssertNil(try tool(#","annotations":{"readOnlyHint":false}"#).effect)
        XCTAssertNil(try tool(#","annotations":"none""#).effect, "a malformed hint doesn't lose the tool")
        XCTAssertNil(try tool("").summary)
        let long = MCPTool(name: "a", description: String(repeating: "word ", count: 100), inputSchema: AnyCodable([String: Any]()))
        XCTAssertEqual(long.summary?.count, 161)
    }
}
