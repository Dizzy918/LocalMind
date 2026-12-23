//
//  ContextAndMemoryTests.swift
//  LocalMindTests
//
//  Tests for token-budget context selection, reasoning extraction,
//  cross-conversation memory, and the new persistence fields.
//

import XCTest
@testable import LocalMind

// MARK: - Context selection

final class ContextSelectionTests: XCTestCase {

    private func message(_ role: MessageRole, _ content: String) -> ChatMessage {
        ChatMessage(role: role, content: content)
    }

    func testRespectsMessageCap() {
        let messages = (0..<20).map { message($0 % 2 == 0 ? .user : .assistant, "message \($0)") }
        let result = ChatGenerationService.selectContext(messages: messages, maxMessages: 5, tokenBudget: 100_000)
        XCTAssertEqual(result.included.count, 5)
        XCTAssertEqual(result.excludedCount, 15)
        XCTAssertEqual(result.included.last?.content, "message 19", "must keep the newest messages")
    }

    func testTokenBudgetTrimsBelowMessageCap() {
        // Three huge messages and one small newest — a small budget should
        // keep only the tail.
        let big = String(repeating: "lorem ipsum dolor sit amet ", count: 200)
        let messages = [
            message(.user, big),
            message(.assistant, big),
            message(.user, big),
            message(.user, "short question")
        ]
        let result = ChatGenerationService.selectContext(messages: messages, maxMessages: 10, tokenBudget: 50)
        XCTAssertEqual(result.included.count, 1)
        XCTAssertEqual(result.included.first?.content, "short question")
        XCTAssertEqual(result.excludedCount, 3)
    }

    func testAlwaysIncludesNewestEvenOverBudget() {
        let huge = String(repeating: "word ", count: 5000)
        let result = ChatGenerationService.selectContext(
            messages: [ChatMessage(role: .user, content: huge)],
            maxMessages: 10,
            tokenBudget: 10
        )
        XCTAssertEqual(result.included.count, 1, "sending nothing is worse than backend-side truncation")
        XCTAssertEqual(result.excludedCount, 0)
    }

    func testPicturesCountAgainstTheBudget() {
        let messages = [
            ChatMessage(role: .user, content: "what is this?", imageData: Data([1, 2, 3])),
            ChatMessage(role: .assistant, content: "a cat"),
            ChatMessage(role: .user, content: "and this?", imageData: Data([4, 5, 6]))
        ]
        let result = ChatGenerationService.selectContext(messages: messages, maxMessages: 10, tokenBudget: 1000)
        XCTAssertEqual(result.included.map(\.content), ["a cat", "and this?"])
        XCTAssertEqual(result.excludedCount, 1)
    }

    func testEverythingFitsNothingExcluded() {
        let messages = (0..<4).map { ChatMessage(role: .user, content: "msg \($0)") }
        let result = ChatGenerationService.selectContext(messages: messages, maxMessages: 10, tokenBudget: 1000)
        XCTAssertEqual(result.included.count, 4)
        XCTAssertEqual(result.excludedCount, 0)
    }

    func testALongChatStartsAtTheSameMessageForSeveralQuestions() {
        var messages: [ChatMessage] = []
        var summarized = 0
        var starts: [Int] = []
        for index in 0..<40 {
            messages.append(message(.user, "question \(index)"))
            let sent = ChatGenerationService.startingAtAQuestion(ChatGenerationService.selectSteadyContext(
                messages: messages, summarized: summarized, maxMessages: 20, tokenBudget: 100_000
            ))
            XCTAssertLessThanOrEqual(sent.included.count, 20)
            XCTAssertEqual(sent.included.count, messages.count - sent.excludedCount)
            XCTAssertEqual(sent.included.first?.role, .user)
            if messages.count >= 10 { XCTAssertGreaterThanOrEqual(sent.included.count, 9) }
            starts.append(sent.excludedCount)
            // As after each answer.
            summarized = max(summarized, sent.excludedCount)
            messages.append(message(.assistant, "answer \(index)"))
        }
        XCTAssertEqual(starts, starts.sorted(), "it only moves forward")
        XCTAssertLessThanOrEqual(Set(starts).count, 8, "and not with every question")
    }

    func testTheLastTwoExchangesStayWhenTheyFit() {
        let long = String(repeating: "lorem ipsum dolor sit amet ", count: 30)
        let messages = (0..<9).map { message($0 % 2 == 0 ? .user : .assistant, long) }
        let budget = TokenEstimator.estimate(long) * 5 + 10
        let sent = ChatGenerationService.selectSteadyContext(messages: messages, summarized: 0, maxMessages: 20, tokenBudget: budget)
        XCTAssertEqual(sent.included.count, 5)
        XCTAssertEqual(sent.excludedCount, 4)
    }

