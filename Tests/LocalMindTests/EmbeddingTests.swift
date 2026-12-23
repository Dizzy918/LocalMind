//
//  EmbeddingTests.swift
//  LocalMindTests
//
//  Covers the deterministic, model-independent parts of EmbeddingService —
//  cosine similarity and the document chunker — so retrieval math stays
//  correct regardless of whether NLEmbedding models are present in CI.
//

import XCTest
@testable import LocalMind

final class EmbeddingTests: XCTestCase {

    // MARK: - Cosine similarity

    func testCosineOfIdenticalVectorsIsOne() {
        let v = [1.0, 2.0, 3.0, 4.0]
        XCTAssertEqual(EmbeddingService.cosineSimilarity(v, v), 1.0, accuracy: 1e-9)
    }

    func testCosineOfOrthogonalVectorsIsZero() {
        XCTAssertEqual(EmbeddingService.cosineSimilarity([1, 0], [0, 1]), 0.0, accuracy: 1e-9)
    }

    func testCosineOfOppositeVectorsIsMinusOne() {
        XCTAssertEqual(EmbeddingService.cosineSimilarity([1, 0], [-1, 0]), -1.0, accuracy: 1e-9)
    }

    func testCosineMatchesTheTextbookFormulaOnEmbeddingSizedVectors() {
        var generator = SystemRandomNumberGenerator()
        let a = (0..<512).map { _ in Double.random(in: -1...1, using: &generator) }
        let b = (0..<512).map { _ in Double.random(in: -1...1, using: &generator) }
        let dot = zip(a, b).map(*).reduce(0, +)
        let norms = sqrt(a.map { $0 * $0 }.reduce(0, +)) * sqrt(b.map { $0 * $0 }.reduce(0, +))
        XCTAssertEqual(EmbeddingService.cosineSimilarity(a, b), dot / norms, accuracy: 1e-9)
        XCTAssertEqual(EmbeddingService.cosineSimilarity(a, a.map { $0 * 3 }), 1.0, accuracy: 1e-9)
    }

    func testCosineWithMismatchedLengthsIsZero() {
        XCTAssertEqual(EmbeddingService.cosineSimilarity([1, 2, 3], [1, 2]), 0.0)
    }

    func testCosineWithZeroVectorIsZero() {
        XCTAssertEqual(EmbeddingService.cosineSimilarity([0, 0], [1, 1]), 0.0)
    }

    // MARK: - Chunking

    func testShortTextProducesSingleChunk() {
        XCTAssertEqual(EmbeddingService.chunk("Hello world.", maxChars: 700), ["Hello world."])
    }

    func testParagraphsPackIntoOneChunkWhenTheyFit() {
        let chunks = EmbeddingService.chunk("Para one.\n\nPara two.\n\nPara three.", maxChars: 700)
        XCTAssertEqual(chunks.count, 1)
        XCTAssertTrue(chunks[0].contains("Para one."))
        XCTAssertTrue(chunks[0].contains("Para three."))
    }

    func testParagraphsSplitWhenExceedingMax() {
        let a = String(repeating: "a", count: 50)
        let b = String(repeating: "b", count: 50)
        XCTAssertEqual(EmbeddingService.chunk("\(a)\n\n\(b)", maxChars: 60).count, 2)
    }

    func testLongParagraphIsHardSplit() {
        // maxChars caps *new* content per chunk; carried-over overlap is added
        // on top, so the cap for the whole chunk is maxChars + overlapChars.
        let chunks = EmbeddingService.chunk(String(repeating: "x", count: 1000), maxChars: 300, overlapChars: 0)
        XCTAssertEqual(chunks.count, 4)
        XCTAssertTrue(chunks.allSatisfy { $0.count <= 300 })
    }

    func testLongParagraphSplitsAtSentenceEnds() {
        let text = "The deployment failed during startup. Engineers rolled back the release within minutes. A fix shipped the next day and the migration ran cleanly."
        let pieces = EmbeddingService.hardSplit(text, maxChars: 60)
        XCTAssertEqual(pieces, [
            "The deployment failed during startup.",
            "Engineers rolled back the release within minutes.",
            "A fix shipped the next day and the migration ran cleanly."
        ])
    }

