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