    func testARaisedLimitBringsMessagesBack() {
        let messages = (0..<31).map { message($0 % 2 == 0 ? .user : .assistant, "message \($0)") }
        let all = ChatGenerationService.selectSteadyContext(messages: messages, summarized: 26, maxMessages: 50, tokenBudget: 100_000)
        XCTAssertEqual(all.excludedCount, 0)
        let more = ChatGenerationService.selectSteadyContext(messages: messages, summarized: 26, maxMessages: 20, tokenBudget: 100_000)
        XCTAssertEqual(more.included.count, 10)
    }
}

// MARK: - Reasoning extraction

final class ReasoningSeparationTests: XCTestCase {

    func testSeparatesReasoningFromAnswer() {
        let (reasoning, answer) = "<think>step 1</think>The answer.".separatingThinkBlocks
        XCTAssertEqual(reasoning, "step 1")
        XCTAssertEqual(answer, "The answer.")
    }

    func testNoThinkBlockMeansNilReasoning() {
        let (reasoning, answer) = "Plain answer.".separatingThinkBlocks
        XCTAssertNil(reasoning)
        XCTAssertEqual(answer, "Plain answer.")
    }

    func testEmptyThinkBlockMeansNilReasoning() {
        let (reasoning, answer) = "<think>\n\n</think>\n\nHi!".separatingThinkBlocks
        XCTAssertNil(reasoning, "whitespace-only reasoning should not produce a disclosure")
        XCTAssertEqual(answer, "Hi!")
    }

    func testUnterminatedBlockIsLiveThinkingState() {
        // Mid-stream: the model is still inside its think block.
        let (reasoning, answer) = "<think>weighing the options".separatingThinkBlocks
        XCTAssertEqual(reasoning, "weighing the options")
        XCTAssertEqual(answer, "")
    }

    func testMultipleBlocksJoinReasoning() {
        let (reasoning, answer) = "<think>a</think>First. <think>b</think>Second.".separatingThinkBlocks
        XCTAssertEqual(reasoning, "a\n\nb")
        XCTAssertEqual(answer, "First. Second.")
    }
}

// MARK: - Chat memory

@MainActor
final class ChatMemoryStoreTests: XCTestCase {

    var store: ChatMemoryStore!
    var fileURL: URL!
    private var savedFlag: Bool!

    override func setUp() {
        super.setUp()
        fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalMindTests-memory-\(UUID().uuidString).json")
        store = ChatMemoryStore(fileURLOverride: fileURL)
        savedFlag = UserDefaults.standard.bool(forKey: "rememberPastChats")
        UserDefaults.standard.set(true, forKey: "rememberPastChats")
    }

    override func tearDown() {
        UserDefaults.standard.set(savedFlag, forKey: "rememberPastChats")
        // Saves land in the background; one still queued would write the
        // file again after it's removed.
        ChatMemoryStore.waitForPendingSaves()
        try? FileManager.default.removeItem(at: fileURL)
        store = nil
        super.tearDown()
    }

    func testExchangePairing() {
        let messages = [
            ChatMessage(role: .user, content: "How do I sort in Swift?"),
            ChatMessage(role: .assistant, content: "Use sorted()."),
            ChatMessage(role: .user, content: "And in place?"),
            ChatMessage(role: .assistant, content: "Use sort().")
        ]
        let exchanges = ChatMemoryStore.exchanges(from: messages)
        XCTAssertEqual(exchanges.count, 2)
        XCTAssertTrue(exchanges[0].contains("How do I sort in Swift?"))
        XCTAssertTrue(exchanges[0].contains("Use sorted()."))
    }

    func testExchangesKeepTheQuestionAskedAboutAFile() {
        let file = ComposerAttachment(name: "report.txt", fullText: String(repeating: "Quarterly figures. ", count: 60))
        let content = ComposerAttachment.message(text: "Which region grew fastest?", attachments: [file])
        let exchange = ChatMemoryStore.exchanges(from: [ChatMessage(role: .user, content: content)])[0]
        XCTAssertTrue(exchange.hasPrefix("User: Which region grew fastest?"), exchange)

        let summary = ChatGenerationService.summarySource([ChatMessage(role: .user, content: content)])
        XCTAssertTrue(summary.hasPrefix("User: Which region grew fastest?"), summary)
    }