    func testLongParagraphWithoutSentencesSplitsBetweenWords() {
        let text = String(repeating: "lorem ipsum dolor ", count: 20)
        let pieces = EmbeddingService.hardSplit(text, maxChars: 50)
        XCTAssertTrue(pieces.allSatisfy { $0.count <= 50 })
        let words = Set(["lorem", "ipsum", "dolor"])
        for piece in pieces {
            for word in piece.split(separator: " ") {
                XCTAssertTrue(words.contains(String(word)), "\(word) is a broken word")
            }
        }
    }

    func testRowsWithoutSentenceEndsSplitBetweenRows() {
        let rows = (1...30).map { day in
            "Item \(day) | 2024-01-\(day < 10 ? "0\(day)" : "\(day)") | \(day * 10)"
        }
        let pieces = EmbeddingService.hardSplit(rows.joined(separator: "\n"), maxChars: 100)
        XCTAssertGreaterThan(pieces.count, 1)
        XCTAssertEqual(pieces.flatMap { $0.components(separatedBy: "\n") }, rows, "every row stays whole")
    }

    func testJapaneseSplitsAfterFullStops() {
        let text = String(repeating: "東京タワーは高い。ラーメンは美味しい。日本は広い。", count: 3)
        let pieces = EmbeddingService.hardSplit(text, maxChars: 20)
        XCTAssertTrue(pieces.allSatisfy { $0.hasSuffix("。") })
    }

    // MARK: - Chunk overlap
    //
    // Without overlap, a fact that straddles a chunk boundary is cut so neither
    // half states it fully — the document plainly contains the answer and
    // retrieval still can't surface it.

    func testConsecutiveChunksCarryPrecedingContext() {
        let first = String(repeating: "alpha ", count: 40).trimmingCharacters(in: .whitespaces)
        let second = String(repeating: "beta ", count: 40).trimmingCharacters(in: .whitespaces)
        let chunks = EmbeddingService.chunk("\(first)\n\n\(second)", maxChars: 250, overlapChars: 60)

        XCTAssertGreaterThan(chunks.count, 1)
        XCTAssertTrue(chunks[1].contains("alpha"), "the second chunk should carry the tail of the first")
        XCTAssertTrue(chunks[1].contains("beta"), "…without losing its own content")
    }

    func testOverlapDoesNotStartMidWord() {
        let a = String(repeating: "windmill ", count: 30).trimmingCharacters(in: .whitespaces)
        let b = String(repeating: "seashore ", count: 30).trimmingCharacters(in: .whitespaces)
        let chunks = EmbeddingService.chunk("\(a)\n\n\(b)", maxChars: 250, overlapChars: 55)

        XCTAssertGreaterThan(chunks.count, 1)
        // The carried context begins at a word boundary, so no partial token.
        let carried = chunks[1].prefix(while: { $0 != "\n" })
        XCTAssertFalse(carried.hasPrefix("indmill"))
        XCTAssertFalse(carried.hasPrefix("dmill"))
    }

    func testSingleChunkIsUnaffectedByOverlap() {
        XCTAssertEqual(EmbeddingService.chunk("Just one short line.", maxChars: 700), ["Just one short line."])
    }

    // MARK: - Dimension consistency
    //
    // The bug these guard: `embed` used to return ~512-dim sentence vectors for
    // short text and fall back to ~300-dim word-centroid vectors for long or
    // out-of-vocabulary text. cosineSimilarity returns 0 across a size
    // mismatch, so mixed-dimension entries silently never matched. Every vector
    // on a device must now share one dimension.

    // MARK: - Stitching chunks back into source text
    //
    // Rebuilding a document whose original file has moved has to reconstruct
    // the text from what's indexed. Overlap makes that non-trivial: naively
    // rejoining would fold the carried context into the text a little more on
    // every rebuild.

    func testStitchDropsCarriedOverlap() {
        let first = "The release ships on Friday."
        // How applyOverlap builds a chunk: carried tail, blank line, own text.
        let second = "ships on Friday.\n\nMigrations run first."
        let stitched = KnowledgeBaseStore.stitch([first, second])

        XCTAssertEqual(stitched, "The release ships on Friday.\n\nMigrations run first.")
        XCTAssertEqual(stitched.components(separatedBy: "ships on Friday.").count - 1, 1,
                       "the carried sentence must appear once, not twice")
    }

