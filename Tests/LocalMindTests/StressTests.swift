//
//  StressTests.swift
//  LocalMindTests
//
//  Deterministic stress and race tests for the paths that only misbehave
//  under load or bad timing: the backend health poll, in-flight request
//  accounting under heavy concurrency, the MCP approval queue when requests
//  are cancelled, and vision-model detection.
//
//  None of these need a live model. The live BackendHealthTests call
//  setServiceForTesting, which stops the poll, so they can't observe the
//  poll at all — these drive single poll ticks directly instead.
//

import XCTest
@testable import LocalMind

// MARK: - Test double

/// A backend whose health probe is scriptable: it can be made to fail, to
/// take a while, and it counts how often it was asked.
final class ProbeService: AIServiceProtocol, @unchecked Sendable {
    let backendName = "Probe"
    let backend: AIBackend = .ollama

    private let lock = NSLock()
    private var _available = true
    private var _probeDelay: Duration = .zero
    private var _probeCount = 0

    var available: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _available }
        set { lock.lock(); _available = newValue; lock.unlock() }
    }
    var probeDelay: Duration {
        get { lock.lock(); defer { lock.unlock() }; return _probeDelay }
        set { lock.lock(); _probeDelay = newValue; lock.unlock() }
    }
    var probeCount: Int {
        lock.lock(); defer { lock.unlock() }; return _probeCount
    }

    func checkAvailability() async -> Bool {
        let (delay, result) = lock.withLock {
            _probeCount += 1
            return (_probeDelay, _available)
        }
        if delay > .zero { try? await Task.sleep(for: delay) }
        return result
    }

    func streamChat(messages: [ChatMessage], systemPrompt: String?, modelOverride: String?, parameters: AIParameters?, tools: [AITool]?) -> AsyncThrowingStream<AIStreamChunk, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(.text("ok"))
            continuation.yield(.done)
            continuation.finish()
        }
    }

    func generateOnce(prompt: String, systemPrompt: String?, modelOverride: String?, parameters: AIParameters?, tools: [AITool]?) async throws -> String {
        "ok"
    }
}

// MARK: - Health poll

@MainActor
final class HealthPollStressTests: XCTestCase {

    private var manager: AIServiceManager!
    private var probe: ProbeService!
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        // An isolated settings suite, with the preference pinned to the
        // probe's backend, so neither the developer's real preference nor a
        // parallel test process can trigger a switch mid-test.
        suiteName = "LocalMindHealthPoll-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        defaults.set(AIBackend.ollama.rawValue, forKey: "preferredBackend")

        manager = AIServiceManager(defaults: defaults)
        probe = ProbeService()
        // Polling stays off; each test drives poll ticks itself so timing is
        // deterministic.
        manager.setServiceForTesting(probe)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        manager = nil
        probe = nil
        super.tearDown()
    }

    private var stillOnProbe: Bool {
        (manager.currentService as AnyObject?) === probe
    }

    func testOneMissedProbeDoesNotDropTheBackend() async {
        probe.available = false
        await manager.performSilentCheck()
        XCTAssertTrue(stillOnProbe, "a single missed probe is a busy machine, not a dead server")
        XCTAssertEqual(probe.probeCount, 1)
    }

    func testRecoveredProbeResetsTheStrikeCount() async {
        // fail, succeed, fail: never two failures in a row, so never re-detect.
        for available in [false, true, false, true, false] {
            probe.available = available
            await manager.performSilentCheck()
            XCTAssertTrue(stillOnProbe)
        }
    }

    func testNoProbeWhileAGenerationIsInFlight() async {
        probe.available = false
        manager.beginRequest()
        for _ in 0..<5 { await manager.performSilentCheck() }
        manager.endRequest()

        XCTAssertEqual(probe.probeCount, 0, "a backend that's generating must not be probed")
        XCTAssertTrue(stillOnProbe)
    }

    func testGenerationStartingMidProbeCancelsTheStrike() async {
        // First strike.
        probe.available = false
        await manager.performSilentCheck()
        XCTAssertTrue(stillOnProbe)

        // Second probe is slow and fails — but a generation starts while it's
        // suspended, which is exactly the starved-probe situation. It must not
        // count as the second strike and tear the connection down.
        probe.probeDelay = .milliseconds(150)
        async let tick: Void = manager.performSilentCheck()
        try? await Task.sleep(for: .milliseconds(40))
        manager.beginRequest()
        await tick
        manager.endRequest()

        XCTAssertTrue(stillOnProbe, "a probe starved by a generation that started under it must not trigger re-detection")
    }

    func testInFlightCountSurvivesAStormOfConcurrentGenerations() async throws {
        // 60 overlapping generations: a third cancelled mid-stream, a third
        // failing, a third completing. Whatever happens, the in-flight count
        // must come back to zero — a leaked increment would switch health
        // checking off for the rest of the session.
        let ok = MockAIService(chunks: Array(repeating: "x", count: 20), chunkDelayNanos: 1_000_000)
        let failing = MockAIService()
        failing.errorToThrow = AIServiceError.serverError("boom")

        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<60 {
                let service: MockAIService = index % 3 == 1 ? failing : ok
                let cancelEarly = index % 3 == 2
                group.addTask { @MainActor in
                    var seen = 0
                    _ = try? await self.manager.streamChatWithTools(
                        service: service,
                        messages: [ChatMessage(role: .user, content: "go \(index)")],
                        systemPrompt: "",
                        modelOverride: nil,
                        parameters: AIParameters(),
                        tools: nil,
                        shouldContinue: { !(cancelEarly && seen >= 3) },
                        onDelta: { _ in seen += 1 }
                    )
                }
            }
            try await group.waitForAll()
        }

        XCTAssertFalse(manager.hasActiveRequests, "every begin must be matched by an end, on every exit path")
    }

    func testUnmatchedEndCannotDriveTheCountNegative() {
        // A negative count would read as "nothing in flight" during the next
        // real generation, and probing would resume under load.
        manager.endRequest()
        manager.beginRequest()
        XCTAssertTrue(manager.hasActiveRequests)
        manager.endRequest()
        XCTAssertFalse(manager.hasActiveRequests)
    }
}