    func testAnAnswerAboutTheThinkTagStaysWhole() {
        for text in ["`<think>` opens the reasoning.", "```\n<think>\n```\nThat's the format."] {
            XCTAssertNil(text.separatingThinkBlocks.reasoning)
            XCTAssertEqual(text.strippingThinkBlocks, text)
        }
        let (reasoning, answer) = "<think>They mean the tag.</think>It's `<think>`, see?".separatingThinkBlocks
        XCTAssertEqual(reasoning, "They mean the tag.")
        XCTAssertEqual(answer, "It's `<think>`, see?")
    }

    func testAThinkTagOpenedInThePromptIsStillReasoning() {
        let (reasoning, answer) = "Let me count.\n\n</think>\n\nThere are 3.".separatingThinkBlocks
        XCTAssertEqual(reasoning, "Let me count.")
        XCTAssertEqual(answer, "There are 3.")
        // An answer that's about the tag stays whole.
        for text in ["Close it with </think> when done.", "```\nthinking\n</think>\n```\nThat's the format."] {
            XCTAssertNil(text.separatingThinkBlocks.reasoning)
            XCTAssertEqual(text.strippingThinkBlocks, text)
        }
    }

    func testExchangesLeaveOutErrorsAndStopNotes() {
        let exchanges = ChatMemoryStore.exchanges(from: [
            ChatMessage(role: .user, content: "Plan a trip"),
            ChatMessage(role: .assistant, content: "⚠️ Can't reach the model"),
            ChatMessage(role: .user, content: "Where to?"),
            ChatMessage(role: .assistant, content: "Lisbon in May" + ChatMessage.stoppedMarker)
        ])
        XCTAssertEqual(exchanges, ["User: Plan a trip", "User: Where to?\nAssistant: Lisbon in May"])
    }

    func testExchangesLeaveOutTheModelsThinking() {
        let reasoning = String(repeating: "Let me think about sorting. ", count: 30)
        let messages = [
            ChatMessage(role: .user, content: "How do I sort in Swift?"),
            ChatMessage(role: .assistant, content: "<think>\(reasoning)</think>\n\nUse sorted().")
        ]
        let exchange = ChatMemoryStore.exchanges(from: messages)[0]
        XCTAssertTrue(exchange.hasSuffix("Assistant: Use sorted()."), exchange)
        XCTAssertFalse(exchange.contains("Let me think"))
    }

    func testIndexAndRecallAcrossConversations() async throws {
        let swiftChat = Conversation(
            title: "Swift Sorting",
            messages: [
                ChatMessage(role: .user, content: "How do I sort an array of numbers in Swift?"),
                ChatMessage(role: .assistant, content: "Call sorted() for a new array or sort() to sort in place.")
            ]
        )
        let cookingChat = Conversation(
            title: "Dinner Ideas",
            messages: [
                ChatMessage(role: .user, content: "What should I cook for dinner tonight?"),
                ChatMessage(role: .assistant, content: "How about a simple pasta with garlic and olive oil?")
            ]
        )
        await store.indexConversation(swiftChat)
        await store.indexConversation(cookingChat)
        XCTAssertEqual(store.entryCount, 2)

        // Re-indexing without new exchanges must not duplicate.
        await store.indexConversation(swiftChat)
        XCTAssertEqual(store.entryCount, 2)

        // Recall from a *different* conversation should surface the Swift
        // exchange for a Swift question, and exclude the asking conversation.
        let asking = UUID()
        let hits = await store.recall("sorting arrays in Swift code", excluding: asking, topK: 1)
        XCTAssertEqual(hits.first?.title, "Swift Sorting")

        // The source conversation itself must never be recalled.
        let selfHits = await store.recall("sorting arrays in Swift code", excluding: swiftChat.id, topK: 5)
        XCTAssertFalse(selfHits.contains { $0.title == "Swift Sorting" })

        // One added after a question was asked is found by the next.
        await store.indexConversation(Conversation(title: "Garden", messages: [
            ChatMessage(role: .user, content: "When do I prune the raspberries?"),
            ChatMessage(role: .assistant, content: "Prune raspberries in late winter.")
        ]))
        let later = await store.recall("prune raspberries", excluding: asking, topK: 1)
        XCTAssertEqual(later.first?.title, "Garden")
    }

