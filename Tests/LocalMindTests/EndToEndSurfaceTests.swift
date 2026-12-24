//
//  EndToEndSurfaceTests.swift
//  LocalMindTests
//
//  Whole-feature paths, run for real rather than against mocks: the Shortcuts
//  intents actually performed, the knowledge base built from real files on
//  disk, and the multi-agent surfaces driven by a live model.
//
//  These are the surfaces that had only ever been checked a piece at a time.
//  Every previous swap of a mock for something real in this project turned up a
//  defect that the unit suite was structurally unable to see, so the point here
//  is to run each feature the way a user does — end to end, with its real
//  inputs — and assert on what comes out the far side.
//
//  Anything needing a model skips cleanly when Ollama isn't running.
//

import AppIntents
import XCTest
@testable import LocalMind

// MARK: - Shortcuts / App Intents

/// Executes the intents' own `perform()` bodies.
///
/// The system's Shortcuts runtime can't be driven from a test — the `shortcuts`
/// CLI only runs shortcuts a user already created — but that layer is Apple's.
/// What's ours is the intent implementation and the automation path it calls,
/// and that had never been executed at all: registration in the app's
/// `Metadata.appintents` bundle was the only thing ever verified.
@MainActor
final class AppIntentExecutionTests: XCTestCase {

