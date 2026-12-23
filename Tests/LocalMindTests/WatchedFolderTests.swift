//
//  WatchedFolderTests.swift
//  LocalMindTests
//
//  Keeping a watched folder's files and the knowledge base in step, with
//  real files and on-device embeddings, in a store of the tests' own.
//

import AppKit
import XCTest
@testable import LocalMind

@MainActor
final class WatchedFolderTests: XCTestCase {

    private var root: URL!
    private var folder: URL!
    private var store: KnowledgeBaseStore!

    override func setUpWithError() throws {
        try super.setUpWithError()
        try XCTSkipUnless(EmbeddingService.isAvailable, "no on-device embeddings here")
        root = FileManager.default.temporaryDirectory
            // On a Mac this is behind a link (/var is /private/var), which
            // is a case of its own.
            .appendingPathComponent("LocalMindWatched-\(UUID().uuidString)")
        folder = root.appendingPathComponent("Recipes")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = makeStore()
    }

    override func tearDown() {
        store = nil
        if let root { try? FileManager.default.removeItem(at: root) }
        super.tearDown()
    }

    private func makeStore() -> KnowledgeBaseStore {
        KnowledgeBaseStore(directoryOverride: root.appendingPathComponent("store"))
    }

    private func write(_ name: String, _ text: String, modified: Date? = nil) throws {
        let url = folder.appendingPathComponent(name)
        try text.write(to: url, atomically: true, encoding: .utf8)
        if let modified {
            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        }
    }

    private var watchedPath: String { store.watchedFolders.first ?? "" }

    private var names: [String] { store.documents.map(\.name).sorted() }