    func testChatsInAnotherLanguageAreRecalledByTheirWords() async throws {
        await store.indexConversation(Conversation(title: "Пътуване", messages: [
            ChatMessage(role: .user, content: "Кои градове да посетя при пътуване до Португалия през пролетта?"),
            ChatMessage(role: .assistant, content: "Лисабон, Порто и Синтра са чудесни през април.")
        ]))
        await store.indexConversation(Conversation(title: "Вечеря", messages: [
            ChatMessage(role: .user, content: "Какво да сготвя за вечеря тази вечер?"),
            ChatMessage(role: .assistant, content: "Паста с чесън и зехтин.")
        ]))
        XCTAssertEqual(store.entryCount, 2, "kept, whatever the language")

        let hits = await store.recall("Разкажи ми пак за пътуването до Португалия", excluding: UUID())
        XCTAssertEqual(hits.map(\.title), ["Пътуване"])
        let unrelated = await store.recall("Как да поправя счупения прозорец на колата?", excluding: UUID())
        XCTAssertTrue(unrelated.isEmpty)
    }

    func testAQuestionAboutSomethingElseRecallsNothing() async {
        let topics = [
            ("Dinner Ideas", "What should I cook for dinner tonight?", "How about a simple pasta with garlic and olive oil?"),
            ("Kyoto", "Which temples should we see in Kyoto?", "Fushimi Inari early in the morning, then Kinkaku-ji."),
            ("Tax", "How do I file my tax return online?", "Sign in to the portal and pick last year's form."),
            ("Bike", "My bike chain keeps slipping, what now?", "Check the chain for wear and replace the cassette.")
        ]
        for (title, question, answer) in topics {
            await store.indexConversation(Conversation(title: title, messages: [
                ChatMessage(role: .user, content: question), ChatMessage(role: .assistant, content: answer)
            ]))
        }
        // Compared by meaning, almost anything brought some of these up.
        for question in ["Write a haiku about the sea", "What is the capital of Norway?", "Thanks, what should I do now?"] {
            let hits = await store.recall(question, excluding: UUID())
            XCTAssertEqual(hits.map(\.title), [], question)
        }
        let kyoto = await store.recall("What were those temples in Kyoto again?", excluding: UUID())
        XCTAssertEqual(kyoto.map(\.title), ["Kyoto"])
        let bike = await store.recall("bike chains", excluding: UUID())
        XCTAssertEqual(bike.map(\.title), ["Bike"])
    }

    func testRecallSeesWhatWasSaidSinceTheLastQuestion() async {
        func chat(_ topic: String) -> Conversation {
            Conversation(title: topic, messages: [
                ChatMessage(role: .user, content: "Tell me about \(topic)"), ChatMessage(role: .assistant, content: "Here it is.")
            ])
        }
        await store.indexConversation(chat("rivers"))
        let before = await store.recall("lighthouses", excluding: UUID())
        XCTAssertEqual(before.map(\.title), [])
        let added = chat("lighthouses")
        await store.indexConversation(added)
        let after = await store.recall("lighthouses", excluding: UUID())
        XCTAssertEqual(after.map(\.title), ["lighthouses"])
        store.forget(conversationID: added.id)
        let forgotten = await store.recall("lighthouses", excluding: UUID())
        XCTAssertEqual(forgotten.map(\.title), [])
    }

    func testEnglishQuestionsAreNotTakenForAnotherLanguage() {
        XCTAssertFalse(ChatMemoryStore.isInAnotherLanguage("sorting arrays in Swift code"))
        XCTAssertFalse(ChatMemoryStore.isInAnotherLanguage("What did we decide about the budget?"))
        XCTAssertTrue(ChatMemoryStore.isInAnotherLanguage("Разкажи ми пак за пътуването до Португалия"))
        XCTAssertTrue(ChatMemoryStore.isInAnotherLanguage("Кога изтича?"))
        XCTAssertFalse(ChatMemoryStore.isInAnotherLanguage("7730"))
    }

    func testAppendingANewExchangeAddsOneEntry() async throws {
        let id = UUID()
        var convo = Conversation(id: id, title: "Chat", messages: [
            ChatMessage(role: .user, content: "First question about Swift arrays?"),
            ChatMessage(role: .assistant, content: "First answer about sorting.")
        ])
        await store.indexConversation(convo)
        XCTAssertEqual(store.entryCount, 1)

        // A brand-new turn appends exactly one memory, not both again.
        convo.messages.append(ChatMessage(role: .user, content: "Second question about dictionaries?"))
        convo.messages.append(ChatMessage(role: .assistant, content: "Second answer about keys."))
        await store.indexConversation(convo)
        XCTAssertEqual(store.entryCount, 2)
    }

    func testOverlappingIndexingOfOneChatDoesNotDuplicate() async throws {
        // The launch backfill and a just-finished answer can index the same
        // chat at once; the exchange must be kept once.
        let convo = Conversation(title: "Chat", messages: [
            ChatMessage(role: .user, content: "How do tides work?"),
            ChatMessage(role: .assistant, content: "The moon's gravity pulls the oceans.")
        ])
        async let first: Void = store.indexConversation(convo)
        async let second: Void = store.indexConversation(convo)
        _ = await (first, second)
        XCTAssertEqual(store.entryCount, 1)
    }