    private var testDir: URL!
    private var dataStore: DataStore!
    private var aiManager: AIServiceManager!
    private var generationService: ChatGenerationService!
    private var profileStore: ProfileStore!
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        testDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalMindIntents-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: testDir, withIntermediateDirectories: true)

        // A profile of the tests' own, signed in: whether these ran used to
        // depend on who was signed in on the machine.
        suiteName = "LocalMindIntents-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        dataStore = DataStore(baseDirectoryOverride: testDir, defaults: defaults)
        aiManager = AIServiceManager()
        generationService = ChatGenerationService(dataStore: dataStore, aiManager: aiManager)
        profileStore = ProfileStore(directoryOverride: testDir.appendingPathComponent("profiles"), defaults: defaults)
        profileStore.createProfile(displayName: "Tester", email: "", method: .guest)
        AppServices.register(
            dataStore: dataStore,
            aiManager: aiManager,
            generationService: generationService,
            profileStore: profileStore
        )
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: testDir)
        UserDefaults().removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func requireLiveBackend() async throws {
        let backend = try await LiveEnvironment.requireChatBackend()
        aiManager.setServiceForTesting(backend.service)
        // The pipeline answers with the backend's selected model; pin it so
        // an OpenAI-compatible server doesn't get the literal "default".
        await (backend.service as? OpenAICompatibleService)?.setModel(backend.model)
        try XCTSkipUnless(AppServices.isReadyForAutomation,
                          "automation needs a signed-in profile — skipping")
    }

    func testAskIntentReturnsAnAnswer() async throws {
        try await requireLiveBackend()

        let intent = AskLocalMindIntent()
        intent.prompt = "Reply with a single short sentence saying hello."
        intent.keepInHistory = true

        let result = try await intent.perform()
        let answer = result.value ?? ""

        XCTAssertFalse(answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       "a Shortcut has to receive text back, or it can't feed the rest of a workflow")
        XCTAssertFalse(answer.hasPrefix("⚠️"), "an error must throw, not come back as if it were the answer")
        // The <think> blocks of a reasoning model must never reach a Shortcut.
        XCTAssertFalse(answer.contains("<think>"))
    }

    func testAskIntentRespectsKeepInHistory() async throws {
        try await requireLiveBackend()

        let before = dataStore.conversations.count

        let keep = AskLocalMindIntent()
        keep.prompt = "Say the word: kept"
        keep.keepInHistory = true
        _ = try await keep.perform()
        XCTAssertEqual(dataStore.conversations.count, before + 1, "saved asks appear in history")


        let discard = AskLocalMindIntent()
        discard.prompt = "Say the word: discarded"
        discard.keepInHistory = false
        _ = try await discard.perform()
        XCTAssertEqual(dataStore.conversations.count, before + 1,
                       "an ask marked not-to-keep must leave no conversation behind")
    }

    func testAskIntentUsesTheNamedAgent() async throws {
        try await requireLiveBackend()

        let agent = Agent(
            name: "Pirate",
            emoji: "🏴‍☠️",
            systemPrompt: "You are a pirate. Always answer in pirate speak."
        )
        dataStore.saveAgent(agent)

        let intent = AskLocalMindIntent()
        intent.prompt = "Greet me."
        intent.agentName = "pirate"   // case-insensitive lookup
        intent.keepInHistory = true
        _ = try await intent.perform()

        let stored = dataStore.conversations.first { $0.title.contains("Greet") }
        XCTAssertEqual(stored?.agentID, agent.id, "the named agent must actually answer")
        XCTAssertEqual(stored?.messages.last?.agentName, "Pirate")
    }

    func testTheFocusIntentStartsAndReplacesASession() async throws {
        let focus = FocusTimerModel.shared
        let alerts = focus.alerts
        focus.alerts = .init(schedule: { _, _ in }, cancel: { _ in })
        defer {
            focus.finish(completed: false)
            focus.alerts = alerts
        }
        let intent = StartFocusIntent()
        intent.minutes = 40
        intent.goal = " Write the report "
        _ = try await intent.perform()
        XCTAssertEqual(focus.session?.durationMinutes, 40)
        XCTAssertEqual(focus.session?.aiGeneratedGoal, "Write the report")

        let next = StartFocusIntent()
        next.minutes = 10
        _ = try await next.perform()
        XCTAssertEqual(focus.session?.durationMinutes, 10)
        XCTAssertEqual(dataStore.focusSessions.map(\.durationMinutes), [40], "the first is kept as stopped early")
    }

    func testAskIntentRejectsAnEmptyPrompt() async throws {
        let intent = AskLocalMindIntent()
        intent.prompt = "   \n "
        intent.keepInHistory = false

        do {
            _ = try await intent.perform()
            XCTFail("an empty prompt should be refused before any generation starts")
        } catch {
            XCTAssertTrue(error is AutomationIntentError)
        }
    }

    func testSearchIntentReturnsLabelledPassages() async throws {
        try XCTSkipUnless(EmbeddingService.isAvailable, "no on-device embeddings — skipping")

        let store = KnowledgeBaseStore.shared
        let indexed = await store.addDocument(
            name: "PolicyNotes.txt",
            text: """
            Expense policy. Meals are reimbursed up to forty euros per day.
            Travel must be booked at least fourteen days in advance.

            Equipment. Laptops are replaced every three years on request.
            """
        )
        try XCTSkipIf(indexed == 0, "document produced no vectors — skipping")
        defer {
            if let doc = store.documents.first(where: { $0.name == "PolicyNotes.txt" }) {
                store.removeDocument(doc)
            }
        }

        let intent = SearchKnowledgeBaseIntent()
        intent.query = "how much for meals"
        intent.limit = 3

        let passages = try await intent.perform().value ?? []
        XCTAssertFalse(passages.isEmpty, "a match in an indexed document must be returned")
        // Each passage carries its source, so the result stands alone once it's
        // pasted into a note or a message.
        XCTAssertTrue(passages.allSatisfy { $0.contains("PolicyNotes.txt:") })
    }

    func testAddWebPageIntentRefusesAnythingButAWebAddress() async throws {
        let intent = AddWebPageIntent()
        intent.address = URL(string: "file:///etc/hosts")!
        do {
            _ = try await intent.perform()
            XCTFail("only http and https pages can be added")
        } catch {
            guard case .notAWebAddress? = error as? AutomationIntentError else {
                return XCTFail("unexpected error: \(error)")
            }
        }
    }

    func testNothingRunsWithNobodySignedIn() async throws {
        let chat = savedChat("Kyoto Trip")
        profileStore.signOut()

        let search = SearchKnowledgeBaseIntent()
        search.query = "meals"
        search.limit = 3
        await assertNotReady { _ = try await search.perform() }
        await assertNotReady { _ = try await NewConversationIntent().perform() }
        let open = OpenConversationIntent()
        open.conversation = ConversationEntity(id: chat.id, title: chat.title, lastActive: chat.updatedAt)
        await assertNotReady { _ = try await open.perform() }

        let listed = try await ConversationEntityQuery().suggestedEntities()
        XCTAssertTrue(listed.isEmpty, "chats aren't listed for nobody")
    }

    func testChatsAreFoundByWordsOfTheirTitle() async throws {
        let kyoto = savedChat("Kyoto Trip Plan")
        let bread = savedChat("Sourdough Bread")
        let query = ConversationEntityQuery()

        let found = try await query.entities(matching: "plan kyoto")
        XCTAssertEqual(found.map(\.id), [kyoto.id])
        let byID = try await query.entities(for: [bread.id, UUID()])
        XCTAssertEqual(byID.map(\.title), ["Sourdough Bread"])
        let suggested = try await query.suggestedEntities()
        XCTAssertEqual(Set(suggested.map(\.id)), [kyoto.id, bread.id])
    }

    func testOpenIntentOpensAChatAndRefusesOneThatIsGone() async throws {
        let chat = savedChat("Kyoto Trip")
        let intent = OpenConversationIntent()
        intent.conversation = ConversationEntity(id: chat.id, title: chat.title, lastActive: chat.updatedAt)
        let opened = expectation(forNotification: .openConversation, object: nil) {
            $0.object as? UUID == chat.id
        }
        _ = try await intent.perform()
        await fulfillment(of: [opened], timeout: 2)
        FrontWindow.pendingConversationID = nil

        intent.conversation = ConversationEntity(id: UUID(), title: "Gone", lastActive: Date())
        do {
            _ = try await intent.perform()
            XCTFail("a chat that's gone can't be opened")
        } catch {
            guard case .noSuchChat? = error as? AutomationIntentError else {
                return XCTFail("unexpected error: \(error)")
            }
        }
    }

    private func savedChat(_ title: String) -> Conversation {
        var chat = Conversation(title: title)
        chat.profileID = profileStore.currentProfileID
        chat.messages = [ChatMessage(role: .user, content: "Hello")]
        dataStore.saveConversation(chat)
        return chat
    }

    private func assertNotReady(
        _ action: () async throws -> Void, file: StaticString = #filePath, line: UInt = #line
    ) async {
        do {
            try await action()
            XCTFail("ran with nobody signed in", file: file, line: line)
        } catch {
            guard case .notReady? = error as? AutomationIntentError else {
                return XCTFail("unexpected error: \(error)", file: file, line: line)
            }
        }
    }

    func testSearchIntentRejectsAnEmptyQuery() async throws {
        let intent = SearchKnowledgeBaseIntent()
        intent.query = ""
        do {
            _ = try await intent.perform()
            XCTFail("an empty query should be refused")
        } catch {
            XCTAssertTrue(error is AutomationIntentError)
        }
    }
}

