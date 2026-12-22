//
//  BackendDetectionTests.swift
//  LocalMindTests
//
//  Connecting to an OpenAI-compatible server, against scripted ones.
//

import XCTest
@testable import LocalMind

@MainActor
final class BackendDetectionTests: XCTestCase {

    private var suiteName = ""
    private var defaults: UserDefaults!
    private var servers: [ScriptedHTTPServer] = []

    override func setUp() {
        super.setUp()
        suiteName = "LocalMindDetection-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        defaults.set(AIBackend.openAICompatible.rawValue, forKey: "preferredBackend")
    }

    override func tearDown() {
        servers.forEach { $0.stop() }
        servers = []
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    /// A server offering one model, taking `delay` over each reply.
    private func address(model: String, delay: TimeInterval = 0) throws -> String {
        let server = try ScriptedHTTPServer { path in
            if delay > 0 { Thread.sleep(forTimeInterval: delay) }
            return path == "/v1/models"
                ? ScriptedHTTPServer.json(#"{"data":[{"id":"\#(model)"}]}"#)
                : ScriptedHTTPServer.json(#"{"error":"no route"}"#, status: 404)
        }
        try server.start()
        servers.append(server)
        return server.baseURL.absoluteString
    }

    func testConnectsToTheConfiguredServerAndPicksAModelItHas() async throws {
        defaults.set(try address(model: "m1"), forKey: "openAIServerURL")
        defaults.set("gone", forKey: "selectedOpenAIModel")
        let manager = AIServiceManager(defaults: defaults)
        await manager.detectAndConnect()
        XCTAssertEqual(manager.currentBackend, .openAICompatible)
        XCTAssertEqual(manager.availableOpenAIModels.map(\.id), ["m1"])
        XCTAssertEqual(manager.selectedOpenAIModel, "m1")
        XCTAssertFalse(manager.isCheckingAvailability)
    }

    func testSettingsSaysWhyTheConfiguredServerDidNotConnect() async throws {
        let locked = try ScriptedHTTPServer { _ in ScriptedHTTPServer.json(#"{"error":"unauthorized"}"#, status: 401) }
        try locked.start()
        servers.append(locked)
        // Nothing listens on this port.
        defaults.set("http://127.0.0.1:9", forKey: "openAIServerURL")
        let manager = AIServiceManager(defaults: defaults)
        await manager.detectAndConnect()
        XCTAssertTrue(manager.configuredServerProblem?.contains("127.0.0.1:9") == true, manager.configuredServerProblem ?? "nil")

        manager.openAIServerURL = locked.baseURL.absoluteString
        await manager.detectAndConnect()
        XCTAssertTrue(manager.configuredServerProblem?.contains("API token") == true, manager.configuredServerProblem ?? "nil")

        manager.openAIServerURL = try address(model: "m1")
        await manager.detectAndConnect()
        XCTAssertNil(manager.configuredServerProblem)
        XCTAssertEqual(manager.currentBackend, .openAICompatible)
    }

    func testAnAgentsModelIsAskedForOnlyWhereItCanBe() async throws {
        defaults.set(try address(model: "m1"), forKey: "openAIServerURL")
        let manager = AIServiceManager(defaults: defaults)
        await manager.detectAndConnect()
        let current = try XCTUnwrap(manager.currentService)

        var agent = Agent(name: "A", systemPrompt: "x", modelID: "m1")
        XCTAssertEqual(manager.model(for: agent, on: current), "m1")
        // Ollama's model, with Ollama off and this server standing in.
        agent.modelID = "qwen3:8b"
        agent.backend = .ollama
        XCTAssertNil(manager.model(for: agent, on: current))
        // With Ollama answering, it's Ollama's to judge.
        XCTAssertEqual(manager.model(for: agent, on: MockAIService()), "qwen3:8b")
        XCTAssertNil(manager.model(for: nil, on: current))
    }

    func testABackendThatIsNotTheCurrentOneIsAskedForAModelItHas() async throws {
        defaults.set(try address(model: "m1"), forKey: "openAIServerURL")
        defaults.set("gone", forKey: "selectedOpenAIModel")
        // Never connected, so this server isn't the current backend.
        let manager = AIServiceManager(defaults: defaults)
        XCTAssertNotEqual(manager.currentBackend, .openAICompatible)
        let matched = await manager.service(matching: .openAICompatible)
        let service = try XCTUnwrap(matched as? OpenAICompatibleService)

        let used = await service.getModel()
        XCTAssertEqual(used, "m1")
        XCTAssertEqual(manager.defaultModelLabel(for: .openAICompatible), "m1", "answers are labelled with what wrote them")
        XCTAssertEqual(manager.selectedOpenAIModel, "gone", "the saved choice isn't touched")

        var agent = Agent(name: "A", systemPrompt: "x", modelID: "deleted")
        agent.backend = .openAICompatible
        XCTAssertNil(manager.model(for: agent, on: service))
        XCTAssertTrue(manager.resolvedModelDescription(for: agent).hasSuffix("m1"))
        agent.modelID = "m1"
        XCTAssertEqual(manager.model(for: agent, on: service), "m1")
    }

    /// A model list that changes while the app is connected to it.
    private final class Listing: @unchecked Sendable {
        private let lock = NSLock()
        private var ids: [String]
        init(_ ids: [String]) { self.ids = ids }
        func replace(with new: [String]) {
            lock.lock(); defer { lock.unlock() }
            ids = new
        }
        var json: String {
            lock.lock(); defer { lock.unlock() }
            return #"{"data":["# + ids.map { #"{"id":"\#($0)"}"# }.joined(separator: ",") + "]}"
        }
    }

    func testModelsAddedOrRemovedOutsideTheAppAreNoticed() async throws {
        let listing = Listing(["m1", "m2"])
        let server = try ScriptedHTTPServer { path in
            path == "/v1/models"
                ? ScriptedHTTPServer.json(listing.json)
                : ScriptedHTTPServer.json(#"{"error":"no route"}"#, status: 404)
        }
        try server.start()
        servers.append(server)
        defaults.set(server.baseURL.absoluteString, forKey: "openAIServerURL")
        defaults.set("m2", forKey: "selectedOpenAIModel")
        let manager = AIServiceManager(defaults: defaults)
        await manager.detectAndConnect()
        XCTAssertEqual(manager.selectedOpenAIModel, "m2")

        listing.replace(with: ["m1", "m2", "m3"])
        await manager.noticeModelChanges()
        XCTAssertEqual(manager.availableOpenAIModels.map(\.id), ["m1", "m2", "m3"])
        XCTAssertEqual(manager.selectedOpenAIModel, "m2", "the choice stays while it's offered")

        listing.replace(with: ["m1", "m3"])
        await manager.noticeModelChanges()
        XCTAssertEqual(manager.availableOpenAIModels.map(\.id), ["m1", "m3"])
        XCTAssertEqual(manager.selectedOpenAIModel, "m1", "the chosen one is gone")

        // Nothing answering is no reason to empty the menus.
        server.stop()
        await manager.noticeModelChanges()
        XCTAssertEqual(manager.availableOpenAIModels.map(\.id), ["m1", "m3"])
    }

    func testAChatsOwnModelIsMeasuredAgainstItsOwnContextSize() async throws {
        let server = try ScriptedHTTPServer { path in
            switch path {
            case "/v1/models":
                return ScriptedHTTPServer.json(#"{"data":[{"id":"small"},{"id":"large"},{"id":"idle"}]}"#)
            case "/api/v0/models":
                return ScriptedHTTPServer.json(#"""
                {"data":[
                    {"id":"small","type":"llm","state":"loaded","loaded_context_length":4096},
                    {"id":"large","type":"llm","state":"loaded","loaded_context_length":32768},
                    {"id":"idle","type":"llm","state":"not-loaded"}
                ]}
                """#)
            default:
                return ScriptedHTTPServer.json(#"{"error":"no route"}"#, status: 404)
            }
        }
        try server.start()
        servers.append(server)
        defaults.set(server.baseURL.absoluteString, forKey: "openAIServerURL")
        defaults.set("small", forKey: "selectedOpenAIModel")
        let manager = AIServiceManager(defaults: defaults)
        await manager.detectAndConnect()

        XCTAssertEqual(manager.contextWindow, 4096)
        XCTAssertEqual(manager.contextWindow(of: "large"), 32768)
        XCTAssertEqual(manager.contextWindow(of: "deleted"), 4096, "the selected model answers for it")
        XCTAssertNil(manager.knownWindow(of: nil, model: "idle"), "not loaded, so not known")
    }

    /// LM Studio 0.4 moved its own listing, in another form.
    func testLMStudiosCurrentListingIsRead() async throws {
        let server = try ScriptedHTTPServer { path in
            switch path {
            case "/v1/models":
                return ScriptedHTTPServer.json(#"{"data":[{"id":"embed"},{"id":"idle"},{"id":"gemma"},{"id":"gemma:2"},{"id":"judge"}]}"#)
            case "/api/v1/models":
                return ScriptedHTTPServer.json(#"""
                {"models":[
                  {"type":"embedding","key":"embed","loaded_instances":[{"id":"embed","config":{"context_length":2048}}],"max_context_length":2048},
                  {"type":"llm","key":"idle","loaded_instances":[],"capabilities":{"vision":false,"trained_for_tool_use":true}},
                  {"type":"llm","key":"gemma","loaded_instances":[
                     {"id":"gemma","config":{"context_length":4096}},{"id":"gemma:2","config":{"context_length":8192}}],
                   "capabilities":{"vision":true,"trained_for_tool_use":true,"reasoning":{"default":"on"}}},
                  {"type":"decision","key":"judge","loaded_instances":[],"max_context_length":null}
                ]}
                """#)
            default:
                return ScriptedHTTPServer.json(#"{"error":"Unexpected endpoint or method."}"#)
            }
        }
        try server.start()
        servers.append(server)
        defaults.set(server.baseURL.absoluteString, forKey: "openAIServerURL")
        defaults.set("gone", forKey: "selectedOpenAIModel")
        let manager = AIServiceManager(defaults: defaults)
        await manager.detectAndConnect()

        XCTAssertEqual(manager.selectedOpenAIModel, "gemma", "the one that's loaded")
        XCTAssertEqual(manager.contextWindow, 4096)
        XCTAssertEqual(manager.contextWindow(of: "gemma:2"), 8192)
        XCTAssertEqual(manager.chatOpenAIModels.map(\.id), ["idle", "gemma", "gemma:2"])
        XCTAssertTrue(manager.supportsVision(model: "gemma"))
        XCTAssertFalse(manager.supportsVision(model: "idle"))
    }

    func testTheOrderModelsAreListedInIsNotAChange() {
        XCTAssertFalse(AIServiceManager.hasChanged(from: ["a", "b"], to: ["b", "a"]))
        XCTAssertTrue(AIServiceManager.hasChanged(from: ["a", "b"], to: ["a"]))
        XCTAssertTrue(AIServiceManager.hasChanged(from: [], to: ["a"]))
    }

    func testAnAgentIsDescribedWithTheModelThatAnswersForIt() async throws {
        defaults.set(try address(model: "m1"), forKey: "openAIServerURL")
        let manager = AIServiceManager(defaults: defaults)
        await manager.detectAndConnect()
        let backend = AIBackend.openAICompatible.rawValue

        XCTAssertEqual(manager.resolvedModelDescription(for: nil), "\(backend) · m1")
        var agent = Agent(name: "A", systemPrompt: "x", modelID: "deleted")
        XCTAssertEqual(manager.resolvedModelDescription(for: agent), "\(backend) · m1")
        // Another backend's list isn't known here, so its pin is shown as set.
        agent.modelID = "qwen3:8b"
        agent.backend = .ollama
        XCTAssertEqual(manager.resolvedModelDescription(for: agent), "\(AIBackend.ollama.rawValue) · qwen3:8b")
        agent.backend = .appleFoundationModels
        XCTAssertEqual(manager.resolvedModelDescription(for: agent), "Apple Intelligence")
    }

    func testTheLastAddressEnteredWinsOverASlowerEarlierOne() async throws {
        let slow = try address(model: "slow", delay: 0.6)
        let quick = try address(model: "quick")
        defaults.set(slow, forKey: "openAIServerURL")
        let manager = AIServiceManager(defaults: defaults)

        let first = Task { await manager.detectAndConnect() }
        try await Task.sleep(nanoseconds: 100_000_000)
        manager.openAIServerURL = quick
        await manager.detectAndConnect()
        XCTAssertEqual(manager.availableOpenAIModels.map(\.id), ["quick"])

        await first.value
        try await Task.sleep(nanoseconds: 800_000_000)
        XCTAssertEqual(manager.availableOpenAIModels.map(\.id), ["quick"], "the old address answered late")
        XCTAssertEqual(manager.selectedOpenAIModel, "quick")
        XCTAssertFalse(manager.isCheckingAvailability)
    }
}