    func testEditingAnEarlierTurnReindexesInsteadOfGoingStale() async throws {
        let id = UUID()
        var convo = Conversation(id: id, title: "Chat", messages: [
            ChatMessage(role: .user, content: "Tell me about penguins."),
            ChatMessage(role: .assistant, content: "Penguins are flightless birds.")
        ])
        await store.indexConversation(convo)
        XCTAssertEqual(store.entryCount, 1)

        // Editing the first turn's content (same exchange count) must replace
        // the stale one, not leave the old text remembered.
        convo.messages[0].content = "Tell me about volcanoes instead."
        convo.messages[1].content = "Volcanoes are ruptures in the Earth's crust."
        await store.indexConversation(convo)

        XCTAssertEqual(store.entryCount, 1, "the edited exchange should replace, not accumulate")
        let volcano = await store.recall("volcanoes and the Earth's crust", excluding: UUID(), topK: 3)
        XCTAssertTrue(volcano.contains { $0.text.contains("Volcanoes") },
                      "the edited content should now be what's remembered")
    }

    func testForgetRemovesConversation() async throws {
        let conversation = Conversation(
            title: "Temp",
            messages: [
                ChatMessage(role: .user, content: "Remember this thing"),
                ChatMessage(role: .assistant, content: "Noted.")
            ]
        )
        await store.indexConversation(conversation)
        XCTAssertGreaterThan(store.entryCount, 0)

        store.forget(conversationID: conversation.id)
        XCTAssertEqual(store.entryCount, 0)
    }

    func testChatsDeletedOrAnsweredDuringABackfillAreNotOverwrittenByIt() async throws {
        func chat(_ topic: String) -> Conversation {
            Conversation(title: topic, messages: [
                ChatMessage(role: .user, content: "Tell me about \(topic)"),
                ChatMessage(role: .assistant, content: "Here is something about \(topic).")
            ])
        }
        let first = chat("rivers"), deleted = chat("bridges"), answered = chat("lighthouses")
        let store: ChatMemoryStore = self.store
        let backfill = Task { await store.syncAll([first, deleted, answered]) }
        // Let it start on the first chat, then change the other two.
        let deadline = Date().addingTimeInterval(20)
        while store.entryCount == 0, Date() < deadline { await Task.yield() }
        store.forget(conversationID: deleted.id)
        var longer = answered
        longer.messages += [
            ChatMessage(role: .user, content: "How tall are they?"),
            ChatMessage(role: .assistant, content: "Up to 133 metres.")
        ]
        await store.indexConversation(longer)
        await backfill.value

        XCTAssertEqual(store.entryCount(within: [first.id]), 1)
        XCTAssertEqual(store.entryCount(within: [deleted.id]), 0)
        XCTAssertEqual(store.entryCount(within: [answered.id]), 2)
    }

    func testForgettingOneProfilesChatsKeepsTheRest() async throws {
        let mine = Conversation(title: "Mine", messages: [
            ChatMessage(role: .user, content: "Remember my bike is blue"),
            ChatMessage(role: .assistant, content: "Noted.")
        ])
        let theirs = Conversation(title: "Theirs", messages: [
            ChatMessage(role: .user, content: "Remember my car is red"),
            ChatMessage(role: .assistant, content: "Noted.")
        ])
        await store.indexConversation(mine)
        await store.indexConversation(theirs)
        let theirCount = store.entryCount(within: [theirs.id])
        XCTAssertGreaterThan(store.entryCount(within: [mine.id]), 0)
        XCTAssertGreaterThan(theirCount, 0)

        store.forget(conversations: [mine.id])
        XCTAssertEqual(store.entryCount(within: [mine.id]), 0)
        XCTAssertEqual(store.entryCount(within: [theirs.id]), theirCount)
        XCTAssertEqual(store.entryCount, theirCount)
    }

    func testWhatWasForgottenStaysForgottenAtTheNextLaunch() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("memory-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let launched = ChatMemoryStore(fileURLOverride: file)
        var chat = Conversation(title: "Mine", messages: [
            ChatMessage(role: .user, content: "Remember my bike is blue"),
            ChatMessage(role: .assistant, content: "Noted.")
        ])
        await launched.indexConversation(chat)
        XCTAssertEqual(launched.entryCount, 1)
        launched.forget(conversations: [chat.id])
        ChatMemoryStore.waitForPendingSaves()

        let relaunched = ChatMemoryStore(fileURLOverride: file)
        await relaunched.syncAll([chat])
        XCTAssertEqual(relaunched.entryCount, 0, "the launch backfill brought it back")

        chat.messages += [
            ChatMessage(role: .user, content: "My car is red"),
            ChatMessage(role: .assistant, content: "Noted.")
        ]
        await relaunched.syncAll([chat])
        XCTAssertEqual(relaunched.entries.map { $0.text.contains("car") }, [true], "what's said since is remembered")

        relaunched.allowRemembering(conversations: [chat.id])
        await relaunched.syncAll([chat])
        XCTAssertEqual(relaunched.entryCount, 2)
    }

