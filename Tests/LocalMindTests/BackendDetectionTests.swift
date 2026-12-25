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

    func testAServerWithNothingToChatWithSaysSo() async throws {
        let listing = ScriptedListing(#"{"data":[{"id":"nomic","type":"embeddings","state":"loaded"}]}"#)
        let server = try ScriptedHTTPServer { path in
            path == "/v1/models" || path == "/api/v0/models"
                ? ScriptedHTTPServer.json(listing.json)
                : ScriptedHTTPServer.json(#"{"error":"no route"}"#, status: 404)
        }
        try server.start()
        servers.append(server)
        defaults.set(server.baseURL.absoluteString, forKey: "openAIServerURL")
        defaults.set("mine", forKey: "selectedOpenAIModel")
        let manager = AIServiceManager(defaults: defaults)
        await manager.detectAndConnect()
        XCTAssertTrue(manager.serverHasNoChatModel)
        XCTAssertTrue(manager.statusMessage.contains("no model that can chat"), manager.statusMessage)
        XCTAssertEqual(manager.selectedOpenAIModel, "mine", "an embedding model isn't picked to chat with")
        XCTAssertEqual(manager.connectedServerAddress, server.baseURL.absoluteString)

        // Downloaded since, with LocalMind left open.
        listing.json = #"{"data":[{"id":"nomic","type":"embeddings"},{"id":"qwen","type":"llm","state":"loaded"}]}"#
        await manager.performSilentCheck()
        XCTAssertFalse(manager.serverHasNoChatModel)
        XCTAssertEqual(manager.selectedOpenAIModel, "qwen")
        XCTAssertTrue(manager.statusMessage.hasPrefix("Connected"), manager.statusMessage)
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

    func testTheContextWindowIsAutomaticUntilChosen() throws {
        var stored = AIParameters.default
        stored.temperature = 0.2
        defaults.set(try JSONEncoder().encode(stored), forKey: "aiParameters")
        func relaunched() -> AIServiceManager { AIServiceManager(defaults: defaults, automaticContextLength: 16384) }

        let manager = relaunched()
        XCTAssertTrue(manager.isContextAutomatic, "4K was what everyone had")
        XCTAssertEqual(manager.aiParameters.contextLength, 16384)
        XCTAssertEqual(manager.aiParameters.temperature, 0.2)
        XCTAssertEqual(manager.windowOfAnUnknownServer, 4096)

        manager.aiParameters.temperature = 0.4
        XCTAssertTrue(relaunched().isContextAutomatic, "changing something else doesn't choose it")

        manager.chooseContextLength(4096)
        XCTAssertFalse(relaunched().isContextAutomatic)
        XCTAssertEqual(relaunched().aiParameters.contextLength, 4096)
        manager.chooseContextLength(16384)
        XCTAssertFalse(relaunched().isContextAutomatic, "chosen, though it's the same size")
        XCTAssertEqual(relaunched().windowOfAnUnknownServer, 16384)

        manager.restoreDefaultParameters()
        XCTAssertTrue(manager.usesDefaultParameters)
        XCTAssertTrue(relaunched().usesDefaultParameters)
    }

    func testASizeChosenBeforeItWasAutomaticIsKept() throws {
        defaults.set(try JSONEncoder().encode(AIParameters(contextLength: 2048)), forKey: "aiParameters")
        let manager = AIServiceManager(defaults: defaults, automaticContextLength: 16384)
        XCTAssertFalse(manager.isContextAutomatic)
        XCTAssertEqual(manager.aiParameters.contextLength, 2048)
    }

    func testTheAutomaticContextWindowGoesByTheMac() {
        XCTAssertEqual(ModelRecommender.contextLength(forMemoryGB: 8, processor: .appleSiliconBase), 4096)
        XCTAssertEqual(ModelRecommender.contextLength(forMemoryGB: 16, processor: .appleSiliconBase), 8192)
        XCTAssertEqual(ModelRecommender.contextLength(forMemoryGB: 32, processor: .appleSiliconBase), 8192)
        XCTAssertEqual(ModelRecommender.contextLength(forMemoryGB: 36, processor: .appleSiliconPro), 16384)
        XCTAssertEqual(ModelRecommender.contextLength(forMemoryGB: 128, processor: .appleSiliconPro), 32768)
        XCTAssertEqual(ModelRecommender.contextLength(forMemoryGB: 64, processor: .intel), 4096)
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

    /// llama.cpp and vLLM say in the standard listing how much a model reads
    /// at once. It went unread, so long chats were sent whole and refused.
    func testTheStandardListingsDetailsAreRead() async throws {
        let listing = ScriptedListing(#"""
        {"object":"list","models":[{"name":"x"}],"data":[
          {"id":"spare","object":"model","status":{"value":"unloaded"},"context_length":16384,
           "architecture":{"input_modalities":["text"],"output_modalities":["text"]}},
          {"id":"gemma","object":"model","status":{"value":"loaded","args":[]},"context_length":8192,
           "architecture":{"input_modalities":["text","image"],"output_modalities":["text"]}},
          {"id":"judge","status":{"value":"loaded"},"architecture":{"input_modalities":["text"],"output_modalities":["decisions"]}},
          {"id":"bge-m3","status":{"value":"loaded"},"architecture":{"input_modalities":["text"],"output_modalities":["text"]}}
        ]}
        """#)
        let server = try ScriptedHTTPServer { path in
            path == "/v1/models"
                ? ScriptedHTTPServer.json(listing.json)
                : ScriptedHTTPServer.json(#"{"error":{"code":404,"message":"File Not Found"}}"#, status: 404)
        }
        try server.start()
        servers.append(server)
        defaults.set(server.baseURL.absoluteString, forKey: "openAIServerURL")
        defaults.set("gone", forKey: "selectedOpenAIModel")
        let manager = AIServiceManager(defaults: defaults)
        await manager.detectAndConnect()

        XCTAssertEqual(manager.selectedOpenAIModel, "gemma", "the one that's loaded")
        XCTAssertEqual(manager.contextWindow, 8192)
        XCTAssertEqual(manager.contextWindow(of: "spare"), 16384)
        XCTAssertEqual(manager.chatOpenAIModels.map(\.id), ["spare", "gemma"])
        XCTAssertTrue(manager.supportsVision(model: "gemma"))
        XCTAssertFalse(manager.supportsVision(model: "spare"))

        // Started again with more room.
        listing.json = #"{"data":[{"id":"gemma","meta":{"n_ctx":32768,"n_ctx_train":131072}}]}"#
        let service = try XCTUnwrap(manager.currentService)
        let window = await manager.loadedWindow(of: "gemma", on: service)
        XCTAssertEqual(window, 32768)
    }

    func testListingDetailsAreReadFieldByField() {
        func entry(_ fields: String) -> LMStudioModel? {
            ServerListedModel.listing(from: Data("{\"data\":[{\"id\":\"m\"\(fields)}]}".utf8)).first
        }
        // vLLM.
        XCTAssertEqual(entry(#","max_model_len":40960,"root":"x","permission":[]"#)?.loadedContextLength, 40960)
        XCTAssertNil(entry(#","max_model_len":40960"#)?.type, "nothing said about pictures")
        // llama.cpp: what it was started with, not what the model could read.
        XCTAssertEqual(entry(#","meta":{"n_ctx":4096,"n_ctx_train":131072}"#)?.loadedContextLength, 4096)
        XCTAssertEqual(entry(#","meta":{"n_ctx":4096}"#)?.state, "loaded")
        XCTAssertNil(entry(#","meta":{"n_ctx_train":131072}"#), "nothing usable")
        // One odd field doesn't cost the others.
        XCTAssertEqual(entry(#","architecture":"llama","meta":null,"context_length":"big","max_model_len":2048"#)?.loadedContextLength, 2048)
        // Names alone, and what isn't a listing.
        XCTAssertNil(entry(#","object":"model","owned_by":"me""#))
        XCTAssertTrue(ServerListedModel.listing(from: Data("<html>".utf8)).isEmpty)
    }

    func testAServerLoadingItsModelIsWaitedFor() async throws {
        let answer = ScriptedListing(#"{"error":{"message":"Loading model","type":"unavailable_error","code":503}}"#)
        let server = try ScriptedHTTPServer { path in
            let body = answer.json
            return ScriptedHTTPServer.json(body, status: path == "/v1/models" ? (body.contains("error") ? 503 : 200) : 404)
        }
        try server.start()
        servers.append(server)
        let service = OpenAICompatibleService(baseURL: server.baseURL, displayName: "llama.cpp")
        let loading = await service.probe()
        XCTAssertEqual(loading, .loading)
        let problem = OpenAICompatibleService.problem(loading, backendName: "llama.cpp", baseURL: server.baseURL, sentToken: false)
        XCTAssertTrue(problem?.contains("still loading") == true, problem ?? "nil")
        answer.json = #"{"data":[{"id":"m"}]}"#
        let ready = await service.probe()
        XCTAssertEqual(ready, .available)
    }

    func testTheStartOfALongListingIsEnough() {
        let long = "\n{\"data\":[" + String(repeating: #"{"id":"a-model"},"#, count: 2000)
        XCTAssertTrue(OpenAICompatibleService.looksLikeAListing(Data(long.utf8)))
        XCTAssertTrue(OpenAICompatibleService.looksLikeAListing(Data(#"{"data":[]}"#.utf8)))
        XCTAssertFalse(OpenAICompatibleService.looksLikeAListing(Data(#"{"data":["#.utf8)), "cut short")
        XCTAssertFalse(OpenAICompatibleService.looksLikeAListing(Data(("<html>" + long).utf8)))
        XCTAssertFalse(OpenAICompatibleService.looksLikeAListing(Data()))
    }

    /// One on llama.cpp's port was taken for llama.cpp.
    func testAWebPageIsNotAModelServer() async throws {
        let server = try ScriptedHTTPServer { _ in ScriptedHTTPServer.json("<!doctype html><title>My site</title>") }
        try server.start()
        servers.append(server)
        let result = await OpenAICompatibleService(baseURL: server.baseURL).probe()
        XCTAssertEqual(result, .unavailable)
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

/// A listing a test changes while its server runs.
private final class ScriptedListing: @unchecked Sendable {
    private let lock = NSLock()
    private var current: String
    init(_ json: String) { current = json }
    var json: String {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }
}
