//
//  ChatGenerationServiceTests.swift
//  LocalMindTests
//
//  End-to-end tests for the background generation pipeline using a
//  scriptable mock backend: parallel conversations, cancellation,
//  variants, attribution, auto-routing, and think-block stripping.
//

import XCTest
@testable import LocalMind

// MARK: - Mock backend

/// Scriptable AIServiceProtocol: streams canned chunks (with optional
/// per-chunk delay) and records every call it receives.
final class MockAIService: AIServiceProtocol, @unchecked Sendable {
    struct StreamCall: Sendable {
        let messageContents: [String]
        let messageRoles: [String]
        let systemPrompt: String?
        let modelOverride: String?
        let temperature: Double?
        let toolNames: [String]?
    }

    let backendName = "Mock"
    let backend: AIBackend = .ollama

    private let lock = NSLock()
    private var _streamCalls: [StreamCall] = []
    private var _onceCalls: [String] = []

    var streamCalls: [StreamCall] {
        lock.lock(); defer { lock.unlock() }
        return _streamCalls
    }

    var onceCalls: [String] {
        lock.lock(); defer { lock.unlock() }
        return _onceCalls
    }

    /// Chunks yielded by streamChat, in order.
    var chunks: [String]
    /// Delay before each chunk, for cancellation-timing tests.
    var chunkDelayNanos: UInt64
    /// Reply for generateOnce (used by auto-routing).
    var generateOnceReply: String
    /// Delay before that reply, or before `onceError` in its place.
    var onceDelayNanos: UInt64 = 0
    var onceError: Error?
    /// When set, streamChat fails with this error instead of yielding.
    var errorToThrow: Error?
    /// When set, streamChat fails with this error once `chunks` are out.
    var errorAfterChunks: Error?
    /// When non-empty, each streamChat call consumes the next element and
    /// yields exactly those chunks (for tool-loop tests). Overrides `chunks`.
    private var _scriptedRounds: [[AIStreamChunk]] = []
    var scriptedRounds: [[AIStreamChunk]] {
        get { lock.lock(); defer { lock.unlock() }; return _scriptedRounds }
        set { lock.lock(); _scriptedRounds = newValue; lock.unlock() }
    }

    init(chunks: [String] = ["Hello", " world"],
         chunkDelayNanos: UInt64 = 0,
         generateOnceReply: String = "OK") {
        self.chunks = chunks
        self.chunkDelayNanos = chunkDelayNanos
        self.generateOnceReply = generateOnceReply
    }

    func checkAvailability() async -> Bool { true }

    /// Whether it lets a chat be read before the question.
    var readsAhead = false
    func canReadAhead(model: String?) async -> Bool { readsAhead }

    private var _warmUps: [Int?] = []
    /// The context window each warm-up asked for.
    var warmUps: [Int?] { lock.withLock { _warmUps } }

    func warmUp(model: String?, contextLength: Int?) async {
        lock.withLock { _warmUps.append(contextLength) }
    }