    func testStitchLeavesNonOverlappedChunksAlone() {
        // Documents indexed before overlap existed must rejoin unchanged.
        let stitched = KnowledgeBaseStore.stitch(["Alpha content.", "Beta content."])
        XCTAssertEqual(stitched, "Alpha content.\n\nBeta content.")
    }

    func testStitchIsStableAcrossRepeatedRebuilds() {
        // Chunk → stitch → chunk → stitch must converge, or each rebuild would
        // grow the document.
        let source = (1...12).map { "Paragraph number \($0) with enough words to matter." }
            .joined(separator: "\n\n")
        let once = KnowledgeBaseStore.stitch(EmbeddingService.chunk(source, maxChars: 120, overlapChars: 40))
        let twice = KnowledgeBaseStore.stitch(EmbeddingService.chunk(once, maxChars: 120, overlapChars: 40))
        XCTAssertEqual(once, twice)
    }

    func testStitchDropsOverlapThatSpansParagraphs() {
        let stitched = KnowledgeBaseStore.stitch([
            "Intro.\n\nPoint one.\n\nPoint two.",
            "Point one.\n\nPoint two.\n\nPoint three.",
        ])
        XCTAssertEqual(stitched, "Intro.\n\nPoint one.\n\nPoint two.\n\nPoint three.")
    }

    // MARK: - Which document an import replaces, and what a sync picks up

    private func document(name: String, path: String? = nil, address: String? = nil) -> KnowledgeDocument {
        KnowledgeDocument(id: UUID(), name: name, addedAt: Date(), chunkCount: 1, sourcePath: path, webAddress: address)
    }

    func testPagesWithTheSameTitleAreKeptApart() {
        let page = document(name: "Docs — example.com", address: "https://example.com/a")
        func replaces(_ document: KnowledgeDocument, _ name: String, path: String? = nil, address: String? = nil) -> Bool {
            KnowledgeBaseStore.isSameDocument(document, name: name, sourcePath: path, webAddress: address)
        }
        XCTAssertFalse(replaces(page, page.name, address: "https://example.com/b"))
        XCTAssertTrue(replaces(page, "New title — example.com", address: "https://example.com/a"))
        XCTAssertFalse(replaces(page, page.name), "a file doesn't replace a page")

        let older = document(name: "Docs — example.com")
        XCTAssertTrue(replaces(older, older.name, address: "https://example.com/a"), "pages from before addresses were kept")
        XCTAssertTrue(replaces(document(name: "a.txt", path: "/n/a.txt"), "a.txt", path: "/n/a.txt"))
        XCTAssertFalse(replaces(document(name: "a.txt", path: "/n/a.txt"), "a.txt"))
    }

    func testAnOlderCopyCountsAsAChange() {
        let indexed = Date(timeIntervalSinceReferenceDate: 800_000_000.123)
        XCTAssertFalse(KnowledgeBaseStore.isChanged(indexed, since: indexed))
        XCTAssertTrue(KnowledgeBaseStore.isChanged(indexed.addingTimeInterval(-3600), since: indexed))
        XCTAssertTrue(KnowledgeBaseStore.isChanged(indexed.addingTimeInterval(1), since: indexed))
    }

    func testAFileCoveredByAnotherWatchedFolderStays() {
        XCTAssertTrue(KnowledgeBaseStore.isFile("/notes/work/a.md", onlyInFolder: "/notes", notIn: ["/other"]))
        XCTAssertFalse(KnowledgeBaseStore.isFile("/notes/work/a.md", onlyInFolder: "/notes", notIn: ["/notes/work"]))
        XCTAssertFalse(KnowledgeBaseStore.isFile("/notes/work/a.md", onlyInFolder: "/notes/work", notIn: ["/notes"]))
        XCTAssertFalse(KnowledgeBaseStore.isFile("/notesy/a.md", onlyInFolder: "/notes", notIn: []))
    }

    func testStitchHandlesEdgeCases() {
        XCTAssertEqual(KnowledgeBaseStore.stitch([]), "")
        XCTAssertEqual(KnowledgeBaseStore.stitch(["only"]), "only")
    }