// MARK: - Knowledge base, from real files

/// Builds the knowledge base the way a user does: real files on disk, through
/// the real importer, then queried for something only those files contain.
@MainActor
final class KnowledgeBaseEndToEndTests: XCTestCase {

    private var folder: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalMindKB-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        // Leave the shared store as we found it.
        let store = KnowledgeBaseStore.shared
        for document in store.documents where document.name.hasPrefix("e2e-") {
            store.removeDocument(document)
        }
        try? FileManager.default.removeItem(at: folder)
        super.tearDown()
    }

    private func write(_ name: String, _ contents: String) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try contents.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func testAWebPagesCitationCarriesItsAddress() async throws {
        try XCTSkipUnless(EmbeddingService.isAvailable, "no on-device embeddings — skipping")
        let store = KnowledgeBaseStore.shared
        let indexed = await store.addDocument(
            name: "e2e-Sourdough — example.com",
            text: "A sourdough starter is fed flour and water every day until it doubles.",
            webAddress: "https://example.com/sourdough"
        )
        try XCTSkipIf(indexed == 0, "document produced no vectors — skipping")
        defer {
            if let doc = store.documents.first(where: { $0.name == "e2e-Sourdough — example.com" }) {
                store.removeDocument(doc)
            }
        }
        let hits = await store.retrieve("how often is a sourdough starter fed", topK: 10, threshold: 0)
        let hit = try XCTUnwrap(hits.first { $0.documentName == "e2e-Sourdough — example.com" })
        XCTAssertEqual(hit.webAddress, "https://example.com/sourdough")
    }

    func testCollectionsCanBeRenamedMergedAndDissolved() async throws {
        try XCTSkipUnless(EmbeddingService.isAvailable, "no on-device embeddings — skipping")
        let store = KnowledgeBaseStore.shared
        let garden = await store.addDocument(
            name: "e2e-garden.txt", text: "Notes on the garden: tomatoes need sun and daily water.", collection: "e2e-garden"
        )
        let kitchen = await store.addDocument(
            name: "e2e-kitchen.txt", text: "Notes on the kitchen: the bread recipe wants a hot oven.", collection: "e2e-Kitchen"
        )
        try XCTSkipIf(garden == 0 || kitchen == 0, "documents produced no vectors — skipping")

        // A name already in use, in any case, merges into that collection.
        XCTAssertEqual(store.renameCollection("e2e-garden", to: "  e2e-kitchen "), "e2e-Kitchen")
        XCTAssertEqual(store.documentCount(inCollection: "e2e-Kitchen"), 2)
        XCTAssertFalse(store.collections.contains("e2e-garden"))
        XCTAssertNil(store.renameCollection("e2e-Kitchen", to: "  "), "a blank name changes nothing")

        // Ungrouping keeps the documents.
        store.dissolveCollection("e2e-Kitchen", deletingDocuments: false)
        let ours = store.documents.filter { $0.name.hasPrefix("e2e-") }
        XCTAssertEqual(ours.count, 2)
        XCTAssertTrue(ours.allSatisfy { $0.collection == nil })

        // Deleting takes the collection's documents, and only those.
        let gardenDocument = try XCTUnwrap(ours.first { $0.name == "e2e-garden.txt" })
        store.setCollection("e2e-trash", for: gardenDocument)
        store.dissolveCollection("e2e-trash", deletingDocuments: true)
        XCTAssertFalse(store.documents.contains { $0.name == "e2e-garden.txt" })
        XCTAssertTrue(store.documents.contains { $0.name == "e2e-kitchen.txt" })
    }

    func testTextAndMarkdownFilesExtractAndRetrieve() async throws {
        try XCTSkipUnless(EmbeddingService.isAvailable, "no on-device embeddings — skipping")
        let store = KnowledgeBaseStore.shared

        let notes = try write("e2e-handbook.md", """
        # Engineering Handbook

        ## Incident response
        The on-call rotation hands over every Monday at ten in the morning.
        Sev-1 incidents page the whole platform team immediately.

        ## Deploys
        Production deploys are frozen from the twentieth of December
        until the second of January.
        """)
        let plain = try write("e2e-vendors.txt", """
        Vendor contacts.
        Cloud hosting is billed quarterly by Northwind Systems.
        The support portal password rotates every ninety days.
        """)

        for url in [notes, plain] {
            let extracted = await DocumentImporter.extractTextInBackground(from: url)
            let text = try XCTUnwrap(extracted, "extraction failed for \(url.lastPathComponent)")
            XCTAssertFalse(text.isEmpty)
            let chunks = await store.addDocument(name: url.lastPathComponent, text: text, sourcePath: url.path)
            XCTAssertGreaterThan(chunks, 0, "\(url.lastPathComponent) produced no indexed chunks")
        }

        // A phrase that appears in exactly one document.
        let hits = await store.retrieve("when does the on-call rotation hand over", topK: 4)
        XCTAssertFalse(hits.isEmpty, "the handbook plainly contains this — retrieval must find it")
        XCTAssertTrue(hits.contains { $0.documentName == "e2e-handbook.md" },
                      "got: \(hits.map(\.documentName))")

        // An exact, unusual token — the case the keyword half of hybrid search
        // exists for, since a proper noun embeds weakly.
        let exact = await store.retrieve("Northwind", topK: 4)
        XCTAssertTrue(exact.contains { $0.documentName == "e2e-vendors.txt" },
                      "exact-token search failed; got: \(exact.map(\.documentName))")
    }

    func testReimportingAFileReplacesRatherThanDuplicates() async throws {
        try XCTSkipUnless(EmbeddingService.isAvailable, "no on-device embeddings — skipping")
        let store = KnowledgeBaseStore.shared

        let url = try write("e2e-changing.txt", "The quarterly target is one hundred units.")
        let extracted1 = await DocumentImporter.extractTextInBackground(from: url)
        let text1 = try XCTUnwrap(extracted1)
        _ = await store.addDocument(name: url.lastPathComponent, text: text1, sourcePath: url.path)
        let afterFirst = store.documents.filter { $0.name == "e2e-changing.txt" }.count

        // The file changes on disk and is imported again.
        try "The quarterly target is two hundred units.".write(to: url, atomically: true, encoding: .utf8)
        let extracted2 = await DocumentImporter.extractTextInBackground(from: url)
        let text2 = try XCTUnwrap(extracted2)
        _ = await store.addDocument(name: url.lastPathComponent, text: text2, sourcePath: url.path)

        XCTAssertEqual(store.documents.filter { $0.name == "e2e-changing.txt" }.count, afterFirst,
                       "re-importing the same file must replace it, not add a second copy")

        let hits = await store.retrieve("quarterly target", topK: 3)
        let combined = hits.map(\.text).joined(separator: " ")
        XCTAssertTrue(combined.contains("two hundred"), "the updated content should be what's retrievable")
        XCTAssertFalse(combined.contains("one hundred"), "stale chunks must not survive a re-import")
    }

    func testUnsupportedAndEmptyFilesAreHandled() async throws {
        let binary = folder.appendingPathComponent("e2e-binary.bin")
        try Data([0x00, 0xFF, 0x00, 0xFF, 0x10]).write(to: binary)
        let empty = try write("e2e-empty.txt", "")

        // Neither should crash; both should decline rather than index noise.
        let binaryText = await DocumentImporter.extractTextInBackground(from: binary)
        XCTAssertTrue(binaryText == nil || binaryText?.isEmpty == true
                      || !(binaryText?.contains("\u{0000}") ?? false),
                      "binary content must not be indexed as text")

        let emptyText = await DocumentImporter.extractTextInBackground(from: empty)
        XCTAssertTrue(emptyText == nil || emptyText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true)
    }

    func testRebuildPreservesDocumentsAndSearchability() async throws {
        try XCTSkipUnless(EmbeddingService.isAvailable, "no on-device embeddings — skipping")
        let store = KnowledgeBaseStore.shared

        let url = try write("e2e-rebuild.txt", """
        Archive notes. The migration to the new billing system completed in March.
        Legacy invoices remain queryable through the reporting console.
        """)
        let extracted = await DocumentImporter.extractTextInBackground(from: url)
        let text = try XCTUnwrap(extracted)
        _ = await store.addDocument(name: url.lastPathComponent, text: text, sourcePath: url.path)

        let before = store.documents.filter { $0.name == "e2e-rebuild.txt" }.count
        let summary = await store.reindexAll()

        XCTAssertGreaterThan(summary.rebuilt, 0, "rebuild should process the indexed documents")
        XCTAssertEqual(store.documents.filter { $0.name == "e2e-rebuild.txt" }.count, before,
                       "a rebuild must not lose documents — that was the old 'clear all' behaviour")

        let hits = await store.retrieve("billing system migration", topK: 3)
        XCTAssertTrue(hits.contains { $0.documentName == "e2e-rebuild.txt" },
                      "documents must still be searchable after a rebuild")
    }
}