    func streamChat(messages: [ChatMessage], systemPrompt: String?, modelOverride: String?, parameters: AIParameters?, tools: [AITool]?) -> AsyncThrowingStream<AIStreamChunk, Error> {
        lock.lock()
        _streamCalls.append(StreamCall(
            messageContents: messages.map(\.content),
            messageRoles: messages.map { $0.role.rawValue },
            systemPrompt: systemPrompt,
            modelOverride: modelOverride,
            temperature: parameters?.temperature,
            toolNames: tools.map { $0.map(\.name) }
        ))
        // A scripted round takes precedence over the plain text chunks.
        let scripted: [AIStreamChunk]? = _scriptedRounds.isEmpty ? nil : _scriptedRounds.removeFirst()
        lock.unlock()

        let chunks = self.chunks
        let delay = self.chunkDelayNanos
        let error = self.errorToThrow
        let errorAfterChunks = self.errorAfterChunks
        return AsyncThrowingStream { continuation in
            let task = Task {
                if let error {
                    continuation.finish(throwing: error)
                    return
                }
                if let scripted {
                    for chunk in scripted {
                        if delay > 0 { try? await Task.sleep(nanoseconds: delay) }
                        if Task.isCancelled { break }
                        continuation.yield(chunk)
                    }
                    continuation.yield(.done)
                    continuation.finish()
                    return
                }
                for chunk in chunks {
                    if delay > 0 { try? await Task.sleep(nanoseconds: delay) }
                    if Task.isCancelled { break }
                    continuation.yield(.text(chunk))
                }
                if let errorAfterChunks {
                    continuation.finish(throwing: errorAfterChunks)
                    return
                }
                continuation.yield(.done)
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func generateOnce(prompt: String, systemPrompt: String?, modelOverride: String?, parameters: AIParameters?, tools: [AITool]?) async throws -> String {
        lock.withLock { _onceCalls.append(prompt) }
        if onceDelayNanos > 0 { try? await Task.sleep(nanoseconds: onceDelayNanos) }
        if let onceError { throw onceError }
        return generateOnceReply
    }
}

// MARK: - Generation pipeline tests

@MainActor
final class ChatGenerationServiceTests: XCTestCase {

    var dataStore: DataStore!
    var aiManager: AIServiceManager!
    var generationService: ChatGenerationService!
    var mock: MockAIService!
    var testDir: URL!
    private var savedKnowledgeFlag: Bool!

    override func setUp() {
        super.setUp()
        testDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalMindTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: testDir, withIntermediateDirectories: true)

        dataStore = DataStore(baseDirectoryOverride: testDir)
        aiManager = AIServiceManager()
        mock = MockAIService()
        aiManager.setServiceForTesting(mock)
        generationService = ChatGenerationService(dataStore: dataStore, aiManager: aiManager)

        // Pin the defaults the pipeline reads so a developer's real settings
        // can't change test behaviour.
        savedKnowledgeFlag = UserDefaults.standard.bool(forKey: "useKnowledgeBase")
        UserDefaults.standard.set(false, forKey: "useKnowledgeBase")
    }

    override func tearDown() {
        UserDefaults.standard.set(savedKnowledgeFlag, forKey: "useKnowledgeBase")
        try? FileManager.default.removeItem(at: testDir)
        dataStore = nil
        aiManager = nil
        generationService = nil
        mock = nil
        super.tearDown()
    }

    /// The second question about a long file was answered without it.
    func testALongFileStaysForTheNextQuestion() {
        let file = ComposerAttachment(name: "report.txt", fullText: String(repeating: "The ferry runs again. ", count: 2000))
        let messages = [
            ChatMessage(role: .user, content: ComposerAttachment.message(text: "Sum it up", attachments: [file])),
            ChatMessage(role: .assistant, content: "It's about a ferry."),
            ChatMessage(role: .user, content: "When does it run?")
        ]
        let sent = ChatGenerationService.shorteningFiles(in: messages, question: 6000, earlier: 4300)
        let selection = ChatGenerationService.selectSteadyContext(
            messages: sent, summarized: 0, maxMessages: 20, tokenBudget: 6000
        )
        XCTAssertEqual(selection.included.count, 3)
        XCTAssertTrue(selection.included[0].content.contains("The ferry runs again."))
        XCTAssertTrue(selection.included[0].content.hasSuffix("Sum it up"))
        XCTAssertEqual(sent[1...].map(\.content), messages[1...].map(\.content))
    }

    // MARK: Messages sent while an answer is being written

    func testAMessageSentDuringAnAnswerGoesWhenItsDone() async {
        mock.chunkDelayNanos = 30_000_000
        let conversation = makeConversation()
        generationService.start(conversationID: conversation.id)
        generationService.sendNext(ChatMessage(role: .user, content: "And then?"), in: conversation.id)
        generationService.sendNext(ChatMessage(role: .user, content: "Briefly."), in: conversation.id)
        await generationService.waitUntilFinished(conversation.id)

        let messages = storedConversation(conversation.id)?.messages ?? []
        XCTAssertEqual(messages.map(\.role), [.user, .assistant, .user, .assistant])
        XCTAssertEqual(messages.dropFirst(2).first?.content, "And then?\n\nBriefly.")
        XCTAssertEqual(mock.streamCalls.count, 2)
        XCTAssertNil(generationService.waiting[conversation.id])
    }

    func testAMessageWaitingBehindAStoppedAnswerComesBack() async {
        mock.chunkDelayNanos = 50_000_000
        let conversation = makeConversation()
        generationService.start(conversationID: conversation.id)
        generationService.sendNext(ChatMessage(role: .user, content: "Next"), in: conversation.id)
        generationService.stop(conversationID: conversation.id)
        try? await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertFalse(generationService.isStreaming(conversation.id))
        XCTAssertNil(generationService.waiting[conversation.id])
        XCTAssertEqual(generationService.takeReturned(in: conversation.id)?.content, "Next")
        XCTAssertFalse(storedConversation(conversation.id)?.messages.contains { $0.content == "Next" } ?? true)
    }

    func testAMessageWaitingBehindAFailureIsntSent() async {
        mock.errorToThrow = AIServiceError.serverError("model crashed")
        let conversation = makeConversation()
        generationService.start(conversationID: conversation.id)
        generationService.sendNext(ChatMessage(role: .user, content: "Next"), in: conversation.id)
        await generationService.waitUntilFinished(conversation.id)
        XCTAssertEqual(generationService.takeReturned(in: conversation.id)?.content, "Next")
        XCTAssertEqual(storedConversation(conversation.id)?.messages.count, 2)
    }

    func testAWaitingMessageIsBackAfterARelaunch() throws {
        let conversation = makeConversation()
        let file = ComposerAttachment(name: "notes.txt", fullText: "one")
        generationService.sendNext(
            ChatMessage(role: .user, content: ComposerAttachment.message(text: "Read this", attachments: [file])), in: conversation.id
        )
        let relaunched = ChatGenerationService(dataStore: dataStore, aiManager: aiManager)
        XCTAssertTrue(relaunched.waiting.isEmpty, "not sent on its own")
        let message = try XCTUnwrap(relaunched.takeReturned(in: conversation.id))
        XCTAssertEqual(ComposerAttachment.split(message.content).text, "Read this")
        XCTAssertEqual(ComposerAttachment.split(message.content).attachments.map(\.name), ["notes.txt"])

        let again = ChatGenerationService(dataStore: dataStore, aiManager: aiManager)
        XCTAssertTrue(again.returned.isEmpty, "back only once")
    }

    func testATemporaryChatsWaitingMessageIsntWrittenToDisk() {
        var conversation = Conversation(title: "Test", messages: [ChatMessage(role: .user, content: "Hi")])
        conversation.isTemporary = true
        dataStore.saveConversation(conversation)
        generationService.sendNext(ChatMessage(role: .user, content: "Between us"), in: conversation.id)
        let relaunched = ChatGenerationService(dataStore: dataStore, aiManager: aiManager)
        XCTAssertTrue(relaunched.returned.isEmpty)
        XCTAssertNotNil(generationService.waiting[conversation.id])
    }

    // MARK: Naming

    func testAChatIsNamedOnceAfterItsAnswer() async {
        mock.generateOnceReply = "🐍 Python Sorting Help"
        var conversation = makeConversation(question: "How do I sort a list?")
        conversation.title = "New Conversation"
        dataStore.saveConversation(conversation)
        await generationService.name(conversation.id)
        XCTAssertTrue(mock.onceCalls.isEmpty, "not before there's an answer")

        generationService.start(conversationID: conversation.id)
        await generationService.waitUntilFinished(conversation.id)
        await generationService.name(conversation.id)
        await generationService.name(conversation.id)
        XCTAssertEqual(mock.onceCalls.count, 1, "the icon and the title in one request")
        XCTAssertEqual(storedConversation(conversation.id)?.title, "Python Sorting Help")
        XCTAssertEqual(storedConversation(conversation.id)?.emoji, "🐍")
    }

    func testAChatsOwnNameStays() async {
        mock.generateOnceReply = "🐍 Python Sorting Help"
        let conversation = makeConversation() // titled "Test"
        generationService.start(conversationID: conversation.id)
        await generationService.waitUntilFinished(conversation.id)
        await generationService.name(conversation.id)
        XCTAssertEqual(storedConversation(conversation.id)?.title, "Test")
        XCTAssertEqual(storedConversation(conversation.id)?.emoji, "🐍")
    }

    func testATitleInMixedLettersIsAskedForAgain() async {
        mock.generateOnceReply = "🥒 Яденia с тиквички"
        var conversation = Conversation(title: "New Conversation", messages: [ChatMessage(role: .user, content: "Какво да сготвя с тиквички?")])
        conversation.emoji = nil
        dataStore.saveConversation(conversation)
        generationService.start(conversationID: conversation.id)
        await generationService.waitUntilFinished(conversation.id)
        await generationService.name(conversation.id)
        XCTAssertEqual(mock.onceCalls.count, 2)
        XCTAssertEqual(storedConversation(conversation.id)?.title.contains("ia"), false, "the question's own words instead")
        XCTAssertFalse(StrayWords.mixesLetters("Филми на DVD-та и 5G"))
    }

    // MARK: Getting the model ready

    private func waitForWarmUps(_ count: Int) async {
        for _ in 0..<200 where mock.warmUps.count < count { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    func testTypingLoadsTheModelOnceInAWhile() async {
        let conversation = makeConversation()
        let start = Date()
        for second in 0..<5 {
            generationService.warmUp(for: conversation, at: start.addingTimeInterval(Double(second)), memoryIsShort: false)
        }
        await waitForWarmUps(1)
        generationService.warmUp(for: conversation, at: start.addingTimeInterval(300), memoryIsShort: false)
        await waitForWarmUps(2)
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(mock.warmUps.count, 2, "not once per key pressed")
        XCTAssertEqual(mock.warmUps.first, aiManager.aiParameters.contextLength, "another window would load it twice")
    }

    private func waitForCalls(_ count: Int) async {
        for _ in 0..<200 where mock.streamCalls.count < count { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    private func longChat() -> Conversation {
        var conversation = makeConversation()
        conversation.messages = [
            ChatMessage(role: .user, content: "Tell me about bees."),
            ChatMessage(role: .assistant, content: String(repeating: "Bees live in a hive and dance to tell where flowers are. ", count: 80)),
        ]
        dataStore.saveConversation(conversation)
        return conversation
    }

    func testALongChatIsReadOnceWhileTheQuestionIsTyped() async {
        mock.readsAhead = true
        var conversation = longChat()
        for _ in 0..<5 { generationService.warmUp(for: conversation, memoryIsShort: false) }
        await waitForCalls(1)
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(mock.streamCalls.count, 1)

        conversation.messages.append(ChatMessage(role: .user, content: "How many legs?"))
        dataStore.saveConversation(conversation)
        generationService.start(conversationID: conversation.id)
        await generationService.waitUntilFinished(conversation.id)
        let ahead = mock.streamCalls[0], asked = mock.streamCalls[1]
        XCTAssertEqual(ahead.systemPrompt, asked.systemPrompt)
        XCTAssertEqual(ahead.messageContents.dropLast(), asked.messageContents.dropLast(), "or nothing read is of use")
        XCTAssertEqual(storedConversation(conversation.id)?.messages.count, 4, "nothing of it is in the chat")
    }

    func testTheQuestionWaitsForItsChatToBeRead() async {
        mock.readsAhead = true
        mock.chunkDelayNanos = 150_000_000
        var conversation = longChat()
        generationService.warmUp(for: conversation, memoryIsShort: false)
        await waitForCalls(1)
        conversation.messages.append(ChatMessage(role: .user, content: "How many legs?"))
        dataStore.saveConversation(conversation)
        generationService.start(conversationID: conversation.id)
        try? await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(mock.streamCalls.count, 1, "a server drops what it read of a request that's broken off")
        await generationService.waitUntilFinished(conversation.id)
        XCTAssertEqual(storedConversation(conversation.id)?.messages.last?.content, "Hello world")
    }

    func testWhatIsShortOrCostsMoneyIsNotReadAhead() async {
        generationService.warmUp(for: longChat(), memoryIsShort: false)
        mock.readsAhead = true
        var short = makeConversation()
        short.systemPromptOverride = "Be brief."
        generationService.warmUp(for: short, memoryIsShort: false)
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertTrue(mock.streamCalls.isEmpty)
    }

    func testWhatIsWrittenFromATextIsWrittenAtOnce() {
        aiManager.aiParameters.thinksFirst = nil
        XCTAssertEqual(aiManager.writingParameters(temperature: 0.4).thinksFirst, false)
        aiManager.aiParameters.thinksFirst = true
        XCTAssertEqual(aiManager.writingParameters(temperature: 0.4).thinksFirst, true, "it was chosen")
        aiManager.aiParameters.thinksFirst = nil
    }

    func testNewChatsAreReadAsOne() {
        XCTAssertEqual(
            ChatGenerationService.whatIsRead(before: nil, in: Conversation(toolType: .chat)),
            ChatGenerationService.whatIsRead(before: 0, in: Conversation(messages: [ChatMessage(role: .user, content: "Hi")]))
        )
    }

    func testNothingIsLoadedWhenMemoryIsShort() async {
        generationService.warmUp(for: makeConversation(), memoryIsShort: true)
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertTrue(mock.warmUps.isEmpty)
    }

    // MARK: Helpers

    /// Creates, saves, and returns a conversation ending in a user message.
    private func makeConversation(question: String = "Hi there", agentID: UUID? = nil, autoRoute: Bool = false) -> Conversation {
        var conversation = Conversation(
            title: "Test",
            messages: [ChatMessage(role: .user, content: question)],
            agentID: agentID
        )
        conversation.autoRouteAgent = autoRoute
        dataStore.saveConversation(conversation)
        return conversation
    }

    private func storedConversation(_ id: UUID) -> Conversation? {
        dataStore.conversations.first { $0.id == id }
    }

    /// Waits (yielding the main actor) until the generation finishes.
    private func waitForFinish(_ id: UUID, timeout: TimeInterval = 5) async {
        let start = Date()
        while generationService.isStreaming(id), Date().timeIntervalSince(start) < timeout {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    /// Waits until some streamed text is visible for the conversation.
    private func waitForFirstText(_ id: UUID, timeout: TimeInterval = 5) async {
        let start = Date()
        while generationService.streamingText(id).isEmpty,
              generationService.isStreaming(id),
              Date().timeIntervalSince(start) < timeout {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    // MARK: Core pipeline

    func testGenerationAppendsAssistantMessage() async {
        let conversation = makeConversation()

        generationService.start(conversationID: conversation.id)
        XCTAssertTrue(generationService.isStreaming(conversation.id))
        await waitForFinish(conversation.id)

        let stored = storedConversation(conversation.id)
        XCTAssertEqual(stored?.messages.count, 2)
        XCTAssertEqual(stored?.messages.last?.role, .assistant)
        XCTAssertEqual(stored?.messages.last?.content, "Hello world")
        XCTAssertNotNil(stored?.messages.last?.modelUsed, "answers should record which model produced them")
        XCTAssertFalse(generationService.isStreaming(conversation.id))
        XCTAssertTrue(generationService.hasUnseenReply(conversation.id))

        generationService.markSeen(conversation.id)
        XCTAssertFalse(generationService.hasUnseenReply(conversation.id))
    }

    func testUnreadRepliesSurviveARelaunch() async {
        let read = makeConversation()
        let unread = makeConversation()
        generationService.start(conversationID: read.id)
        generationService.start(conversationID: unread.id)
        await waitForFinish(read.id)
        await waitForFinish(unread.id)
        generationService.markSeen(read.id)

        let relaunched = ChatGenerationService(dataStore: dataStore, aiManager: aiManager)
        XCTAssertTrue(relaunched.hasUnseenReply(unread.id))
        XCTAssertFalse(relaunched.hasUnseenReply(read.id))

        // A chat deleted meanwhile isn't brought back as unread.
        dataStore.deleteConversation(storedConversation(unread.id)!)
        let again = ChatGenerationService(dataStore: dataStore, aiManager: aiManager)
        XCTAssertFalse(again.hasUnseenReply(unread.id))
    }

    func testSigningOutStopsThatProfilesAnswersOnly() async {
        mock.chunks = Array(repeating: "word ", count: 50)
        mock.chunkDelayNanos = 50_000_000
        let alice = UUID(), bob = UUID()
        var hers = Conversation(title: "Hers", messages: [ChatMessage(role: .user, content: "Hi")])
        hers.profileID = alice
        var his = Conversation(title: "His", messages: [ChatMessage(role: .user, content: "Hi")])
        his.profileID = bob
        dataStore.saveConversation(hers)
        dataStore.saveConversation(his)
        generationService.start(conversationID: hers.id)
        generationService.start(conversationID: his.id)
        await waitForFirstText(hers.id)

        NotificationCenter.default.post(name: .profileSignedOut, object: alice)
        XCTAssertFalse(generationService.isStreaming(hers.id), "Alice's answer stops when she signs out")
        XCTAssertTrue(generationService.isStreaming(his.id), "Bob's carries on")
        XCTAssertEqual(storedConversation(hers.id)?.messages.last?.role, .assistant, "what she had is kept")
        generationService.stop(conversationID: his.id)
    }

    func testMarkAllSeenClearsOnlyTheGivenChats() async {
        let mine = makeConversation()
        let theirs = makeConversation()
        generationService.start(conversationID: mine.id)
        generationService.start(conversationID: theirs.id)
        await waitForFinish(mine.id)
        await waitForFinish(theirs.id)

        generationService.markAllSeen([mine.id, UUID()])
        XCTAssertFalse(generationService.hasUnseenReply(mine.id))
        XCTAssertTrue(generationService.hasUnseenReply(theirs.id))
    }

    func testParallelGenerationsAcrossConversations() async {
        mock.chunks = ["answer"]
        mock.chunkDelayNanos = 100_000_000 // 100ms — long enough to overlap

        let first = makeConversation(question: "First question")
        let second = makeConversation(question: "Second question")

        generationService.start(conversationID: first.id)
        generationService.start(conversationID: second.id)

        // Both must be in flight at the same time — this is the whole point
        // of moving generation out of the view.
        XCTAssertTrue(generationService.isStreaming(first.id))
        XCTAssertTrue(generationService.isStreaming(second.id))

        await waitForFinish(first.id)
        await waitForFinish(second.id)

        XCTAssertEqual(storedConversation(first.id)?.messages.last?.content, "answer")
        XCTAssertEqual(storedConversation(second.id)?.messages.last?.content, "answer")
        XCTAssertEqual(mock.streamCalls.count, 2)
    }

    func testStopMidStreamKeepsPartialAndNeverDoubleAppends() async {
        mock.chunks = Array(repeating: "chunk ", count: 100)
        mock.chunkDelayNanos = 20_000_000 // 20ms per chunk

        let conversation = makeConversation()
        generationService.start(conversationID: conversation.id)
        await waitForFirstText(conversation.id)

        generationService.stop(conversationID: conversation.id)

        let afterStop = storedConversation(conversation.id)
        XCTAssertEqual(afterStop?.messages.count, 2)
        XCTAssertTrue(afterStop?.messages.last?.content.contains("[Generation stopped]") ?? false)
        XCTAssertTrue(afterStop?.messages.last?.content.contains("chunk") ?? false)
        XCTAssertFalse(generationService.isStreaming(conversation.id))

        // Give the cancelled task time to unwind — it must not append a
        // second assistant message.
        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(storedConversation(conversation.id)?.messages.count, 2)
    }

    func testStoppingKeepsTheRecordOfToolsThatRan() async {
        let run = ToolRun(name: "delete_file", arguments: "{}", result: "done")
        mock.scriptedRounds = [[AIStreamChunk.toolRuns([run])] + Array(repeating: AIStreamChunk.text("word "), count: 100)]
        mock.chunkDelayNanos = 20_000_000

        let conversation = makeConversation()
        generationService.start(conversationID: conversation.id, oneShotModel: "some-model")
        await waitForFirstText(conversation.id)
        generationService.stop(conversationID: conversation.id)

        let last = storedConversation(conversation.id)?.messages.last
        XCTAssertTrue(last?.wasStopped ?? false)
        XCTAssertEqual(last?.toolRuns?.map(\.name), ["delete_file"])
        XCTAssertEqual(last?.modelUsed, "some-model", "a stopped answer still says which model wrote it")
    }

    func testTheModelIsToldTheDate() async {
        let conversation = makeConversation()
        generationService.start(conversationID: conversation.id)
        await waitForFinish(conversation.id)
        XCTAssertTrue(mock.streamCalls.last?.systemPrompt?.contains(ProfileStore.todayLine(for: Date())) ?? false)

        let newYear = Date(timeIntervalSince1970: 1_798_761_600)
        XCTAssertEqual(ProfileStore.todayLine(for: newYear, timeZone: .gmt), "Today is Friday, 1 January 2027.")
    }

    func testAWishGoesWithTheQuestionButNotIntoTheChat() async {
        let conversation = makeConversation()
        let question = conversation.messages.last?.content ?? ""
        generationService.start(conversationID: conversation.id, wish: .shorter)
        await waitForFinish(conversation.id)

        let asked = mock.streamCalls.last?.messageContents.last ?? ""
        XCTAssertTrue(asked.hasPrefix(question))
        XCTAssertTrue(asked.hasSuffix(AnswerWish.shorter.instruction ?? "-"))
        XCTAssertEqual(storedConversation(conversation.id)?.messages.first(where: { $0.role == .user })?.content, question)
    }

    func testAnotherModelIsAskedForOneAnswer() async {
        let conversation = makeConversation()
        generationService.start(conversationID: conversation.id, wish: .model("some-model"))
        await waitForFinish(conversation.id)

        XCTAssertEqual(mock.streamCalls.last?.modelOverride, "some-model")
        XCTAssertEqual(mock.streamCalls.last?.messageContents.last, conversation.messages.last?.content)
        XCTAssertNil(storedConversation(conversation.id)?.modelOverride)
    }

    func testAStoppedAnswerIsSavedWithoutToolMarkers() async {
        mock.chunks = ["Checking.\n\n_🔧 get_time_\n\nIt's "] + Array(repeating: "noon ", count: 100)
        mock.chunkDelayNanos = 20_000_000

        let conversation = makeConversation()
        generationService.start(conversationID: conversation.id)
        await waitForFirstText(conversation.id)
        generationService.stop(conversationID: conversation.id)

        let last = storedConversation(conversation.id)?.messages.last
        XCTAssertTrue(last?.wasStopped ?? false)
        XCTAssertTrue(last?.content.hasPrefix("Checking.\n\nIt's") ?? false, last?.content ?? "nothing saved")
    }

    func testQuestionsAndAnswersTakeTurns() {
        let picture = Data([1])
        func user(_ text: String, _ image: Data? = nil) -> ChatMessage { ChatMessage(role: .user, content: text, imageData: image) }
        func assistant(_ text: String) -> ChatMessage { ChatMessage(role: .assistant, content: text) }

        // The answer to "One" failed, and the one to "Two" was stopped.
        let turns = ChatGenerationService.takingTurns([user("One", picture), user("Two"), assistant(" "), user("Three"), assistant("Four"), user("Five")])
        XCTAssertEqual(turns.map(\.content), ["One\n\nTwo\n\nThree", "Four", "Five"])
        XCTAssertEqual(turns.map(\.imageData), [picture, nil, nil])
        XCTAssertEqual(ChatGenerationService.takingTurns([user("One", picture), user("Two", Data([2]))]).map(\.images), [[picture, Data([2])]])

        // Cut to what fits, the chat still opens with a question; one that
        // began with an answer keeps it.
        let cut = ChatGenerationService.startingAtAQuestion(([assistant("Old"), user("New")], 3))
        XCTAssertEqual(cut.included.map(\.content), ["New"])
        XCTAssertEqual(cut.excludedCount, 4)
        XCTAssertEqual(ChatGenerationService.startingAtAQuestion(([assistant("Hi"), user("Hello")], 0)).included.count, 2)
    }

    func testAConnectionLostPartWayKeepsWhatWasWritten() async {
        mock.chunks = ["The first ", "half"]
        mock.errorAfterChunks = AIServiceError.serverError("boom")

        let conversation = makeConversation()
        generationService.start(conversationID: conversation.id)
        await waitForFinish(conversation.id)

        let last = storedConversation(conversation.id)?.messages.last
        XCTAssertTrue(last?.isFailureNotice ?? false, "the failure is what's shown")
        XCTAssertTrue(last?.content.contains("boom") ?? false)
        XCTAssertEqual(last?.variants?.first, "The first half" + ChatMessage.stoppedMarker)
        XCTAssertEqual(last?.variants?.count, 2)
    }

    func testToolMarkersAreNotAnAnswer() {
        XCTAssertEqual(ChatGenerationService.withoutToolMarkers("\n\n_🔧 get_time_\n\n"), "")
        XCTAssertEqual(ChatGenerationService.withoutToolMarkers("Checking.\n\n_🔧 get_time_\n\nIt's noon."), "Checking.\n\nIt's noon.")
    }

    func testThinkBlocksAreStrippedFromFinalMessage() async {
        mock.chunks = ["<think>", "chain of thought here", "</think>", "\n\nThe answer is 4."]

        let conversation = makeConversation(question: "2+2?")
        generationService.start(conversationID: conversation.id)
        await waitForFinish(conversation.id)

        XCTAssertEqual(storedConversation(conversation.id)?.messages.last?.content, "The answer is 4.")
    }

    func testCarryVariantsBecomeTurnVariants() async {
        mock.chunks = ["fresh answer"]

        let conversation = makeConversation()
        generationService.start(conversationID: conversation.id, carryVariants: [AnswerVersion(content: "old answer")])
        await waitForFinish(conversation.id)

        let last = storedConversation(conversation.id)?.messages.last
        XCTAssertEqual(last?.variants, ["old answer", "fresh answer"])
        XCTAssertEqual(last?.activeVariantIndex, 1)
        XCTAssertEqual(last?.content, "fresh answer")
    }

    func testStreamErrorAppendsReadableErrorMessage() async {
        mock.errorToThrow = AIServiceError.serverError("boom")
        var announced: [String] = []
        generationService.onAnswerFinished = { announced.append($1) }

        let conversation = makeConversation()
        generationService.start(conversationID: conversation.id)
        await waitForFinish(conversation.id)

        let last = storedConversation(conversation.id)?.messages.last
        XCTAssertEqual(last?.role, .assistant)
        XCTAssertTrue(last?.content.contains("⚠️") ?? false)
        XCTAssertTrue(last?.content.contains("boom") ?? false)
        XCTAssertFalse(generationService.isStreaming(conversation.id))
        XCTAssertEqual(announced, [last?.content], "someone in another app hears that it failed")
        XCTAssertTrue(generationService.hasUnseenReply(conversation.id))
    }

    func testAFailureNoticeIsntSentBackAsAnAnswer() async {
        mock.errorToThrow = AIServiceError.serverError("boom")
        var conversation = makeConversation(question: "First question")
        generationService.start(conversationID: conversation.id)
        await waitForFinish(conversation.id)
        XCTAssertEqual(storedConversation(conversation.id)?.messages.last?.isFailureNotice, true)

        mock.errorToThrow = nil
        mock.chunks = ["Answer"]
        conversation = storedConversation(conversation.id)!
        conversation.messages.append(ChatMessage(role: .user, content: "Second question"))
        dataStore.saveConversation(conversation)
        generationService.start(conversationID: conversation.id)
        await waitForFinish(conversation.id)

        let sent = mock.streamCalls.last?.messageContents ?? []
        XCTAssertEqual(sent.filter { $0.hasPrefix("⚠️") }, [])
        XCTAssertEqual(sent.last, "First question\n\nSecond question", "one turn, as some chat templates insist")
        XCTAssertEqual(storedConversation(conversation.id)?.messages.last?.isFailureNotice, false)
    }

    func testTryingAgainAfterAFailedRerollKeepsTheAnswerNotTheFailure() async {
        mock.errorToThrow = AIServiceError.serverError("boom")
        var conversation = makeConversation(question: "Question")
        generationService.start(conversationID: conversation.id, carryVariants: [AnswerVersion(content: "First answer")])
        await waitForFinish(conversation.id)
        let failure = storedConversation(conversation.id)!.messages.last!
        XCTAssertTrue(failure.isFailureNotice)
        XCTAssertEqual(failure.versionsToKeep?.map(\.content), ["First answer"])

        // What Try Again does: take the failure off and ask again.
        mock.errorToThrow = nil
        mock.chunks = ["Second answer"]
        conversation = storedConversation(conversation.id)!
        conversation.messages.removeLast()
        dataStore.saveConversation(conversation)
        generationService.start(conversationID: conversation.id, carryVariants: failure.versionsToKeep)
        await waitForFinish(conversation.id)
        XCTAssertEqual(storedConversation(conversation.id)?.messages.last?.variants, ["First answer", "Second answer"])

        XCTAssertNil(ChatMessage(role: .assistant, content: "⚠️ Can't reach the model").versionsToKeep)
        XCTAssertEqual(ChatMessage(role: .assistant, content: "Hello").versionsToKeep?.map(\.content), ["Hello"])
    }

    func testTheRollingSummaryReadsOnlyWhatWasSaid() {
        let source = ChatGenerationService.summarySource([
            ChatMessage(role: .user, content: "Plan a trip"),
            ChatMessage(role: .assistant, content: "⚠️ Can't reach the model"),
            ChatMessage(role: .tool, content: "{\"weather\": \"sunny\"}"),
            ChatMessage(role: .assistant, content: "Lisbon in May" + ChatMessage.stoppedMarker)
        ])
        XCTAssertEqual(source, "User: Plan a trip\nAssistant: Lisbon in May")
    }

    func testTheFirstSummaryOfALongChatReadsAllOfIt() async {
        mock.generateOnceReply = "They planned a trip."
        var conversation = makeConversation(question: "And now?")
        let earlier = (0..<40).map { index in
            ChatMessage(role: index.isMultiple(of: 2) ? .user : .assistant,
                        content: "fact-\(index)- " + String(repeating: "x", count: 480))
        }
        conversation.messages.insert(contentsOf: earlier, at: 0)
        conversation.title = "Trip"
        dataStore.saveConversation(conversation)
        generationService.start(conversationID: conversation.id)

        func saved() -> Conversation? { dataStore.conversations.first { $0.id == conversation.id } }
        let start = Date()
        while (saved()?.summarizedMessageCount ?? 0) < 31, Date().timeIntervalSince(start) < 5 {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        let covered = saved()?.summarizedMessageCount ?? 0
        XCTAssertGreaterThanOrEqual(covered, 31)
        XCTAssertEqual(saved()?.contextSummary, "They planned a trip.")
        let read = mock.onceCalls.joined()
        for index in 0..<min(covered, 40) {
            XCTAssertTrue(read.contains("fact-\(index)-"), "message \(index) was counted but never read")
        }
    }

    func testASummaryBatchTakesWhatFitsAndAtLeastOne() {
        func messages(_ text: String, count: Int = 3) -> [ChatMessage] {
            (0..<count).map { _ in ChatMessage(role: .user, content: text) }
        }
        let line = "We leave for Porto on Friday."
        let each = TokenEstimator.estimate("User: " + line)
        XCTAssertEqual(ChatGenerationService.summaryBatch(messages(line), limit: each * 2).count, 2)
        XCTAssertEqual(ChatGenerationService.summaryBatch(messages(line), limit: 1).count, 1)
        XCTAssertEqual(ChatGenerationService.summaryBatch(messages(line), limit: 10_000).count, 3)
        XCTAssertEqual(ChatGenerationService.summaryBatch([], limit: 10).count, 0)
        // By characters, as many as in English went in: more than a 4K
        // window holds.
        let chinese = ChatGenerationService.summaryBatch(messages(String(repeating: "旅行计划", count: 100), count: 40), limit: 2_000)
        XCTAssertLessThanOrEqual(TokenEstimator.estimate(chinese.source), 2_050)
    }

    func testAStoppedAnswerGoesBackWithoutTheStopNote() async {
        mock.chunks = ["Answer"]
        var conversation = makeConversation(question: "First question")
        conversation.messages.append(ChatMessage(role: .assistant, content: "Half an answer" + ChatMessage.stoppedMarker))
        conversation.messages.append(ChatMessage(role: .user, content: "Go on"))
        dataStore.saveConversation(conversation)
        generationService.start(conversationID: conversation.id)
        await waitForFinish(conversation.id)

        XCTAssertEqual(mock.streamCalls.last?.messageContents, ["First question", "Half an answer", "Go on"])
        XCTAssertTrue(storedConversation(conversation.id)?.messages[1].content.hasSuffix("*[Generation stopped]*") ?? false,
                      "the chat still shows it was stopped")
    }

    // MARK: Agents in the pipeline

    func testAgentPromptTemperatureAndAttribution() async {
        let agent = Agent(
            name: "TestCoder",
            emoji: "🧪",
            systemPrompt: "You are TestCoder, answer tersely.",
            temperature: 0.25
        )
        dataStore.saveAgent(agent)
        mock.chunks = ["short answer"]

        let conversation = makeConversation(agentID: agent.id)
        generationService.start(conversationID: conversation.id)
        await waitForFinish(conversation.id)

        let call = mock.streamCalls.first
        XCTAssertTrue(call?.systemPrompt?.contains("You are TestCoder") ?? false)
        XCTAssertEqual(call?.temperature, 0.25)

        let last = storedConversation(conversation.id)?.messages.last
        XCTAssertEqual(last?.agentName, "TestCoder")
        XCTAssertEqual(last?.agentEmoji, "🧪")
    }

    func testTheBubbleSaysItIsThinkingUntilThereAreWords() {
        XCTAssertEqual(BubbleView.shownText(streaming: ""), "Thinking…")
        XCTAssertEqual(BubbleView.shownText(streaming: "<think>Hmm"), "Thinking…")
        XCTAssertEqual(BubbleView.shownText(streaming: "<think>Hmm</think>Hello"), "Hello")
        let controller = BubbleWindowController.shared
        let before = controller.conversationID
        defer { controller.conversationID = before }
        controller.conversationID = nil
        XCTAssertFalse(controller.isShowing(UUID()), "a chat the bubble hasn't open isn't being read there")
    }

    /// The field stays where it is while the answer above it grows.
    func testTheBubbleGrowsUpwards() throws {
        let controller = BubbleWindowController.shared
        let window = try XCTUnwrap(controller.window)
        let before = window.frame
        defer { controller.fit(height: 400); window.setFrame(before, display: false) }
        window.setFrameOrigin(NSPoint(x: 100, y: 120))
        controller.fit(height: 110)
        let small = window.frame
        controller.fit(height: 360)
        XCTAssertEqual(window.frame.height - small.height, 250, accuracy: 0.5)
        XCTAssertEqual(window.frame.minY, 120, accuracy: 0.5)
        XCTAssertEqual(window.frame.width, small.width, accuracy: 0.5)

        // On screen, and again and again, as while an answer comes in.
        let wasVisible = window.isVisible
        window.orderFrontRegardless()
        defer { if !wasVisible { window.orderOut(nil) } }
        let bottom = window.frame.minY
        for height in stride(from: CGFloat(120), through: 360, by: 40) {
            controller.fit(height: height)
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertEqual(window.frame.minY, bottom, accuracy: 0.5)
        XCTAssertEqual(window.frame.height, 360, accuracy: 0.5)
    }

    func testAPreparedRequestIsWhatTheChatIsAnsweredWith() async throws {
        let agent = Agent(name: "TestCoder", emoji: "🧪", systemPrompt: "You are TestCoder.", temperature: 0.25)
        dataStore.saveAgent(agent)
        var conversation = Conversation(messages: [
            ChatMessage(role: .user, content: "One"),
            ChatMessage(role: .assistant, content: "⚠️ Couldn't reach Ollama"),
            ChatMessage(role: .user, content: "Two")
        ], agentID: agent.id)
        conversation.temperatureOverride = 0.9

        let prepared = await generationService.prepare(conversation, agent: agent, backend: .ollama)
        let request = try XCTUnwrap(prepared)
        XCTAssertEqual(request.messages.map(\.content), ["One", "Two"])
        XCTAssertTrue(request.systemPrompt.contains("You are TestCoder."))
        XCTAssertEqual(request.parameters.temperature, 0.9, "the chat's own creativity comes before its agent's")
        XCTAssertTrue(request.sources.isEmpty)

        XCTAssertNil(prepared?.parameters.thinksFirst)
        var hurried = conversation
        hurried.thinksFirstOverride = false
        let kept = try JSONDecoder().decode(Conversation.self, from: JSONEncoder().encode(hurried))
        let quick = await generationService.prepare(kept, agent: agent, backend: .ollama)
        XCTAssertEqual(quick?.parameters.thinksFirst, false)
        var spoken = request
        spoken.answerAloud(thinkingAsIs: false)
        XCTAssertEqual(spoken.parameters.thinksFirst, false, "a talk doesn't wait for it")
        XCTAssertTrue(spoken.systemPrompt.hasPrefix(request.systemPrompt))
        XCTAssertTrue(spoken.systemPrompt.contains("read aloud"))
        spoken = request
        spoken.answerAloud(thinkingAsIs: true)
        XCTAssertNil(spoken.parameters.thinksFirst)
        let served = await generationService.prepare(conversation, agent: agent, backend: .openAICompatible, serverWindow: 32_768)
        XCTAssertEqual(served?.parameters.contextLength, 32_768, "what the server loaded it with, not the app's setting")
        let apple = await generationService.prepare(conversation, agent: agent, backend: .appleFoundationModels)
        XCTAssertLessThanOrEqual(try XCTUnwrap(apple?.parameters.contextLength), 4096)
    }

    func testAChatInOtherLettersIsAnsweredSteadily() async throws {
        func temperature(_ question: String, _ change: (inout Conversation) -> Void = { _ in }) async -> Double? {
            var conversation = Conversation(messages: [ChatMessage(role: .user, content: question)])
            change(&conversation)
            return await generationService.prepare(conversation, agent: nil, backend: .ollama)?.parameters.temperature
        }
        aiManager.aiParameters.temperature = AIParameters.default.temperature
        let bulgarian = await temperature("Защо котките мъркат?"), english = await temperature("Why do cats purr?")
        let chosen = await temperature("Защо котките мъркат?") { $0.temperatureOverride = 0.9 }
        XCTAssertEqual(bulgarian, StrayWords.steadyTemperature)
        XCTAssertEqual(english, AIParameters.default.temperature)
        XCTAssertEqual(chosen, 0.9)
        aiManager.aiParameters.temperature = 1
        let inSettings = await temperature("Защо котките мъркат?")
        XCTAssertEqual(inSettings, 1, "what was chosen in Settings holds")
        aiManager.aiParameters.temperature = AIParameters.default.temperature
    }

    /// A follow-up asks about the file attached to the message before it.
    func testRowsAQuestionNamesInAnAttachedTableAreAddedUp() async throws {
        let table = try XCTUnwrap(SpreadsheetText.delimited("Shop,Amount\nLidl,10.5\nShell,60\nLidl,20\nCinema,12", named: "bank", fileExtension: "csv"))
        let conversation = Conversation(messages: [
            ChatMessage(role: .user, content: ComposerAttachment.message(text: "What is this?", attachments: [ComposerAttachment(name: "bank.csv", fullText: table)])),
            ChatMessage(role: .assistant, content: "A bank statement."),
            ChatMessage(role: .user, content: "How much went to Lidl?")
        ])
        let request = await generationService.prepare(conversation, agent: nil, backend: .ollama)
        let asked = try XCTUnwrap(try XCTUnwrap(request).messages.last).content
        XCTAssertTrue(asked.contains("In bank, 2 rows mention “Lidl”: Amount total 30.5, average 15.25"), asked)
    }

    func testADayAQuestionNamesIsLookedUpInAnAttachedCalendar() async throws {
        let calendar = try XCTUnwrap(CalendarAndContactsText.calendar(
            "BEGIN:VCALENDAR\nBEGIN:VEVENT\nDTSTART;VALUE=DATE:20200107\nSUMMARY:Choir practice\nRRULE:FREQ=WEEKLY\nEND:VEVENT\nEND:VCALENDAR"
        ))
        let conversation = Conversation(messages: [
            ChatMessage(role: .user, content: ComposerAttachment.message(
                text: "What do I have on 5 May 2026?", attachments: [ComposerAttachment(name: "Home.ics", fullText: calendar)]
            ))
        ])
        let request = await generationService.prepare(conversation, agent: nil, backend: .ollama)
        let asked = try XCTUnwrap(try XCTUnwrap(request).messages.last).content
        XCTAssertTrue(asked.contains("In the calendar, on Tuesday, 5 May 2026: Tuesday, 5 May 2026: Choir practice"), asked)
    }

    /// The result goes to the model and not into the chat.
    func testASumInTheQuestionGoesToTheModelWorkedOut() async throws {
        let conversation = Conversation(messages: [
            ChatMessage(role: .user, content: "what is 2 + 2"), ChatMessage(role: .assistant, content: "4"),
            ChatMessage(role: .user, content: "What is 4,837 × 269?")
        ])
        let request = await generationService.prepare(conversation, agent: nil, backend: .ollama)
        let prepared = try XCTUnwrap(request)
        let asked = try XCTUnwrap(prepared.messages.last).content
        XCTAssertTrue(asked.hasPrefix("What is 4,837 × 269?"), asked)
        XCTAssertTrue(asked.contains("4837 * 269 = 1301153"), asked)
        XCTAssertEqual(prepared.messages.first?.content, "what is 2 + 2")
        XCTAssertEqual(prepared.figures, ["4837 * 269 = 1301153"], "for showing under the answer")
    }

    func testAFollowUpIsAnsweredFromTheDocumentTheQuestionBeforeItRead() async throws {
        try XCTSkipUnless(EmbeddingService.isAvailable, "no on-device embeddings")
        let store = KnowledgeBaseStore.shared
        let collection = "Follow-up \(UUID().uuidString)"
        await store.addDocument(
            name: "followup-boiler.txt", text: "The Nimbus boiler carries a seven year warranty. Repairs go through Halvorsen Heating.", collection: collection
        )
        for index in 0..<6 {
            await store.addDocument(name: "followup-other-\(index).txt", text: "What about it? Note \(index): and what about the garden, the cat and the weather.", collection: collection)
        }
        defer { store.documents.filter { $0.name.hasPrefix("followup-") }.forEach(store.removeDocument) }
        let agent = Agent(name: "Reader", systemPrompt: "Answer.", useKnowledgeBase: true, knowledgeCollections: [collection])

        let question = "How long is the warranty on the Nimbus boiler, and who does the repairs when it breaks down in winter?"
        let first = Conversation(messages: [ChatMessage(role: .user, content: question)])
        let answered = await generationService.prepare(first, agent: agent, backend: .ollama)
        XCTAssertTrue(try XCTUnwrap(answered).sources.contains { $0.documentName == "followup-boiler.txt" })

        let followUp = Conversation(messages: first.messages + [
            ChatMessage(role: .assistant, content: "Seven years; Halvorsen Heating."),
            ChatMessage(role: .user, content: "What about it?")
        ])
        let request = await generationService.prepare(followUp, agent: agent, backend: .ollama)
        let prepared = try XCTUnwrap(request)
        XCTAssertTrue(prepared.sources.contains { $0.documentName == "followup-boiler.txt" })
        XCTAssertTrue(try XCTUnwrap(prepared.messages.last).content.contains("seven year warranty"))
        XCTAssertLessThanOrEqual(prepared.sources.count, 4)
    }

    func testOnlyEarlierPicturesAreLeftOutForAModelThatCantSee() {
        let picture = Data([1, 2, 3])
        let messages = [
            ChatMessage(role: .user, content: "What's this?", imageData: picture),
            ChatMessage(role: .assistant, content: "A cat."),
            ChatMessage(role: .user, content: "And this?", imageData: picture)
        ]
        let sent = ChatGenerationService.withoutEarlierPictures(messages)
        XCTAssertNil(sent[0].imageData)
        XCTAssertTrue(sent[0].content.hasSuffix("What's this?"))
        XCTAssertTrue(sent[0].content.contains("picture"))
        XCTAssertEqual(sent[1].content, "A cat.")
        XCTAssertEqual(sent[2].imageData, picture)
    }

    func testToolsOfferedLeaveLessRoomForOldMessages() async throws {
        let text = String(repeating: "Some earlier words. ", count: 60)
        let conversation = Conversation(title: "Long", messages: (0..<6).map {
            ChatMessage(role: $0 % 2 == 0 ? .user : .assistant, content: text)
        } + [ChatMessage(role: .user, content: "And now?")])

        let plain = await generationService.prepare(conversation, agent: nil, backend: .appleFoundationModels)
        let withTools = await generationService.prepare(conversation, agent: nil, backend: .appleFoundationModels, toolTokens: 2000)
        XCTAssertEqual(try XCTUnwrap(withTools).messages.last?.content, "And now?")
        XCTAssertLessThan(try XCTUnwrap(withTools).messages.count, try XCTUnwrap(plain).messages.count)
        XCTAssertGreaterThan(try XCTUnwrap(withTools).excludedCount, 0, "so they're summarized instead")
    }

    func testToolCallsWithNoToolBackendAreAnsweredAsErrors() async {
        let calls = [
            AIToolCall(id: "1", name: "search", arguments: "{}"),
            AIToolCall(id: "2", name: "read", arguments: "{}")
        ]
        let results = await aiManager.runToolCalls(calls)
        XCTAssertEqual(results.map(\.toolCallId), ["1", "2"], "every call gets its answer, or the server refuses the next turn")
        XCTAssertTrue(results.allSatisfy(\.isError))
    }

    func testAStandInAssistantYieldsToAnAgentAndIsQuiet() async {
        var announced = 0
        generationService.onAnswerFinished = { _, _ in announced += 1 }

        let plain = makeConversation()
        generationService.start(conversationID: plain.id, assistant: QuickActionPanel.assistant, quietly: true)
        await waitForFinish(plain.id)
        XCTAssertTrue(mock.streamCalls.last?.systemPrompt?.contains("quick menu bar assistant") ?? false)
        XCTAssertEqual(announced, 0)
        XCTAssertFalse(generationService.hasUnseenReply(plain.id))

        // A chat continued in the quick panel is answered by its own agent.
        let agent = Agent(name: "TestCoder", emoji: "🧪", systemPrompt: "You are TestCoder.")
        dataStore.saveAgent(agent)
        let withAgent = makeConversation(agentID: agent.id)
        generationService.start(conversationID: withAgent.id, assistant: QuickActionPanel.assistant, quietly: true)
        await waitForFinish(withAgent.id)
        let prompt = mock.streamCalls.last?.systemPrompt ?? ""
        XCTAssertTrue(prompt.contains("You are TestCoder."))
        XCTAssertFalse(prompt.contains("quick menu bar assistant"))

        // Asked again from the main window, the next answer is announced.
        var stored = storedConversation(plain.id)!
        stored.messages.append(ChatMessage(role: .user, content: "And now?"))
        dataStore.saveConversation(stored)
        generationService.start(conversationID: plain.id)
        await waitForFinish(plain.id)
        XCTAssertEqual(announced, 1)
        XCTAssertTrue(generationService.hasUnseenReply(plain.id))
    }

    func testTheQuickPanelShowsTheLastReplyOrTheOpenQuestion() {
        var chat = Conversation(messages: [ChatMessage(role: .user, content: "Hi")])
        XCTAssertEqual(QuickActionPanel.lastReply(in: chat), "You: Hi\n\n(No answer yet)")
        chat.messages.append(ChatMessage(role: .assistant, content: "Hello"))
        XCTAssertEqual(QuickActionPanel.lastReply(in: chat), "Hello")
        chat.messages.append(ChatMessage(role: .assistant, content: "<think>Hm.</think>Hi again"))
        XCTAssertEqual(QuickActionPanel.lastReply(in: chat), "Hi again")
        XCTAssertEqual(QuickActionPanel.lastReply(in: Conversation()), "")
    }

    func testAutoRouteSelectsAgentFromModelReply() async {
        let researcher = Agent(name: "Researcher", emoji: "🔎", tagline: "Digs deep", systemPrompt: "Research.")
        let coder = Agent(name: "Coder", emoji: "💻", tagline: "Writes code", systemPrompt: "Code.")
        dataStore.saveAgent(researcher)
        dataStore.saveAgent(coder)
        mock.generateOnceReply = "Coder"
        mock.chunks = ["routed answer"]

        let conversation = makeConversation(question: "Write me a sort function", autoRoute: true)
        generationService.start(conversationID: conversation.id)
        await waitForFinish(conversation.id)

        XCTAssertEqual(mock.onceCalls.count, 1, "auto-route should classify exactly once per message")
        XCTAssertTrue(mock.onceCalls.first?.contains("Pick the single best specialist") ?? false)

        let last = storedConversation(conversation.id)?.messages.last
        XCTAssertEqual(last?.agentName, "Coder")
        XCTAssertTrue(mock.streamCalls.first?.systemPrompt?.contains("Code.") ?? false,
                      "the routed agent's instructions should drive the answer")
    }

    func testStopAllStopsEveryConversation() async {
        mock.chunks = Array(repeating: "chunk ", count: 100)
        mock.chunkDelayNanos = 20_000_000

        let first = makeConversation(question: "one")
        let second = makeConversation(question: "two")
        generationService.start(conversationID: first.id)
        generationService.start(conversationID: second.id)
        XCTAssertEqual(generationService.activeGenerationCount, 2)

        await waitForFirstText(first.id)
        await waitForFirstText(second.id)
        generationService.stopAll()

        XCTAssertEqual(generationService.activeGenerationCount, 0)
        XCTAssertFalse(generationService.isStreaming(first.id))
        XCTAssertFalse(generationService.isStreaming(second.id))
        XCTAssertTrue(storedConversation(first.id)?.messages.last?.content.contains("[Generation stopped]") ?? false)
        XCTAssertTrue(storedConversation(second.id)?.messages.last?.content.contains("[Generation stopped]") ?? false)
    }

    func testAgentWithToolsDisabledSendsNoTools() async {
        let agent = Agent(name: "NoTools", systemPrompt: "Plain.", allowTools: false)
        dataStore.saveAgent(agent)

        let conversation = makeConversation(agentID: agent.id)
        generationService.start(conversationID: conversation.id)
        await waitForFinish(conversation.id)

        XCTAssertNil(mock.streamCalls.first?.toolNames ?? nil)
    }

    // MARK: Tool loop

    private func tool(_ name: String) -> AITool {
        AITool(id: name, name: name, description: "", inputSchema: AnyCodable([String: String]()))
    }

    func testToolLoopFeedsResultsBackAndProducesFinalAnswer() async throws {
        // Round 1 asks for a tool; round 2 answers. The loop must run the tool,
        // feed its result back, and let the model produce the final answer.
        mock.scriptedRounds = [
            [.text("Let me check."), .toolCalls([AIToolCall(id: "call_1", name: "get_time", arguments: "{}")])],
            [.text("It is noon.")]
        ]

        var delivered = ""
        let outcome = try await aiManager.streamChatWithTools(
            service: mock,
            messages: [ChatMessage(role: .user, content: "what time is it?")],
            systemPrompt: "sys",
            modelOverride: nil,
            parameters: .default,
            tools: [tool("get_time")],
            onDelta: { delivered += $0 }
        )

        XCTAssertTrue(outcome.text.contains("Let me check."))
        XCTAssertTrue(outcome.text.contains("It is noon."), "the follow-up answer must appear")
        // The persisted answer stays clean — the marker belongs to the live
        // stream and the transcript, not to the saved message text.
        XCTAssertFalse(outcome.text.contains("🔧"), "tool markers must not leak into the persisted answer")
        XCTAssertTrue(outcome.displayText.contains("get_time"), "the live stream marks what ran")
        XCTAssertEqual(delivered, outcome.displayText, "onDelta must mirror the display text exactly")

        XCTAssertEqual(mock.streamCalls.count, 2, "the model should be re-invoked after the tool ran")
        // The second round must carry the assistant tool-call turn and the
        // tool result back to the model.
        XCTAssertTrue(mock.streamCalls.last?.messageRoles.contains("assistant") ?? false)
        XCTAssertTrue(mock.streamCalls.last?.messageRoles.contains("tool") ?? false)
    }

    func testAToolThatWasOnlyNamedIsGivenWhenAskedFor() async throws {
        let long = String(repeating: "Works on files of every kind. ", count: 12)
        let tools = (0..<60).map { AITool(id: "t\($0)", name: "files__tool_\($0)", description: long, inputSchema: AnyCodable([String: String]())) }
        mock.scriptedRounds = [
            [.toolCalls([AIToolCall(id: "a", name: "more_tools", arguments: #"{"names":["files__tool_59"]}"#)])],
            [.toolCalls([AIToolCall(id: "b", name: "files__tool_59", arguments: "{}")])],
            [.text("Done.")]
        ]
        var parameters = AIParameters.default
        parameters.contextLength = 4_096
        let outcome = try await aiManager.streamChatWithTools(
            service: mock, messages: [ChatMessage(role: .user, content: "go")], systemPrompt: "s", modelOverride: nil,
            parameters: parameters, tools: tools, serverWindow: 4_096, onDelta: { _ in }
        )
        let offered = mock.streamCalls.map { $0.toolNames ?? [] }
        XCTAssertFalse(offered[0].contains("files__tool_59"))
        XCTAssertTrue(offered[1].contains("files__tool_59"))
        XCTAssertEqual(outcome.toolRuns.map(\.name), ["files__tool_59"], "asking for it isn't a tool that ran")
        XCTAssertFalse(outcome.displayText.contains("more_tools"))
    }

    /// Seven seconds of someone reading the approval prompt showed as the
    /// tool's own time, and made the model look slow.
    func testAToolThatNeverRanHasNoTime() async throws {
        mock.scriptedRounds = [
            [.toolCalls([AIToolCall(id: "call_1", name: "get_time", arguments: "{}")])],
            [.text("It is noon.")]
        ]
        let outcome = try await aiManager.streamChatWithTools(
            service: mock,
            messages: [ChatMessage(role: .user, content: "what time is it?")],
            systemPrompt: "sys",
            modelOverride: nil,
            parameters: .default,
            tools: [tool("get_time")],
            onDelta: { _ in }
        )
        XCTAssertEqual(outcome.toolRuns.count, 1)
        XCTAssertNil(outcome.toolRuns.first?.seconds)
        XCTAssertGreaterThanOrEqual(outcome.toolSeconds, 0)

        let clock = ToolClock()
        XCTAssertNil(clock.seconds)
        clock.start()
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(clock.seconds), 0)
    }

    func testToolLoopStopsAtRoundCap() async throws {
        // A model that always asks for a tool must not loop forever.
        mock.scriptedRounds = Array(
            repeating: [.toolCalls([AIToolCall(id: "c", name: "spin", arguments: "{}")])],
            count: 20
        )

        _ = try await aiManager.streamChatWithTools(
            service: mock,
            messages: [ChatMessage(role: .user, content: "go")],
            systemPrompt: "s",
            modelOverride: nil,
            parameters: .default,
            tools: [tool("spin")],
            maxToolRounds: 5,
            onDelta: { _ in }
        )

        // 5 tool rounds, a 6th stream call whose calls are refused by the
        // cap, then one closing call with no tools offered.
        XCTAssertEqual(mock.streamCalls.count, 7)
        XCTAssertNil(mock.streamCalls.last?.toolNames ?? nil, "the closing round must offer no tools")
        XCTAssertTrue(mock.streamCalls.last?.messageRoles.last == "tool",
                      "the refused calls must still get a tool result")
    }

    func testToolLoopAnswersInWordsAfterHittingTheCap() async throws {
        // A model that keeps asking for tools used to leave an empty answer
        // when the cap cut it off. The closing round must produce the text.
        mock.scriptedRounds = [
            [.toolCalls([AIToolCall(id: "a", name: "spin", arguments: "{}")])],
            [.toolCalls([AIToolCall(id: "b", name: "spin", arguments: "{}")])],
            [.text("Here's what I have so far.")]
        ]

        let outcome = try await aiManager.streamChatWithTools(
            service: mock,
            messages: [ChatMessage(role: .user, content: "go")],
            systemPrompt: "s",
            modelOverride: nil,
            parameters: .default,
            tools: [tool("spin")],
            maxToolRounds: 1,
            onDelta: { _ in }
        )

        XCTAssertEqual(outcome.text, "Here's what I have so far.")
        XCTAssertEqual(mock.streamCalls.count, 3)
        XCTAssertEqual(outcome.toolRuns.count, 1, "only the call inside the cap actually runs")
    }

    /// Reading eight files, one at a time as small models do, was cut off
    /// after five.
    func testAJobOfManyStepsIsFinished() async throws {
        mock.scriptedRounds = (1...9).map {
            [.toolCalls([AIToolCall(id: "c\($0)", name: "read", arguments: "{\"file\":\($0)}")])]
        } + [[.text("All nine read.")]]
        let outcome = try await aiManager.streamChatWithTools(
            service: mock, messages: [ChatMessage(role: .user, content: "go")], systemPrompt: "s",
            modelOverride: nil, parameters: .default, tools: [tool("read")], onDelta: { _ in }
        )
        XCTAssertEqual(outcome.text, "All nine read.")
        XCTAssertEqual(outcome.toolRuns.count, 9)
        XCTAssertTrue(mock.streamCalls.first?.systemPrompt?.hasSuffix(ToolNaming.note) ?? false)
    }

    func testTheSameCallAThirdTimeIsNotRun() async throws {
        mock.scriptedRounds = Array(repeating: [.toolCalls([AIToolCall(id: "c", name: "read", arguments: "{}")])], count: 3)
            + [[.text("Enough.")]]
        let outcome = try await aiManager.streamChatWithTools(
            service: mock, messages: [ChatMessage(role: .user, content: "go")], systemPrompt: "s",
            modelOverride: nil, parameters: .default, tools: [tool("read")], onDelta: { _ in }
        )
        XCTAssertEqual(outcome.toolRuns.map { $0.result.hasPrefix("Not run again") }, [false, false, true])
    }

    func testAToolCalledByNearlyItsNameIsFound() {
        func name(_ asked: String, _ names: [String]) -> String {
            ToolNaming.corrected(AIToolCall(id: "1", name: asked, arguments: "{}"), among: names).name
        }
        XCTAssertEqual(name("readFile", ["read_file", "write_file"]), "read_file")
        XCTAssertEqual(name("functions.read_file", ["read_file", "write_file"]), "read_file")
        XCTAssertEqual(name("file", ["read_file", "write_file"]), "file", "that could be either")
        let unknown = AIToolCall(id: "1", name: "search", arguments: "{}")
        XCTAssertEqual(ToolNaming.refusal(of: unknown, times: 1, among: ["a", "b"]), "Error — there is no tool called “search”. The tools are: a, b.")
        XCTAssertNil(ToolNaming.refusal(of: unknown, times: 2, among: ["search"]))
    }

    func testNoToolsMeansSingleRound() async throws {
        // Even if the model emits a tool call, passing tools: nil means we
        // never loop — the text of that turn is the answer.
        mock.scriptedRounds = [
            [.text("Answer."), .toolCalls([AIToolCall(id: "x", name: "ghost", arguments: "{}")])]
        ]

        let outcome = try await aiManager.streamChatWithTools(
            service: mock,
            messages: [ChatMessage(role: .user, content: "hi")],
            systemPrompt: "s",
            modelOverride: nil,
            parameters: .default,
            tools: nil,
            onDelta: { _ in }
        )

        XCTAssertEqual(outcome.text, "Answer.")
        XCTAssertTrue(outcome.toolRuns.isEmpty)
        XCTAssertEqual(mock.streamCalls.count, 1)
    }

    func testToolRunsArePersistedOnTheAssistantMessage() async throws {
        // Without an MCP backend wired up the call fails — which is exactly the
        // case worth recording: the transcript must capture failures too, and
        // survive on the message rather than living only in the session log.
        mock.scriptedRounds = [
            [.toolCalls([AIToolCall(id: "call_1", name: "lookup", arguments: "{\"q\":\"swift\"}")])],
            [.text("Here's what I found.")]
        ]

        let outcome = try await aiManager.streamChatWithTools(
            service: mock,
            messages: [ChatMessage(role: .user, content: "look it up")],
            systemPrompt: "s",
            modelOverride: nil,
            parameters: .default,
            tools: [tool("lookup")],
            onDelta: { _ in }
        )

        XCTAssertEqual(outcome.toolRuns.count, 1)
        let run = try XCTUnwrap(outcome.toolRuns.first)
        XCTAssertEqual(run.name, "lookup")
        XCTAssertEqual(run.arguments, "{\"q\":\"swift\"}")
        XCTAssertFalse(run.result.isEmpty, "a run always records what came back")
        XCTAssertTrue(run.isError, "no MCP backend means the call couldn't run — recorded, not swallowed")
        // No backend means nothing was executed, so there's nothing to time.
        XCTAssertNil(run.seconds)

        // And the whole thing round-trips through the message's Codable form.
        var message = ChatMessage(role: .assistant, content: outcome.text)
        message.toolRuns = outcome.toolRuns
        let decoded = try JSONDecoder().decode(ChatMessage.self, from: JSONEncoder().encode(message))
        XCTAssertEqual(decoded.toolRuns?.first?.name, "lookup")
        XCTAssertEqual(decoded.toolRuns?.first?.arguments, "{\"q\":\"swift\"}")
    }

    // MARK: Agent tool resolution
    //
    // Every surface that runs an agent shares this, so agents' tool settings
    // can't be honoured in chat and ignored in pipelines or quick actions.

    func testToolsAreNilWhenNoBackendProvidesThem() {
        // No MCP service wired up in tests — nothing to offer.
        XCTAssertNil(aiManager.tools(for: nil))
    }

    func testAgentWithToolsDisabledResolvesToNil() {
        let agent = Agent(name: "NoTools", systemPrompt: "p", allowTools: false)
        XCTAssertNil(aiManager.tools(for: agent))
    }

    // MARK: Automation (App Intents / Shortcuts)

    func testAutomationReturnsTheAnswerText() async throws {
        mock.chunks = ["The answer ", "is 42."]

        let answer = try await generationService.generateForAutomation(prompt: "what is it?")

        XCTAssertEqual(answer, "The answer is 42.")
        // Kept by default, so an automated ask leaves a record like any other.
        XCTAssertTrue(dataStore.conversations.contains { $0.messages.last?.content == "The answer is 42." })
    }

    func testAutomationReturnsAnAnswerThatOpensWithAWarningSign() async throws {
        mock.chunks = ["⚠️ Back up first, ", "then update."]
        let answer = try await generationService.generateForAutomation(prompt: "how do I update?")
        XCTAssertEqual(answer, "⚠️ Back up first, then update.")
    }

    func testAutomationCanRunWithoutTouchingHistory() async throws {
        mock.chunks = ["Quiet answer."]
        let before = dataStore.conversations.count

        let answer = try await generationService.generateForAutomation(
            prompt: "ask quietly",
            keepInHistory: false
        )

        XCTAssertEqual(answer, "Quiet answer.")
        XCTAssertEqual(dataStore.conversations.count, before,
                       "a Shortcut running on a loop shouldn't fill the sidebar")
    }

    func testAutomationCanAskInAnExistingChat() async throws {
        let earlier = Conversation(title: "Trip", messages: [
            ChatMessage(role: .user, content: "Plan Kyoto"),
            ChatMessage(role: .assistant, content: "Day one: temples.")
        ])
        dataStore.saveConversation(earlier)
        mock.chunks = ["Day two: markets."]

        let answer = try await generationService.generateForAutomation(
            prompt: "And day two?", keepInHistory: false, continuing: earlier.id
        )

        XCTAssertEqual(answer, "Day two: markets.")
        let chat = try XCTUnwrap(dataStore.conversations.first { $0.id == earlier.id },
                                 "a chat asked in is kept, whatever keepInHistory says")
        XCTAssertEqual(chat.messages.map(\.content), ["Plan Kyoto", "Day one: temples.", "And day two?", "Day two: markets."])
        XCTAssertTrue(mock.streamCalls.contains { $0.messageContents.contains("Day one: temples.") },
                      "the model is sent what came before")
    }

    func testAutomationCanAskInAProject() async throws {
        let agent = Agent(name: "Editor", emoji: "✏️", systemPrompt: "You edit prose.")
        dataStore.saveAgent(agent)
        let project = Project(name: "Book", agentID: agent.id, systemPrompt: "The book is set in Kyoto.")
        dataStore.saveProject(project)
        mock.chunks = ["In autumn."]
        _ = try await generationService.generateForAutomation(prompt: "When is chapter two?", projectID: project.id)
        XCTAssertEqual(dataStore.conversations.first { $0.messages.last?.content == "In autumn." }?.projectID, project.id)
        let sent = try XCTUnwrap(mock.streamCalls.first?.systemPrompt)
        XCTAssertTrue(sent.contains("set in Kyoto"))
        XCTAssertTrue(sent.contains("You edit prose."))
    }

    func testAutomationCanAskACustomTool() async throws {
        dataStore.saveCustomTool(CustomTool(name: "Cook", icon: "leaf", systemPrompt: "Suggest three dishes."))
        mock.chunks = ["Soup."]
        _ = try await generationService.generateForAutomation(prompt: "Leeks", toolID: "Cook")
        XCTAssertEqual(dataStore.conversationsForSelection(.customTool("Cook")).count, 1)
        XCTAssertTrue(try XCTUnwrap(mock.streamCalls.first?.systemPrompt).contains("Suggest three dishes."))
    }

    func testALinkAsksByTheNamesOfAgentsToolsAndProjects() {
        let agent = Agent(name: "Coder", emoji: "🤖", systemPrompt: "Code.")
        dataStore.saveAgent(agent)
        dataStore.saveCustomTool(CustomTool(name: "Cook", icon: "leaf", systemPrompt: "Suggest three dishes."))
        let project = Project(name: "Book")
        dataStore.saveProject(project)

        let cooked = dataStore.newChat(asking: "Leeks", tool: "cook")
        XCTAssertEqual(cooked.customToolID, "Cook")
        XCTAssertEqual(cooked.messages.map(\.content), ["Leeks"])
        let written = dataStore.newChat(asking: "Chapter two", agent: "CODER", project: " book ")
        XCTAssertEqual(written.projectID, project.id)
        XCTAssertEqual(written.agentID, agent.id)
        XCTAssertEqual(written.emoji, "🤖")
        let plain = dataStore.newChat(asking: "Hi", agent: "Nobody", tool: "Nothing", project: "")
        XCTAssertNil(plain.agentID)
        XCTAssertNil(plain.customToolID)
        XCTAssertNil(plain.projectID)
    }

    func testAskingInAChatThatsGoneFails() async {
        mock.chunks = ["unused"]
        do {
            _ = try await generationService.generateForAutomation(prompt: "hi", continuing: UUID())
            XCTFail("expected a throw")
        } catch {
            XCTAssertTrue(error is ChatGenerationService.AutomationError)
        }
    }

    func testAutomationUsesTheNamedAgent() async throws {
        let agent = Agent(name: "Editor", emoji: "✏️", systemPrompt: "You edit prose.")
        dataStore.saveAgent(agent)
        mock.chunks = ["Edited."]

        _ = try await generationService.generateForAutomation(prompt: "fix this", agentName: "editor")

        // Case-insensitive match, and the agent's persona actually drives it —
        // an automated ask gets the same treatment as a typed one.
        XCTAssertTrue(mock.streamCalls.first?.systemPrompt?.contains("You edit prose.") ?? false)
    }

    func testAutomationThrowsRatherThanReturningAnErrorBubble() async {
        // The pipeline reports failures as an assistant message, so without
        // this check a Shortcut would receive "⚠️ Server Error…" as its answer
        // and paste it into a note as though it were real output.
        mock.errorToThrow = AIServiceError.serverError("backend exploded")

        do {
            let answer = try await generationService.generateForAutomation(prompt: "hello")
            XCTFail("expected a throw, got: \(answer)")
        } catch {
            XCTAssertTrue(error is ChatGenerationService.AutomationError)
            // The backend's own reason has to reach the Shortcut. Every
            // failure used to come back as "No AI backend is connected",
            // which sent people restarting a server that was running fine.
            XCTAssertTrue(error.localizedDescription.contains("backend exploded"),
                          "got: \(error.localizedDescription)")
            XCTAssertFalse(error.localizedDescription.contains("No AI backend"))
        }
    }

    // MARK: Token usage

    func testBackendReportedUsageBeatsTheEstimator() async {
        // Ollama reports real counts on its final chunk. When it does, the
        // stats must use them (and eval_duration) instead of TokenEstimator.
        mock.scriptedRounds = [[
            .text("A short answer."),
            .usage(AIUsage(promptTokens: 40, completionTokens: 20, generationSeconds: 2.0))
        ]]

        let conversation = makeConversation()
        generationService.start(conversationID: conversation.id)
        await waitForFinish(conversation.id)

        let last = storedConversation(conversation.id)?.messages.last
        XCTAssertEqual(last?.promptTokens, 40)
        XCTAssertEqual(last?.completionTokens, 20)
        XCTAssertEqual(last?.tokensPerSecond ?? 0, 10.0, accuracy: 0.001,
                       "20 tokens over the backend's 2s of generation")
        XCTAssertTrue(last?.hasMeasuredTokens ?? false)
    }

    func testAnswerCutOffByTheLengthLimitIsMarked() async {
        mock.scriptedRounds = [[
            .text("The first half of"),
            .usage(AIUsage(completionTokens: 256, reachedLengthLimit: true))
        ]]
        let conversation = makeConversation()
        generationService.start(conversationID: conversation.id)
        await waitForFinish(conversation.id)

        let last = storedConversation(conversation.id)?.messages.last
        XCTAssertEqual(last?.content, "The first half of")
        XCTAssertEqual(last?.stoppedAtLengthLimit, true)
    }

    func testUsageIsSummedAcrossToolRounds() async throws {
        // Each tool round is its own backend call, so the answer's cost is
        // every round added together.
        mock.scriptedRounds = [
            [.text("Checking."),
             .toolCalls([AIToolCall(id: "c1", name: "peek", arguments: "{}")]),
             .usage(AIUsage(promptTokens: 10, completionTokens: 5, generationSeconds: 1.0))],
            [.text("Done."),
             .usage(AIUsage(promptTokens: 30, completionTokens: 15, generationSeconds: 2.0))]
        ]

        let outcome = try await aiManager.streamChatWithTools(
            service: mock,
            messages: [ChatMessage(role: .user, content: "go")],
            systemPrompt: "s",
            modelOverride: nil,
            parameters: .default,
            tools: [tool("peek")],
            onDelta: { _ in }
        )

        XCTAssertEqual(outcome.usage?.promptTokens, 40)
        XCTAssertEqual(outcome.usage?.completionTokens, 20)
        XCTAssertEqual(outcome.usage?.generationSeconds ?? 0, 3.0, accuracy: 0.001)
    }

    func testBackendWithoutUsageFallsBackToTheEstimator() async {
        // Apple Intelligence and several OpenAI-compatible servers report
        // nothing — the stats must still appear, just estimated.
        mock.chunks = ["Some answer text here."]

        let conversation = makeConversation()
        generationService.start(conversationID: conversation.id)
        await waitForFinish(conversation.id)

        let last = storedConversation(conversation.id)?.messages.last
        XCTAssertNil(last?.completionTokens)
        XCTAssertFalse(last?.hasMeasuredTokens ?? true)
    }

    func testMissingCountsAreNotTreatedAsZero() {
        // A backend reporting nothing must not drag a real total down to 0.
        XCTAssertNil(sum(nil as Int?, nil as Int?))
        XCTAssertEqual(sum(5, nil), 5)
        XCTAssertEqual(sum(nil, 7), 7)
        XCTAssertEqual(sum(5, 7), 12)
    }

    func testToolRunPrettyPrintsArgumentsAndToleratesGarbage() {
        let valid = ToolRun(name: "t", arguments: "{\"b\":2,\"a\":1}", result: "ok")
        XCTAssertTrue(valid.formattedArguments.contains("\n"), "valid JSON is pretty-printed")
        XCTAssertTrue(valid.formattedArguments.contains("\"a\""))

        // A model that emits malformed JSON still shows the user something.
        let broken = ToolRun(name: "t", arguments: "{not json", result: "ok")
        XCTAssertEqual(broken.formattedArguments, "{not json")
    }
}

// MARK: - Router unit tests

final class AgentRouterTests: XCTestCase {

    private let agents = [
        Agent(name: "Researcher", tagline: "Digs deep", systemPrompt: "r"),
        Agent(name: "Coder", tagline: "Writes code", systemPrompt: "c"),
        Agent(name: "Writer", tagline: "Polishes prose", systemPrompt: "w")
    ]

    func testExactMatch() {
        XCTAssertEqual(AgentRouter.match(reply: "Coder", agents: agents)?.name, "Coder")
    }

    func testCaseInsensitiveAndWhitespace() {
        XCTAssertEqual(AgentRouter.match(reply: "  cOdEr\n", agents: agents)?.name, "Coder")
    }

    func testThinkingModelPicksLastMentionedName() {
        // Reasoning models weigh several candidates before naming the final
        // choice at the end — the last mention wins.
        let reply = "<think>Maybe Researcher fits? But the ask is code, so Coder.</think>Coder"
        XCTAssertEqual(AgentRouter.match(reply: reply, agents: agents)?.name, "Coder")
    }

    func testThinkingWithoutAnAnswerPicksNobody() {
        // Cut off mid-thought: a name it was only considering isn't a choice.
        let reply = "<think>Researcher? Or maybe Writer"
        XCTAssertNil(AgentRouter.match(reply: reply, agents: agents))
    }

    func testANameInsideAnotherIsNotTheOneMeant() {
        let agents = self.agents + [Agent(name: "Copywriter", tagline: "Sells", systemPrompt: "c")]
        XCTAssertEqual(AgentRouter.match(reply: "The Copywriter.", agents: agents)?.name, "Copywriter")
        XCTAssertEqual(AgentRouter.match(reply: "Writer, not a decoder", agents: agents)?.name, "Writer")
    }

    func testNoMatchReturnsNil() {
        XCTAssertNil(AgentRouter.match(reply: "Astronaut", agents: agents))
        XCTAssertNil(AgentRouter.match(reply: "", agents: agents))
    }

    func testRoutingPromptListsEveryAgent() {
        let prompt = AgentRouter.routingPrompt(question: "help me", agents: agents)
        for agent in agents {
            XCTAssertTrue(prompt.contains(agent.name))
        }
        XCTAssertTrue(prompt.contains("help me"))
        let coder = Agent(name: "Coder", tagline: "Code first.", systemPrompt: "You are an engineer. Be brief.")
        XCTAssertTrue(AgentRouter.routingPrompt(question: "?", agents: [coder]).contains("- Coder: Code first. You are an engineer\n"))
    }
}

// MARK: - Think-block stripping

final class ThinkBlockStrippingTests: XCTestCase {

    func testPlainTextPassesThrough() {
        XCTAssertEqual("Just an answer.".strippingThinkBlocks, "Just an answer.")
    }

    func testEmptyThinkBlockIsRemoved() {
        // The exact shape qwen3 emits when it skips reasoning — this hidden
        // prefix was what inflated every fresh chat's token count.
        XCTAssertEqual("<think>\n\n</think>\n\nHello!".strippingThinkBlocks, "Hello!")
    }

    func testThinkBlockWithContentIsRemoved() {
        XCTAssertEqual("<think>step 1, step 2</think>The result is 42.".strippingThinkBlocks,
                       "The result is 42.")
    }

    func testMultipleThinkBlocksAreRemoved() {
        XCTAssertEqual("<think>a</think>First.<think>b</think> Second.".strippingThinkBlocks,
                       "First. Second.")
    }

    func testUnterminatedThinkBlockDropsTail() {
        XCTAssertEqual("Answer so far <think>half a thought".strippingThinkBlocks,
                       "Answer so far")
    }
}

// MARK: - Backend usage decoding

final class BackendUsageDecodingTests: XCTestCase {

    func testThroughputPrefersWhatTheBackendMeasured() throws {
        // Count over the backend's own generation time beats wall-clock.
        let measured = AIUsage(completionTokens: 100, generationSeconds: 2)
        XCTAssertEqual(ChatGenerationService.tokensPerSecond(usage: measured, wallSeconds: 10, displayText: ""), 50)
        // Count without a generation time: over wall-clock.
        let counted = AIUsage(completionTokens: 100)
        XCTAssertEqual(ChatGenerationService.tokensPerSecond(usage: counted, wallSeconds: 4, displayText: ""), 25)
        // Nothing reported: an estimate from the text.
        let estimated = try XCTUnwrap(
            ChatGenerationService.tokensPerSecond(usage: nil, wallSeconds: 1, displayText: "one two three four")
        )
        XCTAssertGreaterThan(estimated, 0)
        // Too quick to time, unless the backend timed it.
        XCTAssertNil(ChatGenerationService.tokensPerSecond(usage: counted, wallSeconds: 0.1, displayText: "x"))
        XCTAssertEqual(ChatGenerationService.tokensPerSecond(usage: measured, wallSeconds: 0.1, displayText: ""), 50)
    }

    func testOllamaFinalChunkYieldsRealCounts() throws {
        // The shape Ollama actually sends on its last chunk. These fields were
        // previously dropped, so every tok/s figure came from a heuristic.
        let json = #"{"message":{"content":""},"done":true,"prompt_eval_count":26,"eval_count":298,"eval_duration":4883583000}"#
        let chunk = try JSONDecoder().decode(OllamaChatChunk.self, from: json.data(using: .utf8)!)

        let usage = try XCTUnwrap(chunk.usage)
        XCTAssertEqual(usage.promptTokens, 26)
        XCTAssertEqual(usage.completionTokens, 298)
        // eval_duration is nanoseconds — ~4.88s.
        XCTAssertEqual(usage.generationSeconds ?? 0, 4.883583, accuracy: 0.0001)
    }

    func testOllamaLengthStopIsReported() throws {
        let json = #"{"message":{"content":""},"done":true,"done_reason":"length","eval_count":512}"#
        let chunk = try JSONDecoder().decode(OllamaChatChunk.self, from: json.data(using: .utf8)!)
        XCTAssertEqual(chunk.usage?.reachedLengthLimit, true)

        let finished = #"{"message":{"content":""},"done":true,"done_reason":"stop","eval_count":12}"#
        let normal = try JSONDecoder().decode(OllamaChatChunk.self, from: finished.data(using: .utf8)!)
        XCTAssertEqual(normal.usage?.reachedLengthLimit, false)
    }

    func testOllamaMidStreamChunkReportsNoUsage() throws {
        let json = #"{"message":{"content":"hi"},"done":false}"#
        let chunk = try JSONDecoder().decode(OllamaChatChunk.self, from: json.data(using: .utf8)!)
        XCTAssertNil(chunk.usage, "only the final chunk carries counts")
    }

    func testOpenAIUsageOnlyChunkDecodesWithoutChoices() throws {
        // A usage-only final chunk may omit `choices` entirely; decoding must
        // survive it or the token counts are lost.
        let json = #"{"id":"x","usage":{"prompt_tokens":11,"completion_tokens":22}}"#
        let chunk = try JSONDecoder().decode(OpenAIStreamChunk.self, from: json.data(using: .utf8)!)

        let usage = try XCTUnwrap(chunk.usage?.asUsage)
        XCTAssertEqual(usage.promptTokens, 11)
        XCTAssertEqual(usage.completionTokens, 22)
    }
}

// MARK: - OpenAI streaming tool-call reassembly

final class OpenAIToolCallAssemblerTests: XCTestCase {

    /// Decodes one SSE chunk's `delta.tool_calls` the way the stream loop does.
    private func fragments(_ json: String) -> [OpenAIStreamChunk.OpenAIToolCall] {
        let data = json.data(using: .utf8)!
        let chunk = try! JSONDecoder().decode(OpenAIStreamChunk.self, from: data)
        return chunk.choices?.first?.delta?.toolCalls ?? []
    }

    func testReassemblesFragmentedNameAndArguments() {
        // The real failure mode: name only in the first fragment, arguments
        // dribbled across several. The old code yielded each fragment as a
        // finished call (empty names, truncated JSON).
        var assembler = OpenAIToolCallAssembler()
        assembler.ingest(fragments(#"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_1","function":{"name":"get_weather","arguments":""}}]}}]}"#))
        assembler.ingest(fragments(#"{"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"{\"loc"}}]}}]}"#))
        assembler.ingest(fragments(#"{"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"ation\":\"NYC\"}"}}]}}]}"#))

        let calls = assembler.assembled()
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(calls.first?.id, "call_1")
        XCTAssertEqual(calls.first?.name, "get_weather")
        XCTAssertEqual(calls.first?.arguments, "{\"location\":\"NYC\"}")
    }

    func testParallelToolCallsKeyedByIndex() {
        var assembler = OpenAIToolCallAssembler()
        assembler.ingest(fragments(#"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"a","function":{"name":"first","arguments":"{}"}},{"index":1,"id":"b","function":{"name":"second","arguments":"{}"}}]}}]}"#))

        let calls = assembler.assembled()
        XCTAssertEqual(calls.map(\.name), ["first", "second"])
        XCTAssertEqual(calls.map(\.id), ["a", "b"])
    }

    func testNamelessFragmentsAreDropped() {
        var assembler = OpenAIToolCallAssembler()
        assembler.ingest(fragments(#"{"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"{}"}}]}}]}"#))
        XCTAssertTrue(assembler.assembled().isEmpty, "a fragment that never carried a name isn't a usable call")
    }

    func testBlankFieldsOnLaterFragmentsDoNotWipeTheCall() {
        var assembler = OpenAIToolCallAssembler()
        assembler.ingest(fragments(#"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"a","function":{"name":"look","arguments":""}}]}}]}"#))
        assembler.ingest(fragments(#"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"","function":{"name":"","arguments":"{\"q\":1}"}}]}}]}"#))
        XCTAssertEqual(assembler.assembled().map(\.id), ["a"])
        XCTAssertEqual(assembler.assembled().map(\.name), ["look"])
        XCTAssertEqual(assembler.assembled().map(\.arguments), [#"{"q":1}"#])
    }

    func testCallsThatShareAnIndexAreKeptApart() {
        var assembler = OpenAIToolCallAssembler()
        assembler.ingest(fragments(#"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"a","function":{"name":"first","arguments":"{}"}}]}}]}"#))
        assembler.ingest(fragments(#"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"b","function":{"name":"second","arguments":"{\"n\":"}}]}}]}"#))
        assembler.ingest(fragments(#"{"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"2}"}}]}}]}"#))
        XCTAssertEqual(assembler.assembled().map(\.name), ["first", "second"])
        XCTAssertEqual(assembler.assembled().map(\.arguments), ["{}", #"{"n":2}"#])
    }

    func testUnreadableArgumentsAreToldFromNone() {
        XCTAssertEqual(AIServiceManager.toolArguments(from: "")?.isEmpty, true)
        XCTAssertEqual(AIServiceManager.toolArguments(from: "null")?.isEmpty, true)
        XCTAssertEqual(AIServiceManager.toolArguments(from: #"{"q":"swift"}"#)?["q"] as? String, "swift")
        XCTAssertEqual(AIServiceManager.toolArguments(from: #""{\"q\":\"swift\"}""#)?["q"] as? String, "swift")
        XCTAssertNil(AIServiceManager.toolArguments(from: #"{"q":"swi"#))
        XCTAssertNil(AIServiceManager.toolArguments(from: "[1]"))
    }

    func testEmptyArgumentsDefaultToJSONObject() {
        var assembler = OpenAIToolCallAssembler()
        assembler.ingest(fragments(#"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c","function":{"name":"noargs"}}]}}]}"#))
        XCTAssertEqual(assembler.assembled().first?.arguments, "{}")
    }
}

// MARK: - Empty answers, failed re-rolls, automation errors

extension ChatGenerationServiceTests {

    func testEmptyAnswerLeavesAVisibleNotice() async {
        mock.chunks = []

        let conversation = makeConversation()
        generationService.start(conversationID: conversation.id)
        await waitForFinish(conversation.id)

        let stored = storedConversation(conversation.id)
        XCTAssertEqual(stored?.messages.count, 2, "an empty answer must not leave the question hanging")
        XCTAssertTrue(stored?.messages.last?.content.hasPrefix("⚠️") ?? false)
    }

    func testReasoningWithoutAnAnswerKeepsTheReasoning() async {
        mock.chunks = ["<think>", "weighing it up", "</think>"]

        let conversation = makeConversation()
        generationService.start(conversationID: conversation.id)
        await waitForFinish(conversation.id)

        let last = storedConversation(conversation.id)?.messages.last
        XCTAssertTrue(last?.content.hasPrefix("⚠️") ?? false)
        XCTAssertEqual(last?.reasoning, "weighing it up")
    }

    func testAFailedReRollKeepsTheEarlierAnswers() async {
        mock.errorToThrow = AIServiceError.serverError("boom")

        let conversation = makeConversation()
        generationService.start(conversationID: conversation.id, carryVariants: [AnswerVersion(content: "old answer")])
        await waitForFinish(conversation.id)

        let last = storedConversation(conversation.id)?.messages.last
        XCTAssertEqual(last?.variants?.first, "old answer", "the answer being re-rolled must survive the failure")
        XCTAssertEqual(last?.variants?.count, 2)
        XCTAssertEqual(last?.activeVariantIndex, 1)
        XCTAssertTrue(last?.content.contains("boom") ?? false, "the failure is what's shown")
    }

    func testStoppingAReRollBeforeItWritesRestoresTheEarlierAnswers() async {
        mock.chunks = Array(repeating: "late ", count: 50)
        mock.chunkDelayNanos = 200_000_000

        let conversation = makeConversation()
        generationService.start(conversationID: conversation.id, carryVariants: [AnswerVersion(content: "first"), AnswerVersion(content: "second")])
        generationService.stop(conversationID: conversation.id)

        let last = storedConversation(conversation.id)?.messages.last
        XCTAssertEqual(last?.role, .assistant)
        XCTAssertEqual(last?.content, "second")
        XCTAssertEqual(last?.variants, ["first", "second"])
        XCTAssertEqual(last?.activeVariantIndex, 1)

        // The cancelled run must not add anything after the restore.
        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(storedConversation(conversation.id)?.messages.count, 2)

        // The one that was showing, and not always the newest.
        let other = makeConversation()
        generationService.start(conversationID: other.id, carryVariants: [AnswerVersion(content: "first"), AnswerVersion(content: "second")], showing: 0)
        generationService.stop(conversationID: other.id)
        XCTAssertEqual(storedConversation(other.id)?.messages.last?.content, "first")
        XCTAssertEqual(storedConversation(other.id)?.messages.last?.variants, ["first", "second"])
    }

    func testABookmarkStaysWhenTheAnswerIsWrittenAgain() async {
        func isBookmarked(_ chat: Conversation) -> Bool? { storedConversation(chat.id)?.messages.last?.isBookmarked }
        let earlier = [AnswerVersion(content: "old answer")]

        let answered = makeConversation()
        generationService.start(conversationID: answered.id, carryVariants: earlier, isBookmarked: true)
        await waitForFinish(answered.id)
        XCTAssertEqual(isBookmarked(answered), true)

        let stopped = makeConversation()
        generationService.start(conversationID: stopped.id, carryVariants: earlier, isBookmarked: true)
        generationService.stop(conversationID: stopped.id)
        XCTAssertEqual(isBookmarked(stopped), true)

        mock.errorToThrow = AIServiceError.serverError("boom")
        let failed = makeConversation()
        generationService.start(conversationID: failed.id, carryVariants: earlier, isBookmarked: true)
        await waitForFinish(failed.id)
        XCTAssertEqual(isBookmarked(failed), true)

        // Not the next answer's.
        mock.errorToThrow = nil
        generationService.start(conversationID: answered.id)
        await waitForFinish(answered.id)
        XCTAssertNil(isBookmarked(answered))
    }

    func testStoppingAFreshAnswerBeforeItWritesAddsNothing() async {
        mock.chunks = Array(repeating: "late ", count: 50)
        mock.chunkDelayNanos = 200_000_000

        let conversation = makeConversation()
        generationService.start(conversationID: conversation.id)
        generationService.stop(conversationID: conversation.id)

        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(storedConversation(conversation.id)?.messages.count, 1)
    }

    func testARestartedGenerationCanStillBeStopped() async {
        // Stop, then start again at once (what regenerate does mid-stream).
        // The first run finishing its unwind used to clear the second run's
        // task handle, so the second could no longer be cancelled and went on
        // to append a full answer after its own "stopped" partial.
        mock.chunks = Array(repeating: "chunk ", count: 40)
        mock.chunkDelayNanos = 20_000_000

        let conversation = makeConversation()
        generationService.start(conversationID: conversation.id)
        await waitForFirstText(conversation.id)
        generationService.stop(conversationID: conversation.id)

        generationService.start(conversationID: conversation.id)
        try? await Task.sleep(nanoseconds: 150_000_000)
        await waitForFirstText(conversation.id)
        generationService.stop(conversationID: conversation.id)
        let countAfterStop = storedConversation(conversation.id)?.messages.count

        // Longer than the whole scripted answer takes to stream.
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        XCTAssertEqual(storedConversation(conversation.id)?.messages.count, countAfterStop)
        XCTAssertFalse(generationService.isStreaming(conversation.id))
    }

    func testWaitUntilFinishedReturnsAfterTheAnswerIsSaved() async {
        mock.chunks = Array(repeating: "word ", count: 10)
        mock.chunkDelayNanos = 20_000_000

        let conversation = makeConversation()
        generationService.start(conversationID: conversation.id)
        await generationService.waitUntilFinished(conversation.id)

        XCTAssertFalse(generationService.isStreaming(conversation.id))
        XCTAssertEqual(storedConversation(conversation.id)?.messages.last?.role, .assistant)
    }

    func testWaitUntilFinishedReturnsAtOnceWhenIdle() async {
        await generationService.waitUntilFinished(UUID())
    }

    func testAutomationReportsTheActualFailure() async {
        mock.errorToThrow = AIServiceError.serverError("model crashed")
        do {
            _ = try await generationService.generateForAutomation(prompt: "hi", keepInHistory: false)
            XCTFail("expected an error")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("model crashed"), error.localizedDescription)
            XCTAssertFalse(error.localizedDescription.contains("💡"))
        }
    }

    func testAutomationRejectsAnUnknownAgentName() async {
        let before = dataStore.conversations.count
        do {
            _ = try await generationService.generateForAutomation(prompt: "hi", agentName: "Nobody By This Name")
            XCTFail("a misspelt agent must not silently fall back to the default assistant")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Nobody By This Name"), error.localizedDescription)
        }
        XCTAssertEqual(dataStore.conversations.count, before, "nothing should be saved for a rejected ask")
    }

    /// A chat asking about a file that takes several parts to read.
    private func makeLongReading() async throws -> Conversation {
        let file = ComposerAttachment(name: "report.txt", fullText: String(repeating: "The ferry runs again. ", count: 6000))
        var question = ChatMessage(role: .user, content: ComposerAttachment.message(text: "Sum it up", attachments: [file]))
        question.wholeReading = WholeReading()
        let conversation = Conversation(title: "Test", messages: [question])
        dataStore.saveConversation(conversation)
        mock.onceDelayNanos = 200_000_000
        generationService.start(conversationID: conversation.id)
        for _ in 0..<250 where mock.onceCalls.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(mock.onceCalls.isEmpty, "it's being read")
        return conversation
    }

    func testDeletingTheQuestionWhileItsFileIsReadEndsTheAnswer() async throws {
        let conversation = try await makeLongReading()
        var changed = try XCTUnwrap(storedConversation(conversation.id))
        changed.messages = []
        dataStore.saveConversation(changed)
        await waitForFinish(conversation.id, timeout: 20)
        XCTAssertFalse(generationService.isStreaming(conversation.id))
        XCTAssertEqual(storedConversation(conversation.id)?.messages.count, 0)
    }

    func testAChatRenamedWhileItsFileIsReadKeepsTheNameWhenThatFails() async throws {
        mock.onceError = AIServiceError.serverError("boom")
        let conversation = try await makeLongReading()
        var changed = try XCTUnwrap(storedConversation(conversation.id))
        changed.title = "Ferries"
        dataStore.saveConversation(changed)
        await waitForFinish(conversation.id)
        XCTAssertEqual(storedConversation(conversation.id)?.title, "Ferries")
        XCTAssertEqual(storedConversation(conversation.id)?.messages.last?.isFailureNotice, true)
    }

    func testDeletingAChatWhileItAnswersKeepsItDeleted() async throws {
        mock.chunks = ["one ", "two ", "three"]
        mock.chunkDelayNanos = 100_000_000
        let conversation = makeConversation()
        generationService.start(conversationID: conversation.id)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(generationService.isStreaming(conversation.id))

        dataStore.deleteConversation(conversation)
        XCTAssertFalse(generationService.isStreaming(conversation.id), "deleting stops the answer")

        // Long enough for the stream to have finished on its own.
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertNil(storedConversation(conversation.id), "a deleted chat mustn't come back when its answer ends")
    }

    func testCancelledAutomationStopsPromptly() async throws {
        // A shortcut the user stops cancels the ask; it must end now, not
        // spin until the model finishes on its own.
        mock.chunks = Array(repeating: "word ", count: 100)
        mock.chunkDelayNanos = 50_000_000 // about five seconds in all
        let before = dataStore.conversations.count
        let ask = Task { try await generationService.generateForAutomation(prompt: "hi", keepInHistory: false) }
        try await Task.sleep(for: .milliseconds(300))
        let cancelledAt = Date()
        ask.cancel()
        do {
            _ = try await ask.value
            XCTFail("a cancelled ask should throw")
        } catch is CancellationError {
        } catch {
            XCTFail("unexpected error: \(error)")
        }
        XCTAssertLessThan(Date().timeIntervalSince(cancelledAt), 2)
        XCTAssertEqual(dataStore.conversations.count, before, "a stopped ask kept out of history leaves nothing behind")
    }

    func testAutomationErrorFromANotice() {
        let error = ChatGenerationService.AutomationError.from(notice: "⚠️ Server Error: boom\n\n💡 Check the logs.")
        XCTAssertEqual(error.errorDescription, "Server Error: boom")
        XCTAssertEqual(ChatGenerationService.AutomationError.from(notice: "⚠️").errorDescription,
                       ChatGenerationService.AutomationError.empty.errorDescription)
    }
}