    // MARK: - Lexical (BM25) search

    private func lexicalCorpus() -> (index: LexicalIndex, ids: [UUID]) {
        let ids = (0..<4).map { _ in UUID() }
        let index = LexicalIndex(documents: [
            (ids[0], "The deployment failed with error code E4021 during startup."),
            (ids[1], "Cooking pasta requires salted boiling water and good olive oil."),
            (ids[2], "Our release process runs migrations before restarting services."),
            (ids[3], "Error handling in Swift uses do, try, catch, and throws."),
        ])
        return (index, ids)
    }

    func testExactTokenRanksFirst() {
        // The case hybrid search exists for: an error code has a weak embedding
        // signal but an unmistakable literal match.
        let (index, ids) = lexicalCorpus()
        let scores = index.scores(for: "E4021")
        XCTAssertEqual(scores.count, 1)
        XCTAssertNotNil(scores[ids[0]])
    }

    func testRareTermsOutrankCommonOnes() {
        let (index, ids) = lexicalCorpus()
        let scores = index.scores(for: "migrations error")
        // "migrations" appears once, "error" twice — the rarer term should
        // pull its chunk above a chunk matching only the common one.
        XCTAssertGreaterThan(scores[ids[2]] ?? 0, scores[ids[3]] ?? 0)
    }

    func testUnmatchedQueryScoresNothing() {
        let (index, _) = lexicalCorpus()
        XCTAssertTrue(index.scores(for: "helicopter").isEmpty)
        XCTAssertTrue(index.scores(for: "").isEmpty)
    }

    func testChineseAndJapaneseTextIsSearchable() {
        let tower = UUID(), noodles = UUID()
        let index = LexicalIndex(documents: [
            (tower, "東京タワーの高さは333メートルです。"),
            (noodles, "ラーメンは日本の人気料理です。")
        ])
        let scores = index.scores(for: "東京")
        XCTAssertNotNil(scores[tower], "a word inside an unspaced sentence must match")
        XCTAssertNil(scores[noodles])
        XCTAssertEqual(LexicalIndex.tokenize("東京タワー"), ["東京", "京タ", "タワ", "ワー"])
        XCTAssertEqual(LexicalIndex.tokenize("iPhone用ケース"), ["iphone", "用ケ", "ケー", "ース"])
    }

    func testKoreanAndThaiWordsMatchInsideLongerRuns() {
        let meeting = UUID(), weather = UUID()
        let korean = LexicalIndex(documents: [
            (meeting, "서울에서 회의가 있습니다"),
            (weather, "오늘 날씨가 좋네요")
        ])
        XCTAssertNotNil(korean.scores(for: "서울")[meeting], "a Korean word with a particle attached must still match")
        XCTAssertNil(korean.scores(for: "서울")[weather])

        let bangkok = UUID()
        let thai = LexicalIndex(documents: [(bangkok, "ประชุมที่กรุงเทพพรุ่งนี้")])
        XCTAssertNotNil(thai.scores(for: "กรุงเทพ")[bangkok], "Thai has no spaces between words")
    }

    func testAccentsAndCaseDoNotMatter() {
        let cafe = UUID()
        let index = LexicalIndex(documents: [(cafe, "Meet at the Café Müller at noon.")])
        XCTAssertNotNil(index.scores(for: "cafe muller")[cafe])
    }

    func testEmptyIndexIsSafe() {
        let index = LexicalIndex(documents: [])
        XCTAssertTrue(index.isEmpty)
        XCTAssertTrue(index.scores(for: "anything").isEmpty)
    }

    // MARK: - Rank fusion

    func testAgreementBeatsASingleStrongMatch() {
        let agreed = UUID(), meaningOnly = UUID(), wordsOnly = UUID()
        // `agreed` is a close second in both; the others are first in one and
        // absent from the other.
        let fused = RankFusion.combined(
            words: [wordsOnly: 10, agreed: 9], meaning: [(meaningOnly, 0.9), (agreed, 0.85), (UUID(), 0.3)], trust: .strong
        )
        XCTAssertGreaterThan(fused[agreed] ?? 0, fused[meaningOnly] ?? 0)
        XCTAssertGreaterThan(fused[agreed] ?? 0, fused[wordsOnly] ?? 0)
    }

