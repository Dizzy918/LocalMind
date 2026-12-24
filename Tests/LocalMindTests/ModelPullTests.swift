//
//  ModelPullTests.swift
//  LocalMindTests
//
//  A model download's progress, and Ollama's embeddings.
//

import XCTest
@testable import LocalMind

@MainActor
final class ModelPullTests: XCTestCase {

    private typealias Progress = AsyncThrowingStream<OllamaPullProgress, Error>

    private func waitUntil(_ condition: () -> Bool, timeout: TimeInterval = 5) async {
        let start = Date()
        while !condition(), Date().timeIntervalSince(start) < timeout {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    func testAFinishedPullRefreshesTheListAndSaysSo() async {
        let model = ModelPullModel()
        let (stream, feed) = Progress.makeStream()
        var refreshed = false, finished = false
        XCTAssertTrue(model.start("  tiny ", pull: { _ in stream }, refresh: { refreshed = true }, onFinished: { finished = true }))
        XCTAssertEqual(model.modelName, "tiny")
        XCTAssertFalse(model.start("other", pull: { _ in stream }, refresh: {}, onFinished: {}), "one at a time")

        feed.yield(OllamaPullProgress(status: "pulling", completed: 2_612_688_023, total: 5_225_376_046))
        await waitUntil { model.fraction != nil }
        XCTAssertEqual(model.fraction ?? 0, 0.5, accuracy: 0.001)
        XCTAssertEqual(model.status, "Downloading — 2.6 GB of 5.2 GB")

        feed.finish()
        await waitUntil { !model.isPulling }
        XCTAssertTrue(refreshed)
        XCTAssertTrue(finished)
        XCTAssertNil(model.errorMessage)
    }

    /// The sizes ollama.com and Finder show.
    func testSizesAreCountedInThousands() {
        XCTAssertEqual(OllamaModel.sizeText(5_225_376_047), "5.2 GB")
        XCTAssertEqual(OllamaModel.sizeText(274_302_450), "274 MB")
        XCTAssertEqual(OllamaModel.sizeText(999_700_000), "1.0 GB")
        XCTAssertEqual(OllamaModel.sizeText(1_490), "1 KB")
        XCTAssertEqual(OllamaModel.sizeText(0), "0 KB")
    }

    func testProgressIsInPlainWords() {
        XCTAssertEqual(ModelPullModel.readable("pulling manifest"), "Looking up the model")
        XCTAssertEqual(ModelPullModel.readable("pulling a3de86cd1c13"), "Downloading")
        XCTAssertEqual(ModelPullModel.readable("verifying sha256 digest"), "Checking the download")
        XCTAssertEqual(ModelPullModel.readable("writing manifest"), "Finishing up")
        XCTAssertEqual(ModelPullModel.readable("something new"), "something new")
    }

    func testTimeLeftFollowsTheFileBeingDownloaded() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var pace = DownloadPace()
        // Resumed at 1000 of 5000, then 100 a second.
        XCTAssertNil(pace.timeLeft(done: 1_000, total: 5_000, at: start))
        XCTAssertNil(pace.timeLeft(done: 1_100, total: 5_000, at: start.addingTimeInterval(1)), "too soon to say")
        XCTAssertEqual(pace.timeLeft(done: 2_000, total: 5_000, at: start.addingTimeInterval(10)), "less than a minute left")
        XCTAssertNil(pace.timeLeft(done: 0, total: 90, at: start.addingTimeInterval(50)), "the next file starts afresh")
        XCTAssertNil(pace.timeLeft(done: 90, total: 90, at: start.addingTimeInterval(60)))

        XCTAssertEqual(DownloadPace.text(seconds: 200), "about 4 min left")
        XCTAssertEqual(DownloadPace.text(seconds: 7_200), "about 2 h left")
        XCTAssertEqual(DownloadPace.text(seconds: 7_800), "about 2 h 10 min left")
        XCTAssertNil(DownloadPace.text(seconds: 1_000_000))
    }

    func testAModelTooBigForTheDiskIsWarnedAbout() async {
        XCTAssertEqual(ModelPullModel.warning(needed: 23_000_000_000, free: 8_000_000_000),
                       "23.0 GB to download, but this Mac has 8.0 GB free. Make room, or cancel and pick a smaller model.")
        XCTAssertNil(ModelPullModel.warning(needed: 4_000_000_000, free: 8_000_000_000))
        XCTAssertNil(ModelPullModel.warning(needed: 4_000_000_000, free: nil))

        let model = ModelPullModel(freeSpace: { 1_000_000_000 })
        let (stream, feed) = Progress.makeStream()
        model.start("big", pull: { _ in stream }, refresh: {}, onFinished: {})
        feed.yield(OllamaPullProgress(status: "pulling", completed: 0, total: 5_000_000_000))
        await waitUntil { model.spaceWarning != nil }
        XCTAssertNotNil(model.spaceWarning)
        feed.finish()
        await waitUntil { !model.isPulling }
        XCTAssertNil(model.spaceWarning, "it goes with the download")
    }

    func testAFailedPullSaysWhy() async {
        let model = ModelPullModel()
        let (stream, feed) = Progress.makeStream()
        var finished = false
        model.start("tiny", pull: { _ in stream }, refresh: {}, onFinished: { finished = true })
        feed.finish(throwing: AIServiceError.generationFailed("no space left"))
        await waitUntil { !model.isPulling }
        XCTAssertTrue(model.errorMessage?.contains("no space left") == true)
        XCTAssertFalse(finished)
    }

    func testACancelledPullLeavesTheNextOneAlone() async {
        let model = ModelPullModel()
        let (first, firstFeed) = Progress.makeStream()
        let (second, secondFeed) = Progress.makeStream()
        model.start("one", pull: { _ in first }, refresh: {}, onFinished: { XCTFail("cancelled") })
        model.cancel()
        XCTAssertFalse(model.isPulling)

        XCTAssertTrue(model.start("two", pull: { _ in second }, refresh: {}, onFinished: {}))
        firstFeed.finish()
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(model.isPulling, "the first one's end isn't the second one's")
        XCTAssertEqual(model.modelName, "two")
        secondFeed.finish()
        await waitUntil { !model.isPulling }
        XCTAssertNil(model.errorMessage)
    }

    func testAPastedCommandOrPageNamesItsModel() {
        let cases = [
            " qwen3:8b\n": "qwen3:8b",
            "ollama run qwen3:8b": "qwen3:8b",
            "$ ollama pull --insecure llama3.2 ": "llama3.2",
            "ollama": "ollama",
            "https://ollama.com/library/gemma3:4b": "gemma3:4b",
            "https://ollama.com/library/qwen3/tags": "qwen3",
            "https://ollama.com/someone/model": "someone/model",
            "https://huggingface.co/bartowski/Llama-3.2-3B-Instruct-GGUF?library=ollama": "hf.co/bartowski/Llama-3.2-3B-Instruct-GGUF",
            "hf.co/bartowski/Llama-3.2-3B-Instruct-GGUF:Q8_0": "hf.co/bartowski/Llama-3.2-3B-Instruct-GGUF:Q8_0",
        ]
        for (pasted, name) in cases {
            XCTAssertEqual(ModelPullModel.modelName(from: pasted), name)
        }
    }

    func testABlankNameStartsNothing() {
        let model = ModelPullModel()
        XCTAssertFalse(model.start("  ", pull: { _ in Progress.makeStream().stream }, refresh: {}, onFinished: {}))
        XCTAssertFalse(model.isPulling)
    }
}

final class OllamaEmbeddingTests: XCTestCase {