// MARK: - MCP approval queue

@MainActor
final class ApprovalQueueStressTests: XCTestCase {

    private var service: MCPService!
    private var testDir: URL!
    private var savedRequireApproval: Any?

    override func setUp() {
        super.setUp()
        testDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalMindApproval-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: testDir, withIntermediateDirectories: true)
        savedRequireApproval = UserDefaults.standard.object(forKey: "mcpRequireApproval")
        UserDefaults.standard.set(true, forKey: "mcpRequireApproval")
        service = MCPService(dataStore: DataStore(baseDirectoryOverride: testDir))
        // A chat view is "on screen", so prompts stay in-window. Without one
        // the service raises a standalone modal alert, which nobody can
        // dismiss on a headless CI runner: the test then hangs to its limit.
        service.approvalPresenters = 1
    }

    override func tearDown() {
        if let savedRequireApproval {
            UserDefaults.standard.set(savedRequireApproval, forKey: "mcpRequireApproval")
        } else {
            UserDefaults.standard.removeObject(forKey: "mcpRequireApproval")
        }
        service = nil
        try? FileManager.default.removeItem(at: testDir)
        super.tearDown()
    }

    /// A tool name no one has ever granted "always allow" to.
    private func freshTool() -> String { "stress__tool-\(UUID().uuidString)" }

    /// The task's result, or nil if it hasn't resolved within `timeout`. A
    /// regression here shows up as a request that never resolves, and that
    /// should fail the test rather than hang the suite.
    private func result(of task: Task<Bool, Never>, within timeout: Duration = .seconds(2)) async -> Bool? {
        var resolved: Bool?
        let waiter = Task { @MainActor in resolved = await task.value }
        let deadline = ContinuousClock.now + timeout
        while resolved == nil, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        if resolved == nil { waiter.cancel() }
        return resolved
    }

    private func waitUntil(_ condition: @escaping @MainActor () -> Bool, timeout: Duration = .seconds(2)) async {
        let deadline = ContinuousClock.now + timeout
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    func testCancellingTheRequestWithdrawsItsPrompt() async {
        let tool = freshTool()
        let task = Task { await service.requestApproval(toolName: tool, serverName: "s", arguments: [:]) }
        await waitUntil { self.service.pendingApproval?.toolName == tool }
        XCTAssertEqual(service.pendingApproval?.toolName, tool)

        task.cancel()
        let approved = await result(of: task)

        XCTAssertEqual(approved, false, "a cancelled request must come back denied, promptly")
        await waitUntil { self.service.pendingApproval == nil }
        XCTAssertNil(service.pendingApproval,
                     "the prompt must not stay up for a request nobody is waiting on — Allow would run the tool anyway")
    }

    func testCancellingAQueuedRequestLeavesTheVisiblePromptAlone() async {
        let first = freshTool(), second = freshTool(), third = freshTool()
        let t1 = Task { await service.requestApproval(toolName: first, serverName: "s", arguments: [:]) }
        await waitUntil { self.service.pendingApproval?.toolName == first }
        let t2 = Task { await service.requestApproval(toolName: second, serverName: "s", arguments: [:]) }
        let t3 = Task { await service.requestApproval(toolName: third, serverName: "s", arguments: [:]) }
        try? await Task.sleep(for: .milliseconds(50))

        t2.cancel()
        let secondResult = await result(of: t2)
        XCTAssertEqual(secondResult, false)
        try? await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(service.pendingApproval?.toolName, first,
                       "withdrawing a queued request must not replace the prompt the user is reading")

        // Answering the visible one advances past the withdrawn one.
        service.pendingApproval?.respond(.allowOnce)
        let firstResult = await result(of: t1)
        XCTAssertEqual(firstResult, true)
        await waitUntil { self.service.pendingApproval?.toolName == third }
        XCTAssertEqual(service.pendingApproval?.toolName, third)

        service.pendingApproval?.respond(.deny)
        let thirdResult = await result(of: t3)
        XCTAssertEqual(thirdResult, false)
        XCTAssertNil(service.pendingApproval)

        // Clean up anything a regression left waiting.
        for task in [t1, t2, t3] { task.cancel() }
        while let request = service.pendingApproval { request.respond(.deny) }
    }

    func testManyConcurrentRequestsAllResolveWithNoneLeftBehind() async {
        // 40 concurrent tool calls (a team run, a pipeline, chat) with every
        // other one cancelled. Each must resolve exactly once, and the queue
        // must drain completely.
        var tasks: [(Task<Bool, Never>, Bool)] = []
        for index in 0..<40 {
            let tool = freshTool()
            let task = Task { await service.requestApproval(toolName: tool, serverName: "s", arguments: ["i": index]) }
            tasks.append((task, index % 2 == 0))
        }
        try? await Task.sleep(for: .milliseconds(50))
        for (task, cancel) in tasks where cancel { task.cancel() }
        // Let the withdrawals land before playing the user.
        try? await Task.sleep(for: .milliseconds(50))

        // Answer whatever is showing until nothing is.
        var answered = 0
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if let request = service.pendingApproval {
                request.respond(.allowOnce)
                answered += 1
            } else if answered >= 20 {
                break
            }
            try? await Task.sleep(for: .milliseconds(2))
        }

        var approvals = 0
        var unresolved = 0
        for (task, cancelled) in tasks {
            guard let value = await result(of: task, within: .milliseconds(500)) else {
                unresolved += 1
                continue
            }
            if cancelled { XCTAssertFalse(value) } else if value { approvals += 1 }
        }
        XCTAssertEqual(unresolved, 0, "every request must resolve — cancelled ones as denials")
        XCTAssertEqual(approvals, 20, "every request that wasn't cancelled is answered by the user")
        XCTAssertNil(service.pendingApproval)
    }
}