    func testFusionFallsBackToWordsAlone() {
        // Embeddings unavailable: the keyword leg alone must still rank.
        let a = UUID(), b = UUID()
        let fused = RankFusion.combined(words: [a: 3, b: 2], meaning: [], trust: .strong)
        XCTAssertGreaterThan(fused[a] ?? 0, fused[b] ?? 0)
    }

    func testAFollowUpIsMostlyAboutItsOwnWords() {
        let own = UUID(), both = UUID(), before = UUID()
        let words = RankFusion.words([own: 6, both: 5], inContext: [own: 6, both: 14, before: 9])
        XCTAssertEqual(words.sorted { $0.value > $1.value }.map(\.key), [both, own, before])

        let vector = RankFusion.vector([2, 0], inContext: [0, 8])
        XCTAssertEqual(vector, [1, 0.5], "however long each is")
        XCTAssertEqual(RankFusion.vector([2, 0], inContext: []), [2, 0])
        XCTAssertEqual(RankFusion.vector([2, 0], inContext: [0, 0]), [2, 0])
    }

    func testEmbeddingsShareOneDimensionAcrossShortAndLongText() throws {
        try XCTSkipUnless(EmbeddingService.isAvailable, "NLEmbedding models not present on this machine")

        let short = EmbeddingService.embed("Hello there, friend.")
        // Long enough that the whole-string sentence embedding may bail and
        // take the averaging path — which must stay in the same space.
        let long = EmbeddingService.embed(
            String(repeating: "The quick brown fox jumps over the lazy dog. ", count: 80)
        )

        let shortDim = try XCTUnwrap(short, "short text should embed")
        let longDim = try XCTUnwrap(long, "long text should embed")
        XCTAssertEqual(shortDim.count, longDim.count,
                       "all vectors must share one dimension or cosine similarity silently drops matches")
        // And they must actually be comparable (non-zero self-similarity path).
        XCTAssertEqual(EmbeddingService.cosineSimilarity(shortDim, shortDim), 1.0, accuracy: 1e-6)
    }
}

final class DocumentCollectionTests: XCTestCase {

    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalMindCollect-\(UUID().uuidString)")
        let fm = FileManager.default
        for dir in ["Notes/Sub", "Project/node_modules/pkg", "Project/src", "Viewer.app/Contents/Resources"] {
            try fm.createDirectory(at: root.appendingPathComponent(dir), withIntermediateDirectories: true)
        }
        for file in ["Notes/a.md", "Notes/Sub/b.txt", "Notes/skip.bin",
                     "Project/node_modules/pkg/readme.md", "Project/src/main.swift",
                     "Viewer.app/Contents/Resources/icon.png"] {
            try "text".write(to: root.appendingPathComponent(file), atomically: true, encoding: .utf8)
        }
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    func testDependencyFoldersAndPackagesAreSkipped() {
        // /var is a link to /private/var, and the enumerator may report either.
        let base = root.resolvingSymlinksInPath().path + "/"
        let found = DocumentImporter.collectSupportedFiles(from: [root])
            .map { $0.resolvingSymlinksInPath().path.replacingOccurrences(of: base, with: "") }
            .sorted()
        XCTAssertEqual(found, ["Notes/Sub/b.txt", "Notes/a.md", "Project/src/main.swift"])
    }

    func testAFoldersFilesAreNamedByTheirPathAndAFileByItsName() {
        let base: URL = root.resolvingSymlinksInPath()
        let notes = base.appendingPathComponent("Notes")
        let main = base.appendingPathComponent("Project/src/main.swift")
        XCTAssertEqual(
            KnowledgeBaseView.namedFiles(in: [notes, main]).map(\.name).sorted(),
            ["Notes/Sub/b.txt", "Notes/a.md", "main.swift"]
        )
    }
}

final class TextDecodingTests: XCTestCase {

    func testUTF8IsReadAndItsByteOrderMarkDropped() {
        let data = Data([0xEF, 0xBB, 0xBF]) + Data("naïve café".utf8)
        XCTAssertEqual(DocumentImporter.decodeText(data), "naïve café")
    }