    func testRecallStaysWithinTheAllowedConversations() async throws {
        // Another profile's chat about the same topic must not be recalled.
        let mine = Conversation(title: "Mine", messages: [
            ChatMessage(role: .user, content: "How do I sort an array of numbers in Swift?"),
            ChatMessage(role: .assistant, content: "Call sorted() for a new array.")
        ])
        let theirs = Conversation(title: "Theirs", messages: [
            ChatMessage(role: .user, content: "Sorting arrays of numbers in Swift, how?"),
            ChatMessage(role: .assistant, content: "Use sort() to sort in place.")
        ])
        await store.indexConversation(mine)
        await store.indexConversation(theirs)

        let hits = await store.recall("sorting arrays in Swift", excluding: UUID(), within: [mine.id], topK: 5)
        XCTAssertFalse(hits.contains { $0.title == "Theirs" })
        let none = await store.recall("sorting arrays in Swift", excluding: UUID(), within: [], topK: 5)
        XCTAssertTrue(none.isEmpty)
    }

    func testDisabledFeatureIndexesNothing() async {
        UserDefaults.standard.set(false, forKey: "rememberPastChats")
        let conversation = Conversation(
            title: "Off",
            messages: [ChatMessage(role: .user, content: "hi"), ChatMessage(role: .assistant, content: "hey")]
        )
        await store.indexConversation(conversation)
        XCTAssertEqual(store.entryCount, 0)
    }
}

// MARK: - New persistence fields

final class NewFieldPersistenceTests: XCTestCase {

    func testCitationsAndDocumentsFromBeforeWebPagesStillDecode() throws {
        let source = try JSONDecoder().decode(
            MessageSource.self,
            from: Data(#"{"id":"\#(UUID().uuidString)","documentName":"a.pdf","snippet":"text"}"#.utf8)
        )
        XCTAssertNil(source.webAddress)
        let document = try JSONDecoder().decode(
            KnowledgeDocument.self,
            from: Data(#"{"id":"\#(UUID().uuidString)","name":"a.pdf","addedAt":0,"chunkCount":2}"#.utf8)
        )
        XCTAssertNil(document.webAddress)
    }

    func testConversationSummaryFieldsRoundtrip() throws {
        var conversation = Conversation(title: "Long chat")
        conversation.messages = [ChatMessage(role: .user, content: "hi")]
        conversation.contextSummary = "They discussed sorting."
        conversation.summarizedMessageCount = 12

        let decoded = try JSONDecoder().decode(
            Conversation.self,
            from: JSONEncoder().encode(conversation)
        )
        XCTAssertEqual(decoded.contextSummary, "They discussed sorting.")
        XCTAssertEqual(decoded.summarizedMessageCount, 12)
    }

    func testLegacyConversationDefaultsSummaryFields() throws {
        var conversation = Conversation(title: "Legacy")
        conversation.messages = [ChatMessage(role: .user, content: "hi")]
        var object = try JSONSerialization.jsonObject(
            with: JSONEncoder().encode(conversation)
        ) as! [String: Any]
        object.removeValue(forKey: "contextSummary")
        object.removeValue(forKey: "summarizedMessageCount")
        let decoded = try JSONDecoder().decode(
            Conversation.self,
            from: JSONSerialization.data(withJSONObject: object)
        )
        XCTAssertNil(decoded.contextSummary)
        XCTAssertEqual(decoded.summarizedMessageCount, 0)
    }

    func testLegacyKnowledgeDocumentDecodesWithoutNewFields() throws {
        let json = """
        {"id": "\(UUID().uuidString)", "name": "old.pdf", "addedAt": 700000000, "chunkCount": 3}
        """
        let decoded = try JSONDecoder().decode(KnowledgeDocument.self, from: Data(json.utf8))
        XCTAssertNil(decoded.collection)
        XCTAssertNil(decoded.sourcePath)
        XCTAssertNil(decoded.fileModifiedAt)
    }

    func testAgentKnowledgeCollectionsRoundtrip() throws {
        let agent = Agent(name: "Scoped", systemPrompt: "s", knowledgeCollections: ["Papers", "API docs"])
        let decoded = try JSONDecoder().decode(Agent.self, from: JSONEncoder().encode(agent))
        XCTAssertEqual(decoded.knowledgeCollections, ["Papers", "API docs"])
    }

    func testMessagePerfAndReasoningRoundtrip() throws {
        var message = ChatMessage(role: .assistant, content: "Answer")
        message.reasoning = "chain of thought"
        message.generationSeconds = 4.2
        message.tokensPerSecond = 38.5

        let decoded = try JSONDecoder().decode(ChatMessage.self, from: JSONEncoder().encode(message))
        XCTAssertEqual(decoded.reasoning, "chain of thought")
        XCTAssertEqual(decoded.generationSeconds, 4.2)
        XCTAssertEqual(decoded.tokensPerSecond, 38.5)
    }

    func testOllamaPullProgressFraction() {
        XCTAssertEqual(OllamaPullProgress(status: "pulling", completed: 500, total: 1000).fraction, 0.5)
        XCTAssertNil(OllamaPullProgress(status: "verifying", completed: nil, total: nil).fraction)
        XCTAssertNil(OllamaPullProgress(status: "odd", completed: 1, total: 0).fraction)
    }
}

// MARK: - Prompt snippets & MCP catalog

final class PromptSnippetAndCatalogTests: XCTestCase {

    var dataStore: DataStore!
    var testDir: URL!

    override func setUp() {
        super.setUp()
        testDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalMindTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: testDir, withIntermediateDirectories: true)
        dataStore = DataStore(baseDirectoryOverride: testDir)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: testDir)
        dataStore = nil
        super.tearDown()
    }