// MARK: - Vision detection

final class VisionDetectionTests: XCTestCase {

    private func model(_ name: String, families: [String]? = nil) throws -> OllamaModel {
        var json: [String: Any] = ["name": name, "size": 1, "digest": "d"]
        if let families { json["details"] = ["family": families.first ?? "", "families": families] }
        let data = try JSONSerialization.data(withJSONObject: json)
        return try JSONDecoder().decode(OllamaModel.self, from: data)
    }

    func testVisionFamiliesAreRecognised() throws {
        XCTAssertTrue(try model("llava:7b", families: ["llama", "clip"]).supportsVision)
        XCTAssertTrue(try model("llama3.2-vision:11b", families: ["mllama"]).supportsVision)
        // A renamed/custom tag still works when the server reports families.
        XCTAssertTrue(try model("my-custom:latest", families: ["llama", "clip"]).supportsVision)
    }

    func testNameFallbackWithoutFamilies() throws {
        XCTAssertTrue(try model("llama3.2-vision").supportsVision)
        XCTAssertTrue(try model("qwen2.5vl:7b").supportsVision)
        XCTAssertTrue(try model("moondream").supportsVision)
        XCTAssertTrue(try model("minicpm-v:8b").supportsVision)
    }

    func testTextOnlyModelsAreNot() throws {
        XCTAssertFalse(try model("qwen3:8b", families: ["qwen3"]).supportsVision)
        XCTAssertFalse(try model("llama3.1:8b", families: ["llama"]).supportsVision)
        XCTAssertFalse(try model("qwen2.5-coder:3b").supportsVision)
    }