// MARK: - Multi-agent surfaces against a live model

/// Pipelines and agent runs, driven by a real backend.
///
/// These paths passed `tools: nil` until recently — a bug that existed
/// precisely because they were never exercised outside the UI.
@MainActor
final class MultiAgentLiveTests: XCTestCase {

    private var testDir: URL!
    private var dataStore: DataStore!
    private var aiManager: AIServiceManager!

    override func setUp() {
        super.setUp()
        testDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalMindAgents-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: testDir, withIntermediateDirectories: true)
        dataStore = DataStore(baseDirectoryOverride: testDir)
        aiManager = AIServiceManager()
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: testDir)
        super.tearDown()
    }

    /// The live model, set by `liveService()`.
    private var liveModel = LiveEnvironment.chatModel

    private func liveService() async throws -> any AIServiceProtocol {
        let backend = try await LiveEnvironment.requireChatBackend()
        aiManager.setServiceForTesting(backend.service)
        liveModel = backend.model
        return backend.service
    }

    func testAgentPersonaChangesTheAnswer() async throws {
        let service = try await liveService()

        // Two personas, same question, temperature 0 — the system prompt is the
        // only difference, so the outputs should not be identical.
        func answer(systemPrompt: String) async throws -> String {
            let outcome = try await aiManager.streamChatWithTools(
                service: service,
                messages: [ChatMessage(role: .user, content: "Describe the sea in one sentence.")],
                systemPrompt: systemPrompt,
                modelOverride: liveModel,
                parameters: AIParameters(temperature: 0),
                tools: nil,
                onDelta: { _ in }
            )
            return outcome.text.strippingThinkBlocks
        }

        let pirate = try await answer(systemPrompt: "You are a pirate. Answer only in pirate speak.")
        let scientist = try await answer(systemPrompt: "You are a marine biologist. Answer precisely and technically.")

        XCTAssertFalse(pirate.isEmpty)
        XCTAssertFalse(scientist.isEmpty)
        XCTAssertNotEqual(pirate, scientist, "the agent's system prompt must actually reach the model")
    }

    func testPipelineStepsChainTheirOutput() async throws {
        let service = try await liveService()

        // Step one produces something specific; step two must transform *that*
        // rather than answering the original request afresh.
        let first = try await aiManager.streamChatWithTools(
            service: service,
            messages: [ChatMessage(role: .user, content: "List exactly three fruits, comma separated. No other words.")],
            systemPrompt: "You follow formatting instructions exactly.",
            modelOverride: liveModel,
            parameters: AIParameters(temperature: 0),
            tools: nil,
            onDelta: { _ in }
        )
        let listed = first.text.strippingThinkBlocks
        XCTAssertFalse(listed.isEmpty)

        let second = try await aiManager.streamChatWithTools(
            service: service,
            messages: [ChatMessage(role: .user, content: """
            Output from the previous step:
            \(listed)

            Your task: count how many items the previous step listed. Reply with just the number.
            """)],
            systemPrompt: "You are one stage of a multi-step workflow.",
            modelOverride: liveModel,
            parameters: AIParameters(temperature: 0),
            tools: nil,
            onDelta: { _ in }
        )
        let counted = second.text.strippingThinkBlocks

        XCTAssertFalse(counted.isEmpty, "a pipeline step must produce output for the next one")
        XCTAssertTrue(counted.contains("3") || counted.lowercased().contains("three"),
                      "step two should have read step one's output; got: \(counted.prefix(120))")
    }

    func testAgentsRunConcurrentlyWithoutInterfering() async throws {
        let service = try await liveService()

        // The arena fans out; each run must come back with its own answer
        // rather than sharing or clobbering state.
        async let alpha = aiManager.streamChatWithTools(
            service: service,
            messages: [ChatMessage(role: .user, content: "Reply with exactly: ALPHA")],
            systemPrompt: "Reply with the single word requested.",
            modelOverride: liveModel,
            parameters: AIParameters(temperature: 0), tools: nil, onDelta: { _ in }
        )
        async let beta = aiManager.streamChatWithTools(
            service: service,
            messages: [ChatMessage(role: .user, content: "Reply with exactly: BETA")],
            systemPrompt: "Reply with the single word requested.",
            modelOverride: liveModel,
            parameters: AIParameters(temperature: 0), tools: nil, onDelta: { _ in }
        )

        let results = try await [alpha.text.strippingThinkBlocks, beta.text.strippingThinkBlocks]
        XCTAssertTrue(results[0].uppercased().contains("ALPHA"), "got: \(results[0].prefix(80))")
        XCTAssertTrue(results[1].uppercased().contains("BETA"), "got: \(results[1].prefix(80))")
    }
}