    /// They come back in the order they were offered in, each with something
    /// to fill in.
    @MainActor
    func testTheStartersKeepTheirOrder() {
        let starters = PromptSnippet.starters()
        starters.shuffled().forEach(dataStore.savePromptSnippet)
        XCTAssertEqual(DataStore(baseDirectoryOverride: testDir).promptSnippets.map(\.title), starters.map(\.title))
        XCTAssertTrue(starters.allSatisfy { $0.text.contains("{{") })
        XCTAssertEqual(PromptSnippet.matching(slashCommand: "/comp", in: starters).map(\.title), ["Compare options"])
    }

    func testSnippetSaveUpdateDeletePersist() {
        var snippet = PromptSnippet(title: "Email intro", text: "Write a professional email about")
        dataStore.savePromptSnippet(snippet)
        XCTAssertEqual(dataStore.promptSnippets.count, 1)

        snippet.text = "Write a friendly email about"
        dataStore.savePromptSnippet(snippet)
        XCTAssertEqual(dataStore.promptSnippets.count, 1, "same ID must update, not duplicate")
        XCTAssertEqual(dataStore.promptSnippets.first?.text, "Write a friendly email about")

        // Survives a store reload.
        let reloaded = DataStore(baseDirectoryOverride: testDir)
        XCTAssertEqual(reloaded.promptSnippets.first?.title, "Email intro")

        dataStore.deletePromptSnippet(snippet)
        XCTAssertTrue(dataStore.promptSnippets.isEmpty)
        let reloadedAfterDelete = DataStore(baseDirectoryOverride: testDir)
        XCTAssertTrue(reloadedAfterDelete.promptSnippets.isEmpty)
    }

    func testCatalogEntriesAreWellFormed() {
        let entries = MCPCatalog.all
        XCTAssertGreaterThanOrEqual(entries.count, 16)
        // IDs and display names must be unique — they key the install UI.
        XCTAssertEqual(Set(entries.map(\.id)).count, entries.count)
        XCTAssertEqual(Set(entries.map(\.name)).count, entries.count)
        for entry in entries {
            XCTAssertFalse(entry.description.isEmpty, "\(entry.id) needs a description")
            switch entry.template.transport {
            case let .stdio(command, args, _):
                XCTAssertFalse(command.isEmpty)
                XCTAssertFalse(args.isEmpty, "\(entry.id) should launch a package")
            case let .http(url, _):
                XCTAssertTrue(url.hasPrefix("https://"), "\(entry.id) should be reached securely")
            }
        }
    }
}

// MARK: - Rolling summary invalidation

final class RollingSummaryInvalidationTests: XCTestCase {

    var dataStore: DataStore!
    var testDir: URL!