    func testModelsInMemorySayWhenPartRunsOnTheProcessor() {
        let loaded = OllamaLoadedModel.list(from: Data(#"""
        {"models":[
          {"name":"whole:4b","size":4000000000,"size_vram":4000000000},
          {"name":"split:9b","size":10000000000,"size_vram":7500000000},
          {"name":"nearly:9b","size":10000000000,"size_vram":9999999999},
          {"name":"old:1b"}
        ]}
        """#.utf8))
        XCTAssertEqual(loaded.map(\.name), ["whole:4b", "split:9b", "nearly:9b", "old:1b"])
        XCTAssertEqual(loaded.map(\.percentOnProcessor), [0, 25, 1, 0])
        XCTAssertEqual(loaded.last?.label, "in memory")
        XCTAssertTrue(loaded[0].label.hasSuffix("GB in memory"))
        XCTAssertEqual(OllamaLoadedModel.list(from: Data("404 page not found".utf8)), [])
    }

    func testDetailsAreOptionalOnTheWire() throws {
        // Older servers and proxies send no details block at all.
        let data = #"{"models":[{"name":"a"},{"name":"b","details":{}}]}"#.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(OllamaModelsResponse.self, from: data)
        XCTAssertEqual(decoded.models.map(\.name), ["a", "b"])
    }
}

// MARK: - Persistence under write failure

@MainActor
final class WriteFailureTests: XCTestCase {

    private var testDir: URL!

    override func setUp() {
        super.setUp()
        testDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalMindWriteFail-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: testDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: testDir)
        super.tearDown()
    }

    func testAFailedSaveNeverDeletesThePreviousCopy() throws {
        let store = DataStore(baseDirectoryOverride: testDir)
        var conversation = Conversation(title: "Keep me")
        conversation.messages.append(ChatMessage(role: .user, content: "small enough to stay uncompressed"))
        store.saveConversation(conversation)
        // Saves are queued, and a queued save is skipped when a newer one of
        // the same chat is waiting — so let the good copy reach the disk first.
        DataStore.waitForPendingSaves()

        // Block the compressed path so the next (large) save can't be
        // written — the shape of a full disk or a permissions problem.
        let conversations = testDir.appendingPathComponent("conversations")
        let blocked = conversations.appendingPathComponent("\(conversation.id.uuidString).json.gz")
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: true)

        // Push it past the compression threshold.
        conversation.messages.append(ChatMessage(role: .assistant, content: String(repeating: "long answer ", count: 10_000)))
        store.saveConversation(conversation)

        let reloaded = DataStore(baseDirectoryOverride: testDir, defaults: store.defaults)
        XCTAssertTrue(reloaded.conversations.contains { $0.id == conversation.id },
                      "a save that couldn't be written must leave the last good copy on disk, not delete it")
    }
}

// MARK: - Model selection

final class ModelReconciliationTests: XCTestCase {

    func testKeepsAnInstalledSelection() {
        XCTAssertEqual(AIServiceManager.reconciledModel(selected: "qwen3:8b", installed: ["llama3.1:8b", "qwen3:8b"]), "qwen3:8b")
    }

    func testBareNameMatchesTheLatestTag() {
        XCTAssertEqual(AIServiceManager.reconciledModel(selected: "llava", installed: ["llava:latest"]), "llava:latest")
        // An agent's model is the same one, or none: never a stand-in.
        XCTAssertEqual(AIServiceManager.offeredModel("llava", in: ["llava:latest"]), "llava:latest")
        XCTAssertEqual(AIServiceManager.offeredModel("llava:7b", in: ["llava:7b"]), "llava:7b")
        XCTAssertNil(AIServiceManager.offeredModel("llava:7b", in: ["llava:latest"]))
    }

    func testAChatIsNamedByTheModelThatAnsweredIt() {
        var answer = ChatMessage(role: .assistant, content: "Hi")
        answer.modelUsed = "gemma3:4b"
        var conversation = Conversation(title: "New", messages: [ChatMessage(role: .user, content: "Hi"), answer])
        let offered = ["qwen3:8b", "gemma3:4b"]
        XCTAssertEqual(AIServiceManager.housekeepingModel(for: conversation, offered: offered), "gemma3:4b")
        XCTAssertNil(AIServiceManager.housekeepingModel(for: conversation, offered: ["qwen3:8b"]), "deleted since: the default")

        conversation.messages.removeLast()
        XCTAssertNil(AIServiceManager.housekeepingModel(for: conversation, offered: offered))
        conversation.modelOverride = "qwen3:8b"
        XCTAssertEqual(AIServiceManager.housekeepingModel(for: conversation, offered: offered), "qwen3:8b")
    }

    func testEmbeddingModelsAreNotOfferedForChat() throws {
        for name in ["nomic-embed-text:latest", "qwen3-embedding:0.6b", "all-minilm:22m", "bge-m3", "BAAI/bge-small-en"] {
            XCTAssertTrue(AIServiceManager.modelLikelyEmbeds(name), name)
        }
        for name in ["qwen3:8b", "gemma3:4b", "llama3.2:3b", "gpt-oss:20b"] {
            XCTAssertFalse(AIServiceManager.modelLikelyEmbeds(name), name)
        }
        XCTAssertTrue(AIServiceManager.isEmbeddingModel("custom", types: ["custom": "embeddings"]))
        XCTAssertFalse(AIServiceManager.isEmbeddingModel("embedder-chat", types: ["embedder-chat": "llm"]), "the server knows best")

        let json = #"{"models":[{"name":"mine","details":{"family":"nomic-bert"}},{"name":"other","details":{"family":"llama"}}]}"#
        var models = try JSONDecoder().decode(OllamaModelsResponse.self, from: Data(json.utf8)).models
        XCTAssertEqual(models.map(\.isForEmbeddings), [true, false])
        models[1].capabilities = ["embedding"]
        XCTAssertTrue(models[1].isForEmbeddings)
        models[1].capabilities = ["completion", "vision"]
        XCTAssertFalse(models[1].isForEmbeddings)
        XCTAssertTrue(models[1].supportsVision, "whatever it's called")
        XCTAssertEqual(models[1].abilities.map(\.label), ["Reads pictures"])
        XCTAssertTrue(models[0].abilities.isEmpty, "nothing said, nothing shown")
    }

    func testMissingSelectionFallsBackToAnInstalledModel() {
        // The default selection on a fresh install, or a model the user deleted.
        XCTAssertEqual(AIServiceManager.reconciledModel(selected: "qwen3:8b", installed: ["llama3.2:3b"]), "llama3.2:3b")
    }

    func testNothingInstalledMeansNoModel() {
        XCTAssertNil(AIServiceManager.reconciledModel(selected: "qwen3:8b", installed: []))
    }
}

// MARK: - LM Studio default model

final class LMStudioModelChoiceTests: XCTestCase {

    private func model(_ id: String, _ type: String, _ state: String, tools: Bool = false) -> LMStudioModel {
        LMStudioModel(id: id, type: type, state: state, capabilities: tools ? ["tool_use"] : nil)
    }

    func testPrefersALoadedToolCapableChatModel() {
        // The shape seen on a real machine: a tiny helper model listed first.
        let listing = [
            model("phonon-40m-multilingual", "llm", "loaded"),
            model("nemotron-e4b", "llm", "loaded", tools: true),
            model("qwen-27b", "vlm", "not-loaded", tools: true),
            model("nomic-embed", "embeddings", "loaded")
        ]
        XCTAssertEqual(OpenAICompatibleService.preferredChatModel(from: listing), "nemotron-e4b")
    }

    func testFallsBackToAnyLoadedChatModel() {
        let listing = [model("small", "llm", "loaded"), model("embed", "embeddings", "loaded")]
        XCTAssertEqual(OpenAICompatibleService.preferredChatModel(from: listing), "small")
    }

    func testNeverPicksAnUnloadedOrEmbeddingModel() {
        // Choosing an unloaded model would start loading it — possibly 20 GB.
        let listing = [model("big", "vlm", "not-loaded", tools: true), model("embed", "embeddings", "loaded")]
        XCTAssertNil(OpenAICompatibleService.preferredChatModel(from: listing))
    }

    func testLMStudioSaysWhichModelsReadImages() {
        let types = ["qwen-vl": "vlm", "qwen-text": "llm"]
        XCTAssertTrue(AIServiceManager.openAIModelSupportsVision("qwen-vl", types: types))
        XCTAssertFalse(AIServiceManager.openAIModelSupportsVision("qwen-text", types: types),
                       "a text-only model gets the warning")
        XCTAssertTrue(AIServiceManager.openAIModelSupportsVision("unlisted", types: types),
                      "a model the listing doesn't name isn't warned about")
        XCTAssertTrue(AIServiceManager.openAIModelSupportsVision("anything", types: nil),
                      "nor is any model on a server that doesn't say")
    }

    func testNativeListingDecodes() throws {
        let json = #"{"data":[{"id":"a","object":"model","type":"llm","publisher":"x","state":"loaded","capabilities":["tool_use"]},{"id":"b","type":"embeddings","state":"not-loaded"}],"object":"list"}"#
        let decoded = try JSONDecoder().decode(LMStudioModelsResponse.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.data.map(\.id), ["a", "b"])
        XCTAssertEqual(decoded.data.first?.capabilities, ["tool_use"])
    }
}