// MARK: - Backend health-check behaviour

/// The health poll used to discard a working connection.
///
/// Local model servers saturate the CPU while generating, so a health request
/// issued mid-generation gets starved. A single missed probe then tore the
/// connection down — `currentService` became nil and the very next request
/// failed with "No AI backend available" while the model was still running.
/// Found by running two Shortcuts asks back to back against a real Ollama:
/// the first succeeded, the second failed, every time.
@MainActor
final class BackendHealthTests: XCTestCase {

    // These drive the poll's tick (`performSilentCheck`) directly against a
    // real, loaded server. The earlier versions slept across poll intervals
    // after `setServiceForTesting` — which stops the poll — so they passed
    // whether or not the poll was broken.

    private func connectedManager() async throws -> (AIServiceManager, LiveEnvironment.ChatBackend) {
        let backend = try await LiveEnvironment.requireChatBackend()
        // Isolated settings: with no preferred backend recorded, the poll's
        // only job is to keep the live connection — a developer preference
        // for some other backend would otherwise move it.
        let defaults = UserDefaults(suiteName: "LocalMindLiveHealth-\(UUID().uuidString)")!
        let manager = AIServiceManager(defaults: defaults)
        manager.setServiceForTesting(backend.service)
        return (manager, backend)
    }

    private func stillOn(_ manager: AIServiceManager, _ backend: LiveEnvironment.ChatBackend) -> Bool {
        (manager.currentService as AnyObject?) === (backend.service as AnyObject)
    }