    override func setUp() {
        super.setUp()
        testDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalMindTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: testDir, withIntermediateDirectories: true)
        dataStore = DataStore(baseDirectoryOverride: testDir)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: testDir)
        dataStore = nil
        super.tearDown()
    }

    /// A conversation of `count` messages whose first `summarized` are
    /// covered by a saved summary.
    private func summarizedConversation(count: Int = 6, summarized: Int = 4) -> Conversation {
        var conversation = Conversation(title: "Long")
        conversation.messages = (0..<count).map {
            ChatMessage(role: $0 % 2 == 0 ? .user : .assistant, content: "message \($0)")
        }
        conversation.contextSummary = "They talked about messages 0 to 3."
        conversation.summarizedMessageCount = summarized
        dataStore.saveConversation(conversation)
        return dataStore.conversations.first { $0.id == conversation.id }!
    }

    func testAppendingKeepsTheSummary() {
        var conversation = summarizedConversation()
        conversation.messages.append(ChatMessage(role: .user, content: "new"))
        dataStore.saveConversation(conversation)
        let saved = dataStore.conversations.first { $0.id == conversation.id }!
        XCTAssertEqual(saved.summarizedMessageCount, 4)
        XCTAssertNotNil(saved.contextSummary)
    }

    func testEditingAfterTheSummarizedStretchKeepsTheSummary() {
        var conversation = summarizedConversation()
        conversation.messages[5].content = "changed"
        dataStore.saveConversation(conversation)
        XCTAssertEqual(dataStore.conversations.first { $0.id == conversation.id }?.summarizedMessageCount, 4)
    }

    func testEditingASummarizedMessageDropsTheSummary() {
        var conversation = summarizedConversation()
        conversation.messages[1].content = "something else entirely"
        dataStore.saveConversation(conversation)
        let saved = dataStore.conversations.first { $0.id == conversation.id }!
        XCTAssertNil(saved.contextSummary)
        XCTAssertEqual(saved.summarizedMessageCount, 0)
    }

    func testTruncatingIntoTheSummarizedStretchDropsTheSummary() {
        var conversation = summarizedConversation()
        conversation.messages = Array(conversation.messages.prefix(2))
        dataStore.saveConversation(conversation)
        let saved = dataStore.conversations.first { $0.id == conversation.id }!
        XCTAssertNil(saved.contextSummary)
        XCTAssertEqual(saved.summarizedMessageCount, 0)
    }

    func testDeletingASummarizedMessageDropsTheSummary() {
        var conversation = summarizedConversation()
        conversation.messages.remove(at: 0)
        dataStore.saveConversation(conversation)
        XCTAssertEqual(dataStore.conversations.first { $0.id == conversation.id }?.summarizedMessageCount, 0)
    }

    func testSharePrefix() {
        let a = ChatMessage(role: .user, content: "a")
        let b = ChatMessage(role: .assistant, content: "b")
        XCTAssertTrue(Conversation.sharePrefix([a, b], [a, b], count: 2))
        XCTAssertTrue(Conversation.sharePrefix([a, b], [a], count: 1))
        XCTAssertTrue(Conversation.sharePrefix([], [], count: 0))
        XCTAssertFalse(Conversation.sharePrefix([a, b], [a], count: 2))
        XCTAssertFalse(Conversation.sharePrefix([a, b], [b, a], count: 1))
    }

    func testTheTokenCountWarnsOnceTheChatOutgrowsTheContextWindow() {
        XCTAssertNil(TokenEstimator.contextNote(tokens: 3_000, window: 4_096))
        XCTAssertNil(TokenEstimator.contextNote(tokens: 4_096, window: 4_096))
        let note = TokenEstimator.contextNote(tokens: 9_000, window: 8_192)
        XCTAssertNotNil(note)
        XCTAssertTrue(note?.contains("8K") == true, note ?? "")
        XCTAssertNil(TokenEstimator.contextNote(tokens: 9_000, window: 0))
        let served = TokenEstimator.contextNote(tokens: 9_000, window: 4_096, server: "LM Studio")
        XCTAssertTrue(served?.contains("context window LM Studio loaded the model with") == true, served ?? "")
    }

    func testLMStudioSaysHowLongAContextAModelWasLoadedWith() throws {
        let json = #"""
        {"data": [
            {"id": "a", "type": "llm", "state": "loaded", "max_context_length": 131072, "loaded_context_length": 32768},
            {"id": "b", "type": "llm", "state": "not-loaded", "max_context_length": 131072},
            {"id": "c", "type": "llm", "state": "loaded", "max_context_length": 8192}
        ]}
        """#
        let listing = try JSONDecoder().decode(LMStudioModelsResponse.self, from: Data(json.utf8))
        XCTAssertEqual(LMStudioModel.windows(in: listing.data), ["a": 32768])
    }
}
