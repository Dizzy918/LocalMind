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

    func testAFolderGivenToAProjectIsFollowed() async throws {
        let chats = DataStore(baseDirectoryOverride: root.appendingPathComponent("chats"))
        let project = Project(name: "Bread")
        chats.saveProject(project)
        try write("bread.txt", "Knead the dough for ten minutes.")
        try write("empty.txt", "  ")
        await store.imports.add([folder], to: store, for: project, in: chats)
        try await settle()
        let added = try XCTUnwrap(store.documents.first)
        XCTAssertEqual(names, ["Recipes/bread.txt"])
        XCTAssertEqual(store.collection(ofFolder: watchedPath), "Bread")

        try write("rye.txt", "Rye rises slowly.")
        await store.syncWatchedFolders()
        try await settle()
        XCTAssertEqual(names, ["Recipes/bread.txt", "Recipes/rye.txt"])
        XCTAssertEqual(store.collections, ["Bread"])
        XCTAssertTrue(store.documents.contains { $0.id == added.id }, "not read a second time")

        // Added again, it isn't there twice.
        await store.imports.add([folder], to: store, for: project, in: chats)
        try await settle()
        XCTAssertEqual(store.documents.count, 2)

        // Its files go with the project, but not one moved elsewhere.
        store.setCollection("Baking", for: added)
        let saved = try XCTUnwrap(chats.project(withID: project.id))
        let own = try XCTUnwrap(saved.ownCollection(in: chats, store: store))
        store.dissolveCollection(own, deletingDocuments: true, stoppingFolders: true)
        XCTAssertEqual(store.watchedFolders, [])
        XCTAssertEqual(names, ["Recipes/bread.txt"])
        XCTAssertEqual(store.collections, ["Baking"])
    }

    /// The folder's sync added it a second time.
    func testAFileAddedByHandIsNotAddedAgainByItsFolder() async throws {
        try write("bread.txt", "Knead the dough for ten minutes.")
        try write("rye.txt", "Rye rises slowly.")
        await store.imports.add([folder.appendingPathComponent("bread.txt")], to: store)
        let added = try XCTUnwrap(store.documents.first)
        await store.addWatchedFolder(folder)
        try await settle()
        XCTAssertEqual(names, ["bread.txt", "rye.txt"])
        XCTAssertEqual(store.documents.first { $0.name == "bread.txt" }?.id, added.id)
        XCTAssertEqual(store.documentCount(inCollection: "Recipes"), 2)
    }

    /// A folder's listing leaves these out, so its sync took them for deleted.
    func testAZipAddedByHandStaysWhenItsFolderIsFollowed() async throws {
        let chats = DataStore(baseDirectoryOverride: root.appendingPathComponent("chats"))
        let project = Project(name: "Bread")
        chats.saveProject(project)
        try write("bread.txt", "Knead the dough for ten minutes.")
        try write("old.zip", "not a real archive")
        await store.addDocument(
            name: "old.zip", text: "Grandmother's rolls need milk.", collection: "Bread",
            addedFrom: folder.appendingPathComponent("old.zip").path
        )
        chats.keep("Bread", forOwner: project.id)
        await store.imports.add([folder], to: store, for: project, in: chats)
        try await settle()
        XCTAssertEqual(store.watchedFolders.count, 1)
        XCTAssertEqual(names, ["Recipes/bread.txt", "old.zip"])
    }

    /// The next new file went to a new collection of the old name.
    func testNewFilesFollowARenamedCollection() async throws {
        try write("bread.txt", "Knead the dough for ten minutes.")
        await store.addWatchedFolder(folder)
        try await settle()
        store.renameCollection("Recipes", to: "Baking")
        try write("rye.txt", "Rye rises slowly.")
        await store.syncWatchedFolders()
        try await settle()
        XCTAssertEqual(store.collections, ["Baking"])
        XCTAssertEqual(store.documentCount(inCollection: "Baking"), 2)

        KnowledgeBaseStore.waitForPendingSaves()
        XCTAssertEqual(makeStore().collection(ofFolder: watchedPath), "Baking")

        store.dissolveCollection("Baking", deletingDocuments: false)
        try write("soup.txt", "Simmer the lentils with cumin.")
        await store.syncWatchedFolders()
        try await settle()
        XCTAssertEqual(store.documents.count, 3)
        XCTAssertEqual(store.collections, [])
    }

    func testDocumentsAreFoundByTheirWords() async throws {
        try write("bread.txt", "Knead the dough for ten minutes, then let it prove in a warm crème brûlée dish.")
        try write("soup.txt", "Simmer the lentils with cumin.")
        await store.addWatchedFolder(folder)
        try await settle()
        let bread = try XCTUnwrap(store.documents.first { $0.name == "bread.txt" })
        let phrase = await store.documents(saying: "TEN  minutes")
        XCTAssertEqual(phrase.keys.map { $0 }, [bread.id])
        XCTAssertEqual(phrase[bread.id]?.term, "ten minutes")
        let words = await store.documents(saying: "dough brulee")
        XCTAssertEqual(words[bread.id]?.term, "brûlée")
        XCTAssertEqual(words[bread.id]?.snippet, "…utes, then let it prove in a warm crème brûlée dish.")
        let both = await store.documents(saying: "dough cumin")
        XCTAssertTrue(both.isEmpty, "not from two documents")
        let short = await store.documents(saying: "th")
        XCTAssertTrue(short.isEmpty)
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

    func testAFileAddedByHandIsReadAgainWhenItChanges() async throws {
        try write("bread.txt", "Knead the dough for ten minutes.")
        let file = folder.appendingPathComponent("bread.txt")
        await store.imports.add([file], to: store)
        let added = try XCTUnwrap(store.documents.first)
        store.setCollection("Baking", for: added)
        await store.updateChangedFiles()
        XCTAssertEqual(store.documents.first?.id, added.id, "not read again unchanged")

        try write("bread.txt", "Let the sourdough prove overnight.", modified: Date().addingTimeInterval(60))
        await store.updateChangedFiles()
        let updated = try XCTUnwrap(store.documents.first)
        XCTAssertEqual(store.documents.count, 1)
        XCTAssertEqual(store.text(of: updated), "Let the sourdough prove overnight.")
        XCTAssertEqual(updated.collection, "Baking")
        XCTAssertEqual(updated.addedAt, added.addedAt)
        XCTAssertEqual(updated.id, added.id, "an answer's sources still find it")

        // Emptied, then gone: what was read stays.
        try write("bread.txt", " ", modified: Date().addingTimeInterval(120))
        await store.updateChangedFiles()
        try FileManager.default.removeItem(at: file)
        await store.updateChangedFiles()
        XCTAssertEqual(store.documents.map(\.id), [updated.id])

        // Removed while its new version was being read.
        store.deleteDocument(updated)
        let count = await store.addDocument(name: "bread.txt", text: "Bake it.", addedFrom: file.path, updating: updated.id)
        XCTAssertEqual(count, 0)
        XCTAssertTrue(store.isEmpty)
    }

    func testAProjectsFilesGoIntoACollectionOfItsOwn() async throws {
        let chats = DataStore(baseDirectoryOverride: root.appendingPathComponent("chats"))
        let thesis = Project(name: "Recipes")
        chats.saveProject(thesis)
        // The name is taken by a collection that isn't the project's.
        await store.addDocument(name: "old.txt", text: "Simmer the lentils.", collection: "Recipes")
        try write("bread.txt", "Let the sourdough prove overnight.")
        try write("empty.txt", " ")
        let files = ["bread.txt", "empty.txt"].map(folder.appendingPathComponent)
        await store.imports.add(files, to: store, for: thesis, in: chats)
        let saved = try XCTUnwrap(chats.project(withID: thesis.id))
        XCTAssertEqual(saved.knowledgeCollections, ["Recipes files"])
        XCTAssertEqual(store.documents.first { $0.name == "bread.txt" }?.collection, "Recipes files")
        XCTAssertTrue(store.imports.ownerProblem?.text.contains("empty.txt") == true)
        XCTAssertNil(store.imports.ownerID)

        // More go to the same place, and a second project has its own copy.
        try write("rye.txt", "Rye needs a sour starter.")
        await store.imports.add([folder.appendingPathComponent("rye.txt")], to: store, for: saved, in: chats)
        XCTAssertEqual(store.documentCount(inCollection: "Recipes files"), 2)
        let second = Project(name: "Baking")
        chats.saveProject(second)
        await store.imports.add([files[0]], to: store, for: second, in: chats)
        XCTAssertEqual(store.documentCount(inCollection: "Recipes files"), 2)
        XCTAssertEqual(store.documentCount(inCollection: "Baking"), 1)

        let agent = Agent(name: "Baker", systemPrompt: "You bake.")
        chats.saveAgent(agent)
        await store.imports.add([files[0]], to: store, for: agent, in: chats)
        XCTAssertEqual(chats.agent(withID: agent.id)?.knowledgeCollections, ["Baker"])
        XCTAssertEqual(chats.agent(withID: agent.id)?.useKnowledgeBase, true)

        // The books icon goes by what a chat's answers draw on.
        let baker = chats.agent(withID: agent.id)
        XCTAssertFalse(DocumentsInUse(everywhere: false, agent: nil, project: Project(name: "Empty")).isOn)
        XCTAssertTrue(DocumentsInUse(everywhere: false, agent: nil, project: saved).isOn)
        XCTAssertTrue(DocumentsInUse(everywhere: false, agent: baker, project: nil).isOn)
    }

    func testAProjectsCollectionFollowsItsName() async throws {
        let chats = DataStore(baseDirectoryOverride: root.appendingPathComponent("chats"))
        try write("bread.txt", "Let the sourdough prove overnight.")
        let file = folder.appendingPathComponent("bread.txt")
        let project = Project(name: "Bread")
        chats.saveProject(project)
        await store.imports.add([file], to: store, for: project, in: chats)
        let before = try XCTUnwrap(chats.project(withID: project.id))
        XCTAssertEqual(before.ownCollection(in: chats, store: store), "Bread")
        var renamed = before
        renamed.name = "Baking"
        chats.saveProject(renamed)
        renamed.renameFiles(from: before, in: chats, store: store)
        XCTAssertEqual(store.collections, ["Baking"])
        XCTAssertEqual(chats.project(withID: project.id)?.knowledgeCollections, ["Baking"])

        XCTAssertEqual(chats.readers(ofCollection: "Baking"), "the Baking project")
        XCTAssertNil(chats.readers(ofCollection: "Bread"))

        // Once an agent draws on it too, it isn't the project's alone.
        chats.saveAgent(Agent(name: "Baker", systemPrompt: "You bake.", useKnowledgeBase: true, knowledgeCollections: ["Baking"]))
        XCTAssertEqual(chats.readers(ofCollection: "Baking"), "the Baking project and the Baker agent")
        XCTAssertNil(chats.project(withID: project.id)?.ownCollection(in: chats, store: store))
    }

    func testFilesPickedDuringAnImportComeNext() async throws {
        try write("bread.txt", "Let the sourdough prove overnight.")
        try write("rye.txt", "Rye needs a sour starter.")
        let store = store!
        async let first: Void = store.imports.add([folder.appendingPathComponent("bread.txt")], to: store)
        async let second: Void = store.imports.add([folder.appendingPathComponent("rye.txt")], to: store)
        _ = await (first, second)
        XCTAssertEqual(names, ["bread.txt", "rye.txt"])
        XCTAssertFalse(store.imports.isRunning)
    }

    func testTwoFilesWithOneNameAreTwoDocuments() async throws {
        try write("notes.txt", "Knead the dough for ten minutes.")
        let other = root.appendingPathComponent("Travel")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let second = other.appendingPathComponent("notes.txt")
        try "The ferry leaves at nine.".write(to: second, atomically: true, encoding: .utf8)
        let first = folder.appendingPathComponent("notes.txt")
        await store.imports.add([first, second], to: store)
        await store.imports.add([first], to: store)
        XCTAssertEqual(names, ["notes.txt", "notes.txt"])
        XCTAssertEqual(KnowledgeBaseView.sharedNames(in: store.documents), ["notes.txt"])
        let details = store.documents.map { KnowledgeBaseView.details(of: $0, naming: true) }
        XCTAssertTrue(details.contains { $0.hasSuffix("in Travel") } && details.contains { $0.hasSuffix("in Recipes") }, "\(details)")

        // Moved and added again: the same document.
        let moved = root.appendingPathComponent("notes.txt")
        try FileManager.default.moveItem(at: second, to: moved)
        await store.imports.add([moved], to: store)
        XCTAssertEqual(store.documents.count, 2)
    }

    func testRebuildingReadsAFileAddedByHandAgain() async throws {
        try write("bread.txt", "Let the sourdough prove overnight.")
        await store.addDocument(
            name: "bread.txt", text: "Lt th srdgh prv.", addedFrom: folder.appendingPathComponent("bread.txt").path
        )
        await store.reindexAll()
        XCTAssertEqual(store.documents.first.map(store.text(of:)), "Let the sourdough prove overnight.")
    }

    func testSeveralDocumentsMoveAndGoTogether() async throws {
        for name in ["One", "Two", "Three"] { await store.addDocument(name: name, text: "About \(name).") }
        let two = store.documents.filter { $0.name != "Three" }
        store.setCollection(" Numbers ", for: two)
        XCTAssertEqual(store.documentCount(inCollection: "Numbers"), 2)
        // The same name in other letters is the same collection, unless all of it moves.
        store.setCollection("numbers", for: store.documents.filter { $0.name == "Three" })
        XCTAssertEqual(store.documentCount(inCollection: "Numbers"), 3)
        store.setCollection("numbers", for: store.documents)
        XCTAssertEqual(store.documentCount(inCollection: "numbers"), 3)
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

    /// What a lone document is about is in every passage of it, and counted
    /// for nothing.
    func testAQuestionAboutTheOnlyDocumentGetsIt() async throws {
        let rules = ["Insurance is kept for as long as the plates are.", "Proof of insurance comes from the company, on paper.",
                     "Insurance from another state isn't accepted.", "A lapse of insurance is fined by the day.",
                     "The insurance is in the name of the owner.", "Motorcycles have insurance for the season only."]
        for (number, rule) in rules.enumerated() { await store.addDocument(name: "Insurance rules \(number + 1)", text: rule) }
        let question = "Do I need insurance to register my car?"
        let hits = await store.retrieve(question, onlyIfAbout: question)
        XCTAssertFalse(hits.isEmpty)
        let poem = "Write a short poem about autumn rain falling on city roofs"
        let unasked = await store.retrieve(poem, onlyIfAbout: poem)
        XCTAssertTrue(unasked.isEmpty, "\(unasked.map(\.documentName))")
    }

    /// A bank statement has its dates in numbers and the same few shops in
    /// every passage, so a question about one seemed to be about nothing in it.
    func testAQuestionAboutRowsOfASpreadsheetGetsIt() async throws {
        let shops = ["Lidl", "Billa", "Shell", "Netflix"]
        let rows = (0..<240).map { (row: Int) -> String in
            let month = row / 40 + 1
            let day = row % 28 + 1
            let amount = row * 37 % 90 + 5
            return String(format: "2026-%02d-%02d,", month, day) + shops[row % 4] + ",\(amount)"
        }
        let text = try XCTUnwrap(SpreadsheetText.delimited("Date,Shop,Amount\n" + rows.joined(separator: "\n"), named: "Bank", fileExtension: "csv"))
        await store.addDocument(name: "Bank.csv", text: text)
        await store.addDocument(name: "Rent", text: "The tenant pays the rent on the first day of each month.")

        let spent = "How much did I spend at Lidl in March?"
        let hits = await store.retrieve(spent, onlyIfAbout: spent)
        XCTAssertTrue(hits.contains { $0.documentName == "Bank.csv" }, "\(hits.map(\.documentName))")
        // No word of this is in it.
        let month = "How much did I spend altogether in March?"
        let inMonth = await store.retrieve(month, onlyIfAbout: month)
        XCTAssertTrue(inMonth.contains { $0.documentName == "Bank.csv" }, "\(inMonth.map(\.documentName))")
        for sum in ["What is 15% of 80?", "What time is it in Tokyo?"] {
            let nothing = await store.retrieve(sum, context: spent + "\n" + sum, onlyIfAbout: sum)
            XCTAssertTrue(nothing.isEmpty, sum)
        }
        let poem = "Write a short poem about autumn rain falling on Netflix"
        let unasked = await store.retrieve(poem, onlyIfAbout: poem)
        XCTAssertTrue(unasked.isEmpty, "\(unasked.map(\.documentName))")
    }

    /// "What do I have tomorrow?" has no word in common with a calendar.
    func testAQuestionAboutADayGetsTheCalendar() async throws {
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date()
        let day = tomorrow.formatted(.verbatim("\(year: .defaultDigits)\(month: .twoDigits)\(day: .twoDigits)", timeZone: .current, calendar: Calendar(identifier: .gregorian)))
        let events = "BEGIN:VCALENDAR\nBEGIN:VEVENT\nDTSTART;VALUE=DATE:\(day)\nSUMMARY:Choir practice\nEND:VEVENT\nEND:VCALENDAR"
        await store.addDocument(name: "Home.ics", text: try XCTUnwrap(CalendarAndContactsText.calendar(events)))
        for number in 1...6 { await store.addDocument(name: "Rent \(number)", text: "The tenant of flat \(number) pays the rent on the first day of each month.") }
        let question = "What do I have tomorrow?"
        let hits = await store.retrieve(question, onlyIfAbout: question)
        XCTAssertTrue(hits.contains { $0.documentName == "Home.ics" }, "\(hits.map(\.documentName))")
        let after = await store.retrieve("And on Friday?", context: question + "\nChoir practice.\nAnd on Friday?", onlyIfAbout: "And on Friday?")
        XCTAssertTrue(after.contains { $0.documentName == "Home.ics" }, "\(after.map(\.documentName))")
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