    private func settle() async throws {
        let start = Date()
        while store.isSyncing, Date().timeIntervalSince(start) < 20 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    func testAFolderIsImportedAndKeptInStep() async throws {
        try write("bread.txt", "Knead the dough for ten minutes.")
        try write("soup.txt", "Simmer the lentils with cumin.")
        await store.addWatchedFolder(folder)
        try await settle()
        XCTAssertEqual(names, ["bread.txt", "soup.txt"])
        XCTAssertEqual(store.collections, ["Recipes"])

        try write("bread.txt", "Let the sourdough prove overnight.", modified: Date().addingTimeInterval(60))
        try FileManager.default.removeItem(at: folder.appendingPathComponent("soup.txt"))
        await store.syncWatchedFolders()
        try await settle()
        XCTAssertEqual(names, ["bread.txt"])
        let hits = await store.retrieve("sourdough")
        XCTAssertTrue(hits.first?.text.contains("overnight") == true)

        // Written in the background: read too soon, it's the save before.
        KnowledgeBaseStore.waitForPendingSaves()
        let relaunched = makeStore()
        XCTAssertEqual(relaunched.documents.map(\.name), ["bread.txt"])
        XCTAssertEqual(relaunched.watchedFolders, store.watchedFolders)
    }

    func testADeletedDocumentStaysOut() async throws {
        try write("bread.txt", "Knead the dough for ten minutes.")
        await store.addWatchedFolder(folder)
        try await settle()
        store.deleteDocument(try XCTUnwrap(store.documents.first))
        await store.syncWatchedFolders()
        try await settle()
        XCTAssertEqual(names, [])
        XCTAssertEqual(store.excludedFileCount(inFolder: watchedPath), 1)

        await store.includeExcludedFiles(inFolder: watchedPath)
        try await settle()
        XCTAssertEqual(names, ["bread.txt"])
    }

    /// The sheet can be closed meanwhile: what was read, and what wasn't, is
    /// the store's to say.
    func testAddingAFolderSaysWhatCouldntBeRead() async throws {
        let wasOn = UserDefaults.standard.object(forKey: "useKnowledgeBase")
        defer { UserDefaults.standard.set(wasOn, forKey: "useKnowledgeBase") }
        try write("bread.txt", "Knead the dough for ten minutes.")
        try write("empty.txt", "  ")
        try write("icon.png", "not much of a picture")
        await store.imports.add([folder], to: store)
        XCTAssertEqual(names, ["Recipes/bread.txt"])
        XCTAssertEqual(store.imports.problem, "Left out 1 picture with no words in it.\nCouldn't index 1 file: Recipes/empty.txt")
        XCTAssertFalse(store.imports.isRunning)
        XCTAssertTrue(UserDefaults.standard.bool(forKey: "useKnowledgeBase"))
    }

    func testSeveralDocumentsMoveAndGoTogether() async throws {
        for name in ["One", "Two", "Three"] { await store.addDocument(name: name, text: "About \(name).") }
        let two = store.documents.filter { $0.name != "Three" }
        store.setCollection(" Numbers ", for: two)
        XCTAssertEqual(store.documentCount(inCollection: "Numbers"), 2)
        store.deleteDocuments(two)
        XCTAssertEqual(names, ["Three"])
        let hits = await store.retrieve("About One")
        XCTAssertFalse(hits.contains { $0.documentName == "One" })
    }

    func testSearchingACollectionLeavesTheRestOut() async throws {
        try write("bread.txt", "Knead the sourdough for ten minutes.")
        await store.addWatchedFolder(folder)
        try await settle()
        await store.addDocument(name: "Diary", text: "The sourdough starter was a gift.", collection: "Private")

        let everywhere = await store.retrieve("sourdough")
        XCTAssertEqual(Set(everywhere.map(\.documentName)), ["bread.txt", "Diary"])
        // Answered from the index of everything, narrowed to the collection.
        let recipes = await store.retrieve("sourdough", collections: ["Recipes"])
        XCTAssertEqual(recipes.map(\.documentName), ["bread.txt"])
    }

    /// With documents on for every chat, a poem came with the lease as its
    /// source.
    func testAQuestionAboutSomethingElseGetsNoPassages() async throws {
        for (name, text) in [
            ("Rent", "The tenant pays the rent on the first day of each month."),
            ("Pets", "Dogs are welcome in the house and are kept on a lead in the hallway."),
            ("Repairs", "The landlord repairs the boiler within a week."),
            ("Deposit", "The deposit is two months of rent and is returned within thirty days."),
            ("Cellar", "Bicycles are stored in the cellar, prams under the stairs."),
        ] { await store.addDocument(name: name, text: text) }

        let poem = "Write a short poem about autumn rain falling on city roofs"
        let unasked = await store.retrieve(poem, onlyIfAbout: poem)
        XCTAssertTrue(unasked.isEmpty, "\(unasked.map(\.documentName))")
        let asked = await store.retrieve(poem)
        XCTAssertFalse(asked.isEmpty, "a search that's asked for finds what comes nearest")
        let pets = "Are dogs allowed in the hallway of the house?"
        let hits = await store.retrieve(pets, onlyIfAbout: pets)
        XCTAssertEqual(hits.first?.documentName, "Pets")
        // A follow-up is about what came before it.
        let later = "And what about cats, parrots and goldfish then?"
        let followUp = await store.retrieve(later, context: pets + "\n" + later, onlyIfAbout: later)
        XCTAssertFalse(followUp.isEmpty)
    }

    /// The on-device model reads English. A document it can't make sense of
    /// is still added and found by its words.
    func testADocumentInAnotherLanguageIsFoundByItsWords() async throws {
        let added = await store.addDocument(name: "Рецепти", text: "Месете тестото десет минути и го оставете на топло.")
        XCTAssertGreaterThan(added, 0)
        await store.addDocument(name: "Numbers", text: "4821 7730 1956 0042")
        XCTAssertEqual(names, ["Numbers", "Рецепти"])
        let bread = await store.retrieve("тестото")
        XCTAssertEqual(bread.first?.documentName, "Рецепти")
        // Asked with another form of the word than the document has.
        await store.addDocument(name: "Договор", text: "Срокът на договора за наем е две години.")
        let lease = await store.retrieve("Кога изтича договорът?")
        XCTAssertEqual(lease.first?.documentName, "Договор")
        let number = await store.retrieve("7730")
        XCTAssertEqual(number.first?.documentName, "Numbers")
    }

    /// Two documents that say nearly the same are told apart by their names.
    func testADocumentIsFoundByItsName() async throws {
        await store.addDocument(name: "Договор 2023.pdf", text: "Домашни любимци не се допускат в жилището.")
        await store.addDocument(name: "Договор 2024.pdf", text: "Домашни любимци се допускат в жилището.")
        for year in ["2023", "2024"] {
            let hits = await store.retrieve("Какво пише в договора от \(year) за домашни любимци?")
            XCTAssertEqual(hits.first?.documentName, "Договор \(year).pdf")
        }
        XCTAssertEqual(store.documents.map(KnowledgeBaseStore.searchableName).sorted(), ["Договор 2023", "Договор 2024"])
    }

    /// "And for how long?" says nothing of what it's about: the chat does.
    func testAFollowUpIsFoundByWhatItFollows() async throws {
        await store.addDocument(name: "Котел.pdf", text: "Гаранцията на котела важи седем години. Ремонтите се правят от Топлотехника.")
        await store.addDocument(name: "Договор.pdf", text: "Наемът се плаща до пето число. Договорът важи две години.")
        let context = "Каква е гаранцията на котела?\nКотелът има гаранция.\nА колко години важи?"
        let boiler = await store.retrieve("А колко години важи?", context: context)
        XCTAssertEqual(boiler.first?.documentName, "Котел.pdf")
        // One that names something else isn't held to the subject before.
        let rent = await store.retrieve("А наемът кога се плаща?", context: context + "\nА наемът кога се плаща?")
        XCTAssertEqual(rent.first?.documentName, "Договор.pdf")
    }

    func testAFolderThatIsGoneKeepsItsDocuments() async throws {
        try write("bread.txt", "Knead the dough for ten minutes.")
        await store.addWatchedFolder(folder)
        try await settle()
        XCTAssertNil(DocumentImporter.datedFiles(inFolder: root.appendingPathComponent("elsewhere")))
        try FileManager.default.moveItem(at: folder, to: root.appendingPathComponent("unplugged"))
        await store.syncWatchedFolders()
        try await settle()
        XCTAssertEqual(names, ["bread.txt"])
    }

    func testChangesMadeWhileItsDriveWasAwayAreCaughtUp() async throws {
        try write("bread.txt", "Knead the dough for ten minutes.")
        await store.addWatchedFolder(folder)
        try await settle()

        // Quit; the folder changes; LocalMind is opened again.
        KnowledgeBaseStore.waitForPendingSaves()
        store = makeStore()
        try write("soup.txt", "Simmer the lentils with cumin.")
        XCTAssertEqual(names, ["bread.txt"])

        // Another drive says nothing about this folder…
        let center = NSWorkspace.shared.notificationCenter
        func mount(_ path: String) {
            center.post(name: NSWorkspace.didMountNotification, object: NSWorkspace.shared,
                        userInfo: [NSWorkspace.volumeURLUserInfoKey: URL(fileURLWithPath: path)])
        }
        mount("/Volumes/Somewhere else")
        XCTAssertFalse(store.isSyncing)

        // …and its own brings it up to date.
        mount((watchedPath as NSString).deletingLastPathComponent)
        let start = Date()
        while names.count < 2, Date().timeIntervalSince(start) < 20 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        try await settle()
        XCTAssertEqual(names, ["bread.txt", "soup.txt"])
    }

    func testAFolderStoppedPartWayAddsNothingMore() async throws {
        for number in 0..<30 {
            try write("note\(number).txt", "Note number \(number) is about baking bread at home.")
        }
        let adding = Task { await store.addWatchedFolder(folder) }
        let start = Date()
        while store.documents.isEmpty, Date().timeIntervalSince(start) < 20 {
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        store.removeWatchedFolder(watchedPath)
        await adding.value
        try await settle()
        XCTAssertEqual(names, [], "the rest of the folder was imported after it stopped being watched")
        XCTAssertEqual(store.watchedFolders, [])
    }
}