    func testWindows1252TextIsReadInsteadOfFailing() {
        // "café – “quoted”" in Windows-1252: é = E9, en dash = 96, curly quotes = 93/94.
        let data = Data([0x63, 0x61, 0x66, 0xE9, 0x20, 0x96, 0x20, 0x93, 0x71, 0x94])
        XCTAssertEqual(DocumentImporter.decodeText(data), "café – “q”")
    }

    /// Some Windows tools leave the mark out; it came through with a NUL
    /// after every letter.
    func testUTF16WithoutItsMarkIsRead() {
        let text = "Datum;Betrag\n01.02.2024;Fünf Äpfel\n"
        XCTAssertEqual(DocumentImporter.decodeText(text.data(using: .utf16LittleEndian)!), text)
        XCTAssertEqual(DocumentImporter.decodeText(text.data(using: .utf16BigEndian)!), text)
    }

    func testASmallBinaryFileIsNotText() {
        XCTAssertNil(DocumentImporter.decodeText(Data([0, 1, 2, 0])))
        XCTAssertNil(DocumentImporter.decodeText(Data([0x4D, 0x5A, 0, 0, 3, 0, 0, 0, 4, 0, 0, 0])))
        XCTAssertEqual(DocumentImporter.decodeText(Data("plain".utf8)), "plain")
    }

    func testUTF16WithByteOrderMarkIsRead() {
        let data = "Résumé".data(using: .utf16)!  // includes a BOM
        XCTAssertEqual(DocumentImporter.decodeText(data), "Résumé")
    }
}

extension TextDecodingTests {
    func testBinaryDataIsNotText() {
        XCTAssertNil(DocumentImporter.decodeText(Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x00, 0x1A, 0xFF])))
    }
}

final class EmbeddingBatchTests: XCTestCase {

    /// Records how it was called, so batching can be checked without a model.
    private struct CountingProvider: EmbeddingProvider {
        let id = "counting"
        func embed(_ text: String) async -> [Double]? {
            text == "bad" ? nil : [Double(text.count), 1]
        }
        var canBeUnreachable = true
        func probe() async -> Bool { true }
    }

    func testPiecesKeepTheirOrderAndFailuresAreKeptWithoutAVector() async {
        let pieces = (0..<70).map { $0 == 40 ? "bad" : String(repeating: "x", count: $0 + 1) }
        let embedded = await CountingProvider().embedPieces(pieces, batchSize: 32)
        XCTAssertEqual(embedded.map(\.text), pieces)
        XCTAssertEqual(embedded.first?.vector, [1, 1])
        XCTAssertEqual(embedded.filter { $0.vector.isEmpty }.map(\.text), ["bad"], "found by its words only")
    }

    /// Nothing embedded: a server that stopped answering, or text the
    /// on-device model can't read, which is still worth searching by word.
    func testTextThatCannotBeEmbeddedIsKeptUnlessTheProviderWentAway() async {
        let gone = await CountingProvider().embedPieces(["bad", "bad"])
        XCTAssertTrue(gone.isEmpty)
        let unread = await CountingProvider(canBeUnreachable: false).embedPieces(["bad", "bad"])
        XCTAssertEqual(unread.map(\.text), ["bad", "bad"])
    }

