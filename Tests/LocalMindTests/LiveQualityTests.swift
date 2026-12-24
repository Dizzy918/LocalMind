//
//  LiveQualityTests.swift
//  LocalMindTests
//
//  Every feature's own prompt and reader, run against the model that's
//  really there. A stand-in model always replies in the format asked for;
//  a real one is what shows whether it does. What it wrote, and how long
//  that took, is kept in a folder to be read by a person.
//
//      TEST_RUNNER_LOCALMIND_LIVE_QUALITY=/some/folder \
//      TEST_RUNNER_LOCALMIND_LIVE_MODEL=qwen/qwen4-35b-a3b \
//      TEST_RUNNER_CFFIXED_USER_HOME=/some/empty/home \
//      xcodebuild test -scheme LocalMind -destination 'platform=macOS' \
//        -parallel-testing-enabled NO -only-testing:LocalMindTests/LiveQualityTests
//

import XCTest
@testable import LocalMind

@MainActor
final class LiveQualityTests: XCTestCase {
    private var folder: URL!
    private var manager: AIServiceManager!
    private var store: DataStore!
    private var generation: ChatGenerationService!
    private var model = ""

    private func begin() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["LOCALMIND_LIVE_QUALITY"] else { throw XCTSkip("Set TEST_RUNNER_LOCALMIND_LIVE_QUALITY to a folder") }
        // Documents go to the knowledge base the app has.
        try XCTSkipUnless(environment["CFFIXED_USER_HOME"] != nil, "Set TEST_RUNNER_CFFIXED_USER_HOME, away from your own documents")
        folder = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let backend = try await LiveEnvironment.requireChatBackend()
        model = backend.model
        store = DataStore(baseDirectoryOverride: folder.appendingPathComponent("data-\(UUID().uuidString)"))
        manager = AIServiceManager()
        manager.setServiceForTesting(backend.service)
        manager.chooseContextLength(16_384)
        manager.aiParameters.thinksFirst = environment["LOCALMIND_THINKS"] == "1" ? nil : false
        _ = await (backend.service as? OpenAICompatibleService)?.nativeModelListing()
        generation = ChatGenerationService(dataStore: store, aiManager: manager)
        UserDefaults.standard.set(true, forKey: "useKnowledgeBase")
    }

    private func keep(_ name: String, _ text: String, since start: Date, first: Date? = nil) {
        let wait = first.map { String(format: "%.1f", $0.timeIntervalSince(start)) } ?? "-"
        let head = "[\(name)] \(model) first \(wait) s, all \(String(format: "%.1f", Date().timeIntervalSince(start))) s, \(text.count) characters\n"
        try? (head + "\n" + text + "\n").write(to: folder.appendingPathComponent(name + ".txt"), atomically: true, encoding: .utf8)
    }

    private func write(_ name: String, _ prompt: String, _ instructions: String, temperature: Double) async throws -> String {
        let start = Date()
        var first: Date?
        var reply = ""
        _ = try await manager.streamChatWithTools(
            service: try XCTUnwrap(manager.currentService), messages: [ChatMessage(role: .user, content: prompt)],
            systemPrompt: instructions, modelOverride: nil, parameters: manager.parameters(temperature: temperature), tools: nil,
            onDelta: { reply += $0; if first == nil { first = Date() } }
        )
        keep(name, reply, since: start, first: first)
        return reply
    }

    private static let article = """
    The Vitosha water project

    In 2019 the town of Dolna Banya lost 61% of the water it pumped before it reached a tap. The pipes, asbestos cement laid between 1964 and 1971, broke on average 214 times a year. Mayor Elena Petrova asked the engineer Ivan Stoev for a plan that cost less than 4 million leva.

    Stoev's team did not start by digging. They put 38 pressure sensors in manholes and listened for a winter. Most of the loss, it turned out, came from only 9 kilometres of the 71-kilometre network, where night pressure rose above 8 bar. Two pressure-reducing valves, at 46,000 leva each, brought it down to 4.5 bar. Breaks fell by half in the first year.

    Only then were pipes replaced: 11.4 kilometres of polyethylene, finished in October 2022. By 2023 losses were 24%. The project cost 3.7 million leva, of which 2.9 million came from the EU cohesion fund.

    Not everything worked. Six sensors were stolen, and residents of the upper quarter complained that showers on fourth floors became weak. A booster pump, added in March 2023, solved that at a cost of 31,000 leva a year in electricity.

    Stoev says the lesson is dull: measure first. "We had been replacing the wrong pipes for twenty years."
    """

    // MARK: Chat

    func testChatAndAFollowUp() async throws {
        try await begin()
        var log = ""
        let start = Date()
        let questions = [
            "Explain in two sentences why the sky is blue.",
            "And why is it red at sunset?",
            "What did I ask you first? Answer with my exact words only.",
        ]
        var id: UUID?
        for question in questions {
            let asked = Date()
            let answer = try await generation.generateForAutomation(prompt: question, continuing: id)
            id = id ?? store.conversations.first?.id
            log += "Q: \(question)\nA (\(String(format: "%.1f", Date().timeIntervalSince(asked))) s): \(answer)\n\n"
            XCTAssertFalse(answer.contains("<think>"))
        }
        keep("chat", log, since: start)
        XCTAssertTrue(log.components(separatedBy: "Q: What did I ask").last?.contains("sky is blue") == true)
    }

    func testAnswersFromADocument() async throws {
        try await begin()
        _ = await KnowledgeBaseStore.shared.addDocument(name: "Vitosha water.txt", text: Self.article)
        defer { KnowledgeBaseStore.shared.clear() }
        var log = ""
        let start = Date()
        for question in [
            "How much did the two valves cost together, and what did they do to the pressure?",
            "Кой ръководеше инженерния екип и колко струва проектът?",
            "Who was the contractor that laid the pipes?",
        ] {
            let answer = try await generation.generateForAutomation(prompt: question)
            log += "Q: \(question)\nA: \(answer)\n\n"
        }
        keep("documents", log, since: start)
        XCTAssertTrue(log.contains("92"), "46,000 twice")
        XCTAssertTrue(log.contains("3.7") || log.contains("3,7"))
    }

    func testSuggestsFollowUps() async throws {
        try await begin()
        let start = Date()
        let service = try XCTUnwrap(manager.currentService)
        let reply = try await service.generateOnce(
            prompt: FollowUpQuestions.prompt(question: "How were the water losses cut?", answer: String(Self.article.prefix(1_500))),
            systemPrompt: FollowUpQuestions.instructions, modelOverride: nil, parameters: manager.parameters(temperature: 0.7), tools: nil
        )
        keep("followups", reply + "\n\nread: \(FollowUpQuestions.read(reply))", since: start)
        XCTAssertEqual(FollowUpQuestions.read(reply).count, 3)
    }

    // MARK: Made things

    func testStudyCards() async throws {
        try await begin()
        let reply = try await write("study", StudyCards.prompt(topic: "Vitosha water", text: Self.article, count: 12), StudyCards.instructions, temperature: 0.4)
        let cards = StudyCards.read(reply)
        XCTAssertTrue((10...14).contains(cards.count), "\(cards.count) cards")
        var generator = SystemRandomNumberGenerator()
        XCTAssertFalse(QuizQuestion.quiz(of: cards, using: &generator).isEmpty)
    }

    func testSlides() async throws {
        try await begin()
        let reply = try await write("slides", SlideWriting.prompt(topic: "Vitosha water", text: Self.article, count: 8), SlideWriting.instructions, temperature: 0.5)
        let read = SlideWriting.read(reply)
        XCTAssertTrue((7...10).contains(read.slides.count), "\(read.slides.count) slides")
        XCTAssertTrue(read.slides.dropFirst().allSatisfy { !$0.points.isEmpty })
    }

    func testPodcast() async throws {
        try await begin()
        let reply = try await write("podcast", PodcastWriting.prompt(topic: "Vitosha water", text: Self.article, lines: 14), PodcastWriting.instructions, temperature: 0.7)
        let lines = PodcastWriting.read(reply)
        XCTAssertTrue((10...20).contains(lines.count), "\(lines.count) lines")
    }

    func testMindMap() async throws {
        try await begin()
        let reply = try await write("mindmap", MindMapWriting.prompt(topic: "Vitosha water", text: Self.article), MindMapWriting.instructions, temperature: 0.4)
        let count = MindMapWriting.read(reply, title: "Vitosha water")?.count ?? 0
        XCTAssertGreaterThan(count, 8)
    }

    func testReport() async throws {
        try await begin()
        _ = await KnowledgeBaseStore.shared.addDocument(name: "Vitosha water.txt", text: Self.article)
        defer { KnowledgeBaseStore.shared.clear() }
        var question = ChatMessage(role: .user, content: ReportWriting.question(about: "What Dolna Banya did about its water losses"))
        question.report = ReportRequest(sections: 3)
        let conversation = Conversation(title: "Report", messages: [question])
        store.saveConversation(conversation)
        let start = Date()
        generation.start(conversationID: conversation.id, quietly: true)
        await generation.waitUntilFinished(conversation.id)
        let answer = store.conversations.first { $0.id == conversation.id }?.messages.last?.content ?? ""
        keep("report", answer, since: start)
        XCTAssertEqual(answer.components(separatedBy: "\n## ").count - 1, 3)
        XCTAssertTrue(answer.contains("[1]"), "it says where it's from")
    }

    // MARK: Translation, Tables, Reader

    func testTranslation() async throws {
        try await begin()
        for (code, sample) in [("bg", String(Self.article.prefix(900))), ("en", "Кметът не пожела да коментира. „Ще видим догодина“, каза той и затвори вратата.")] {
            let reply = try await write("translation-\(code)", Translating.prompt(part: sample, into: code, after: ""), Translating.instructions(tone: .asIs), temperature: 0.2)
            let read = Translating.read(reply)
            XCTAssertFalse(read.isEmpty)
            if code == "bg" { XCTAssertTrue(read.contains("61"), "numbers stay") }
        }
    }

    func testTables() async throws {
        try await begin()
        let table = DataTable.example()
        let service = try XCTUnwrap(manager.currentService)
        var log = "columns: \(table.columns.map(\.name))\n\n"
        let start = Date()
        var unread = 0
        for question in ["What did I spend on groceries each month?", "What was the most expensive thing I bought?", "How many payments were there in May?", "Колко съм похарчил общо?"] {
            let reply = try await service.generateOnce(
                prompt: DataQuestion.prompt(question, about: table), systemPrompt: DataQuestion.instructions,
                modelOverride: nil, parameters: manager.parameters(temperature: 0), tools: nil
            )
            let query = DataQuestion.read(reply, for: table)
            if query == nil { unread += 1 }
            let answer = query.map(table.answer)
            log += "Q: \(question)\n\(reply)\n-> \(String(describing: query))\n-> value \(String(describing: answer?.value)), groups \(answer?.groups.map { "\($0.name)=\($0.value)" } ?? []), rows \(answer?.rows.count ?? 0)\n\n"
        }
        keep("tables", log, since: start)
        XCTAssertEqual(unread, 0)
    }

    func testReader() async throws {
        try await begin()
        let passage = "Two pressure-reducing valves, at 46,000 leva each, brought it down to 4.5 bar."
        let explained = try await write("reader-explain", BookQuestion.explain(passage, in: Self.article, of: "The Vitosha water project"), BookQuestion.instructions, temperature: 0.3)
        XCTAssertLessThan(explained.count, 1_500)
        let soFar = String(Self.article.prefix(900))
        _ = try await write("reader-ask", BookQuestion.ask("Did it work out in the end?", about: "The Vitosha water project", excerpts: soFar, passage: "", isSoFar: true), BookQuestion.instructions, temperature: 0.3)
        _ = try await write("reader-recap", BookQuestion.recap(chapter: Self.article, titled: "The Vitosha water project", of: "Town stories"), BookQuestion.instructions, temperature: 0.3)
    }
}
