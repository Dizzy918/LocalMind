//
//  EmbedderSwitchTests.swift
//  LocalMindTests
//
//  Moving a library to another embedding model, including one that goes away
//  before it's done.
//

import XCTest
@testable import LocalMind

@MainActor
final class EmbedderSwitchTests: XCTestCase {

    /// Embeds until `limit` texts are done, then answers nothing.
    private final class FlakyProvider: EmbeddingProvider, @unchecked Sendable {
        let id = "ollama:test+task"
        private let lock = NSLock()
        private var left: Int
        private let unreadable: String?

        init(limit: Int, unreadable: String? = nil) {
            left = limit
            self.unreadable = unreadable
        }

        func embed(_ text: String) async -> [Double]? {
            lock.withLock {
                if let unreadable, text.contains(unreadable) { return nil }
                guard left > 0 else { return nil }
                left -= 1
                return [1, 0]
            }
        }

        func probe() async -> Bool { lock.withLock { left > 0 } }
    }

    private var folder: URL!
    private var store: KnowledgeBaseStore!

    override func setUp() async throws {
        try XCTSkipUnless(EmbeddingService.isAvailable, "no on-device embeddings")
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("switch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = KnowledgeBaseStore(directoryOverride: folder)
        for (name, text) in [("one", "The boiler was serviced in March."), ("two", "Rent is due on the first."), ("three", "The cat eats at seven.")] {
            _ = await store.addDocument(name: name, text: text)
        }
        try XCTSkipUnless(store.documents.count == 3, "the documents couldn't be embedded")
    }

    override func tearDown() async throws {
        store = nil
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    /// Everything the switch hadn't got to used to be deleted.
    func testAModelThatGoesAwayLeavesTheLibraryAsItWas() async {
        let before = store.embedderID
        let summary = await store.reindexAll(with: FlakyProvider(limit: 1))
        XCTAssertTrue(summary.interrupted)
        XCTAssertEqual(summary.rebuilt, 0)
        XCTAssertEqual(store.documents.map(\.name), ["one", "two", "three"])
        XCTAssertEqual(store.embedderID, before)
        XCTAssertNil(store.rebuildProgress)
    }

    func testADocumentTheNewModelCannotReadIsKept() async {
        let summary = await store.reindexAll(with: FlakyProvider(limit: 50, unreadable: "Rent"))
        XCTAssertFalse(summary.interrupted)
        XCTAssertEqual(summary.rebuilt, 3)
        XCTAssertEqual(store.documents.map(\.name), ["one", "two", "three"])
        XCTAssertEqual(store.embedderID, "ollama:test+task")
    }

    /// A document that got a new version during a rebuild keeps that one.
    func testANewVersionDuringARebuildStays() async throws {
        let provider = PausingProvider()
        let one = try XCTUnwrap(store.documents.first)
        provider.onFirst = { [store] in
            _ = await store?.addDocument(name: "one", text: "The boiler was replaced in May.", updating: one.id)
        }
        let summary = await store.reindexAll(with: provider)
        XCTAssertFalse(summary.interrupted)
        let now = try XCTUnwrap(store.documents.first { $0.id == one.id })
        XCTAssertEqual(store.text(of: now), "The boiler was replaced in May.")
        XCTAssertEqual(store.documents.count, 3)
        XCTAssertEqual(store.embedderID, provider.id)
    }

    /// Does something else while it embeds its first text.
    private final class PausingProvider: EmbeddingProvider, @unchecked Sendable {
        let id = "ollama:pausing+task"
        var onFirst: (@MainActor () async -> Void)?

        func embed(_ text: String) async -> [Double]? {
            let work = onFirst
            onFirst = nil
            await work?()
            return [1, 0]
        }

        func probe() async -> Bool { true }
    }

    func testALongDocumentIsNotAddedInPart() async {
        let provider = FlakyProvider(limit: 2)
        let half = await provider.embedPieces(["a", "b", "c", "d"], batchSize: 2)
        XCTAssertTrue(half.isEmpty)
    }

    /// The words of the documents already there aren't gone through again.
    func testWhatIsAddedAfterAQuestionIsFoundByItsWords() async {
        func first(_ question: String) async -> String? { await store.retrieve(question, topK: 1).first?.documentName }
        var found = await first("When was the boiler serviced?")
        XCTAssertEqual(found, "one")
        _ = await store.addDocument(name: "four", text: "The gearbox oil is SAE 75W90.")
        found = await first("Which gearbox oil?")
        XCTAssertEqual(found, "four")
        found = await first("When was the boiler serviced?")
        XCTAssertEqual(found, "one")
        store.removeDocument(store.documents[0])
        _ = await store.addDocument(name: "five", text: "The boiler is a Vaillant.")
        found = await first("Which boiler is it?")
        XCTAssertEqual(found, "five")
        found = await first("Which gearbox oil?")
        XCTAssertEqual(found, "four")
    }
}