    func testOllamaBatchReplyIsRead() {
        let data = Data(#"{"model":"nomic-embed-text","embeddings":[[0.1,0.2],[0.3,-0.4]]}"#.utf8)
        XCTAssertEqual(OllamaEmbeddingProvider.batchVectors(from: data), [[0.1, 0.2], [0.3, -0.4]])
        XCTAssertNil(OllamaEmbeddingProvider.batchVectors(from: Data(#"{"error":"not found"}"#.utf8)))
    }
}

final class CollectionSubscriptionTests: XCTestCase {

    func testFilesAreMatchedToTheirFolderAtAnyDepth() {
        XCTAssertTrue(KnowledgeBaseStore.isFile("/Users/a/Notes/x.md", inFolder: "/Users/a/Notes"))
        XCTAssertTrue(KnowledgeBaseStore.isFile("/Users/a/Notes/sub/x.md", inFolder: "/Users/a/Notes/"))
        // A sibling folder that shares the name's start isn't inside it.
        XCTAssertFalse(KnowledgeBaseStore.isFile("/Users/a/Notes2/x.md", inFolder: "/Users/a/Notes"))
    }

    func testExclusionsLastWhileTheFileIsInTheFolder() {
        let excluded: Set<String> = ["/w/kept.md", "/w/gone.md", "/other/x.md"]
        let after = KnowledgeBaseStore.excludedPaths(excluded, afterListing: "/w", livePaths: ["/w/kept.md", "/w/new.md"])
        // The deleted file still on disk stays out; one gone from the folder
        // is forgotten; another folder's exclusions are left alone.
        XCTAssertEqual(after, ["/w/kept.md", "/other/x.md"])
    }

    func testARenamedCollectionIsRenamedInPlace() {
        XCTAssertEqual(
            KnowledgeBaseStore.renamingSubscription(["Work", "Notes", "Recipes"], from: "Notes", to: "Journal"),
            ["Work", "Journal", "Recipes"]
        )
    }

    func testMergingIntoAListedCollectionDoesNotListItTwice() {
        XCTAssertEqual(
            KnowledgeBaseStore.renamingSubscription(["Work", "Notes"], from: "Notes", to: "Work"),
            ["Work"]
        )
    }

    func testOtherListsAreLeftAlone() {
        XCTAssertNil(KnowledgeBaseStore.renamingSubscription(nil, from: "Notes", to: "Journal"))
        XCTAssertEqual(KnowledgeBaseStore.renamingSubscription(["Work"], from: "Notes", to: "Journal"), ["Work"])
    }
}

final class KnowledgeChunkArchiveTests: XCTestCase {
    func testVectorsSurviveBeingPackedExactly() throws {
        let vector = [0.0, -1.5, .pi, 1e-300, -0.000123456789, .greatestFiniteMagnitude]
        let chunk = KnowledgeChunk(id: UUID(), documentID: UUID(), text: "hello", embedding: vector)
        let data = try JSONEncoder().encode(chunk)
        let decoded = try JSONDecoder().decode(KnowledgeChunk.self, from: data)
        XCTAssertEqual(decoded.embedding, vector)
        XCTAssertEqual(decoded.text, "hello")
        let json = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(json.contains("\"vector\""))
        XCTAssertFalse(json.contains("\"embedding\""), "the long form isn't written any more")
    }

    func testAnArchiveFromBeforeStillReads() throws {
        let id = UUID(), document = UUID()
        let old = """
        {"id":"\(id.uuidString)","documentID":"\(document.uuidString)","text":"old","embedding":[0.25,-0.5,1]}
        """
        let decoded = try JSONDecoder().decode(KnowledgeChunk.self, from: Data(old.utf8))
        XCTAssertEqual(decoded.embedding, [0.25, -0.5, 1])
        XCTAssertEqual(decoded.id, id)
    }

    func testAMemoryEntryRoundTripsAndOldOnesRead() throws {
        let entry = ChatMemoryEntry(id: UUID(), conversationID: UUID(), title: "T", text: "x",
                                    updatedAt: Date(timeIntervalSince1970: 100))
        let decoded = try JSONDecoder().decode(ChatMemoryEntry.self, from: JSONEncoder().encode(entry))
        XCTAssertEqual(decoded.text, "x")
        XCTAssertEqual(decoded.updatedAt, entry.updatedAt)

        // These had the numbers Apple's embeddings gave them.
        let old = """
        {"id":"\(UUID().uuidString)","conversationID":"\(UUID().uuidString)","title":"T","text":"x","embedding":[1,2],"updatedAt":100}
        """
        XCTAssertEqual(try JSONDecoder().decode(ChatMemoryEntry.self, from: Data(old.utf8)).text, "x")
    }

    func testPackedIsSmallerThanWrittenOut() throws {
        let vector = (0..<512).map { _ in Double.random(in: -1...1) }
        let packed = try JSONEncoder().encode(EmbeddingService.pack(vector))
        let written = try JSONEncoder().encode(vector)
        XCTAssertLessThan(packed.count, written.count * 2 / 3)
    }
}