    private var server: ScriptedHTTPServer!

    override func tearDown() {
        server?.stop()
        server = nil
        super.tearDown()
    }

    private func provider(_ respond: @escaping @Sendable (String) -> String) throws -> OllamaEmbeddingProvider {
        server = try ScriptedHTTPServer(respond: respond)
        try server.start()
        return OllamaEmbeddingProvider(baseURL: server.baseURL)
    }

    func testABatchIsOneRequest() async throws {
        let provider = try provider { _ in ScriptedHTTPServer.json(#"{"embeddings":[[1,0],[],[0,1]]}"#) }
        let vectors = await provider.embed(batch: ["a", "b", "c"])
        XCTAssertEqual(vectors, [[1, 0], nil, [0, 1]])
        XCTAssertEqual(server.receivedBodies.count, 1)
    }

    func testQuestionsAndPassagesAreMarkedForTheModel() async throws {
        let marking = try provider { path in
            ScriptedHTTPServer.json(path.contains("api/embeddings") ? #"{"embedding":[1]}"# : #"{"embeddings":[[1],[1]]}"#)
        }
        _ = await marking.embed(batch: ["one", "two"])
        _ = await marking.embed(query: "which?")
        XCTAssertTrue(server.receivedBodies[0].contains("search_document: one"), server.receivedBodies[0])
        XCTAssertTrue(server.receivedBodies[0].contains("search_document: two"))
        XCTAssertTrue(server.receivedBodies[1].contains("search_query: which?"), server.receivedBodies[1])

        // A library indexed without the marks is searched without them.
        let older = await OllamaEmbeddingProvider(marksTask: false, baseURL: server.baseURL)
        _ = await older.embed(query: "which?")
        XCTAssertFalse(server.receivedBodies[2].contains("search_query"))
    }

    func testWhatTheSearchModelStillNeedsIsKnown() async throws {
        let without = try provider { _ in ScriptedHTTPServer.json(#"{"models":[{"name":"qwen3:8b"},{"name":"nomic-embed-text-v2-moe:latest"}]}"#) }
        var readiness = await without.readiness()
        XCTAssertEqual(readiness, .missingModel)
        server.stop()
        readiness = await without.readiness()
        XCTAssertEqual(readiness, .notRunning)
        let with = try provider { _ in ScriptedHTTPServer.json(#"{"models":[{"name":"nomic-embed-text:latest"}]}"#) }
        readiness = await with.readiness()
        XCTAssertEqual(readiness, .ready)
    }

    func testALibrarysEmbedderIsKnownByItsID() {
        XCTAssertEqual(OllamaEmbeddingProvider().id, "ollama:nomic-embed-text+task")
        let current = EmbedderID.ollamaModel(in: "ollama:nomic-embed-text+task")
        XCTAssertEqual(current?.model, "nomic-embed-text")
        XCTAssertEqual(current?.marksTask, true)
        let older = EmbedderID.ollamaModel(in: "ollama:nomic-embed-text")
        XCTAssertEqual(older?.model, "nomic-embed-text")
        XCTAssertEqual(older?.marksTask, false)
        XCTAssertNil(EmbedderID.ollamaModel(in: "apple"))
        XCTAssertEqual(EmbedderID.label("ollama:nomic-embed-text+task"), EmbedderID.label("ollama:nomic-embed-text"))
    }

    func testAnOlderOllamaIsAskedOneTextAtATime() async throws {
        let provider = try provider { path in
            path.contains("api/embeddings")
                ? ScriptedHTTPServer.json(#"{"embedding":[0.5,1]}"#)
                : ScriptedHTTPServer.json("404 page not found", status: 404)
        }
        let vectors = await provider.embed(batch: ["a", "b"])
        XCTAssertEqual(vectors, [[0.5, 1], [0.5, 1]])
        let usable = await provider.probe()
        XCTAssertTrue(usable)
    }

    func testAMissingModelIsNotUsable() async throws {
        let provider = try provider { _ in ScriptedHTTPServer.json(#"{"error":"model not found"}"#, status: 404) }
        let usable = await provider.probe()
        XCTAssertFalse(usable)
        let vectors = await provider.embed(batch: ["a", "b"])
        XCTAssertEqual(vectors, [nil, nil])
    }
}