    func testConnectionSurvivesBackToBackGenerationsWithPollTicks() async throws {
        let (manager, backend) = try await connectedManager()

        for index in 1...3 {
            // A poll tick fires while the generation is in flight…
            async let tick: Void = {
                try? await Task.sleep(for: .milliseconds(300))
                await manager.performSilentCheck()
            }()
            let outcome = try await manager.streamChatWithTools(
                service: backend.service,
                messages: [ChatMessage(role: .user, content: "Reply with the number \(index).")],
                systemPrompt: "Answer with one word.",
                modelOverride: backend.model,
                parameters: AIParameters(temperature: 0),
                tools: nil,
                onDelta: { _ in }
            )
            await tick
            XCTAssertFalse(outcome.text.strippingThinkBlocks.isEmpty)
            // …and more fire between generations.
            await manager.performSilentCheck()
            await manager.performSilentCheck()
            XCTAssertTrue(stillOn(manager, backend), "backend replaced or dropped after generation \(index)")
        }
        XCTAssertFalse(manager.hasActiveRequests)
    }

    func testIdleHealthyBackendSurvivesManyTicks() async throws {
        let (manager, backend) = try await connectedManager()
        for _ in 0..<10 {
            await manager.performSilentCheck()
        }
        XCTAssertTrue(stillOn(manager, backend), "an idle, healthy backend must stay connected")
    }
}
