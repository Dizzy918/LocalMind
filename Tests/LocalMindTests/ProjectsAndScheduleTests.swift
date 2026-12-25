//
//  ProjectsAndScheduleTests.swift
//  LocalMindTests
//
//  Tests for projects, pipelines, scheduled runs, and the expanded
//  document importer.
//

import XCTest
@testable import LocalMind

// MARK: - Projects

final class ProjectTests: XCTestCase {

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

    func testProjectSaveAndPersist() {
        let project = Project(name: "Research", emoji: "🔬", systemPrompt: "Be rigorous.")
        dataStore.saveProject(project)
        XCTAssertEqual(dataStore.projects.count, 1)

        let reloaded = DataStore(baseDirectoryOverride: testDir)
        XCTAssertEqual(reloaded.project(withID: project.id)?.name, "Research")
        XCTAssertEqual(reloaded.project(withID: project.id)?.systemPrompt, "Be rigorous.")
    }

    func testDeletingProjectFreesItsConversations() {
        let project = Project(name: "Temp")
        dataStore.saveProject(project)
        var conversation = Conversation(
            title: "In project",
            messages: [ChatMessage(role: .user, content: "hi")],
            projectID: project.id
        )
        dataStore.saveConversation(conversation)

        dataStore.deleteProject(project)

        XCTAssertTrue(dataStore.projects.isEmpty)
        // The conversation survives — just detached from the project.
        conversation = dataStore.conversations.first { $0.id == conversation.id }!
        XCTAssertNil(conversation.projectID)
    }

    func testMovingAConversationIntoAndOutOfAProject() {
        let project = Project(name: "Work")
        dataStore.saveProject(project)
        let loose = Conversation(title: "Loose", messages: [ChatMessage(role: .user, content: "hi")])
        dataStore.saveConversation(loose)
        XCTAssertEqual(dataStore.conversationsForSelection(.chat).map(\.id), [loose.id])

        dataStore.moveConversation(loose, toProject: project.id)
        XCTAssertTrue(dataStore.conversationsForSelection(.chat).isEmpty)
        XCTAssertEqual(dataStore.conversationsForSelection(.project(project.id)).map(\.id), [loose.id])

        // The move is saved, not just held in memory.
        let reloaded = DataStore(baseDirectoryOverride: testDir)
        XCTAssertEqual(reloaded.conversations.first { $0.id == loose.id }?.projectID, project.id)

        let moved = dataStore.conversations.first { $0.id == loose.id }!
        dataStore.moveConversation(moved, toProject: nil)
        XCTAssertEqual(dataStore.conversationsForSelection(.chat).map(\.id), [loose.id])
    }

    func testConversationDragPayloadRoundTrips() {
        let id = UUID()
        XCTAssertEqual(ConversationDrag.conversationID(from: ConversationDrag.payload(for: id)), id)
        // Unrelated text dropped on a project is ignored.
        XCTAssertNil(ConversationDrag.conversationID(from: id.uuidString))
        XCTAssertNil(ConversationDrag.conversationID(from: "localmind-conversation:not-a-uuid"))
    }

    func testConversationFilteringByProject() {
        let project = Project(name: "Work")
        dataStore.saveProject(project)

        let loose = Conversation(title: "Loose", messages: [ChatMessage(role: .user, content: "a")])
        let inProject = Conversation(title: "Scoped", messages: [ChatMessage(role: .user, content: "b")], projectID: project.id)
        dataStore.saveConversation(loose)
        dataStore.saveConversation(inProject)

        let chatList = dataStore.conversationsForSelection(.chat)
        XCTAssertTrue(chatList.contains { $0.id == loose.id })
        XCTAssertFalse(chatList.contains { $0.id == inProject.id }, "project chats hide from the loose Chat list")

        let projectList = dataStore.conversationsForSelection(.project(project.id))
        XCTAssertEqual(projectList.map(\.id), [inProject.id])
    }

    func testProjectCountMatchesItsList() {
        let project = Project(name: "Work")
        dataStore.saveProject(project)
        let hello = [ChatMessage(role: .user, content: "hi")]
        let shown = Conversation(title: "Shown", messages: hello, projectID: project.id)
        let archived = Conversation(title: "Archived", messages: hello, projectID: project.id)
        for chat in [shown, archived, Conversation(title: "Elsewhere", messages: hello)] {
            dataStore.saveConversation(chat)
        }
        dataStore.toggleArchive(archived)
        XCTAssertEqual(dataStore.conversationCount(inProject: project.id), 1)
        XCTAssertEqual(dataStore.conversationsForSelection(.project(project.id)).count, 1)
    }

    @MainActor
    func testProjectsKeepToTheirProfile() {
        let alice = UUID(), bob = UUID()
        let legacy = Project(name: "From before profiles")
        dataStore.saveProject(legacy) // no one signed in yet
        XCTAssertNil(dataStore.project(withID: legacy.id)?.profileID)

        dataStore.defaults.set(alice.uuidString, forKey: "activeProfileID")
        let project = Project(name: "Alice's thesis")
        dataStore.saveProject(project)
        XCTAssertEqual(dataStore.project(withID: project.id)?.profileID, alice, "a new project belongs to whoever made it")
        let chat = Conversation(title: "Draft", messages: [ChatMessage(role: .user, content: "hi")], projectID: project.id)
        dataStore.saveConversation(chat)

        dataStore.defaults.set(bob.uuidString, forKey: "activeProfileID")
        XCTAssertEqual(dataStore.projectsForActiveProfile.map(\.id), [legacy.id], "Bob sees only the shared old project")

        // Renaming doesn't hand the project to whoever is signed in.
        var renamed = dataStore.project(withID: project.id)!
        renamed.name = "Thesis"
        dataStore.saveProject(renamed)
        XCTAssertEqual(dataStore.project(withID: project.id)?.profileID, alice)

        NotificationCenter.default.post(name: .profileDeleted, object: alice)
        XCTAssertEqual(dataStore.projects.map(\.id), [legacy.id], "her projects go with her profile")
        XCTAssertNil(dataStore.conversations.first { $0.id == chat.id }?.projectID)
    }

    func testProjectRoundtrip() throws {
        let project = Project(name: "P", emoji: "📊", agentID: UUID(), knowledgeCollections: ["Docs"])
        let decoded = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(project))
        XCTAssertEqual(decoded.knowledgeCollections, ["Docs"])
        XCTAssertEqual(decoded.agentID, project.agentID)
    }

    func testLegacyConversationHasNilProject() throws {
        var conversation = Conversation(title: "Old")
        conversation.messages = [ChatMessage(role: .user, content: "hi")]
        var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(conversation)) as! [String: Any]
        object.removeValue(forKey: "projectID")
        let decoded = try JSONDecoder().decode(
            Conversation.self,
            from: JSONSerialization.data(withJSONObject: object)
        )
        XCTAssertNil(decoded.projectID)
    }
}

// MARK: - Pipelines

final class PipelinePersistenceTests: XCTestCase {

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

    func testPipelineSaveDeletePersist() {
        let pipeline = AgentPipeline(name: "Draft & Review", emoji: "✍️", steps: [
            PipelineStep(instruction: "Draft"),
            PipelineStep(instruction: "Critique"),
        ])
        dataStore.savePipeline(pipeline)
        XCTAssertEqual(dataStore.pipelines.count, 1)

        let reloaded = DataStore(baseDirectoryOverride: testDir)
        XCTAssertEqual(reloaded.pipelines.first?.steps.count, 2)

        dataStore.deletePipeline(pipeline)
        XCTAssertTrue(dataStore.pipelines.isEmpty)
    }

    func testPipelineStepPromptsChainTheRequestAndPreviousOutput() {
        XCTAssertEqual(
            AgentPipeline.stepPrompt(index: 0, request: "Plan a trip", earlierOutputs: [], instruction: " Draft it "),
            "Plan a trip\n\nYour task: Draft it"
        )
        XCTAssertEqual(
            AgentPipeline.stepPrompt(index: 0, request: "Plan a trip", earlierOutputs: [], instruction: ""),
            "Plan a trip\n\nYour task: Complete the request."
        )
        let second = AgentPipeline.stepPrompt(index: 1, request: "Plan a trip", earlierOutputs: ["Day 1: Rome"], instruction: "")
        XCTAssertEqual(second, """
        Original request:
        Plan a trip

        Output from the previous step:
        Day 1: Rome

        Your task: Improve on the previous step's output.
        """)
    }

    /// "Fix what the review found" had the review, and not the code.
    func testALaterPipelineStepHasAllThatWasWritten() {
        XCTAssertEqual(
            AgentPipeline.stepPrompt(index: 2, request: "Sort a list", earlierOutputs: ["list.sort()", "Fails on nil."], instruction: "Fix it."),
            "Original request:\nSort a list\n\nOutput from step 1:\nlist.sort()\n\nOutput from the previous step:\nFails on nil.\n\nYour task: Fix it."
        )
    }

    func testAPipelineStepSearchesWithItsInstructionAndTheRequest() {
        XCTAssertEqual(AgentPipeline.stepSearch(request: "Write the post", instruction: "  "), "Write the post")
        XCTAssertEqual(
            AgentPipeline.stepSearch(request: "Write the post", instruction: "Check it against the style guide\n"),
            "Check it against the style guide\n\nWrite the post"
        )
        // A long request can't push the instruction out of the search.
        let long = AgentPipeline.stepSearch(request: String(repeating: "word ", count: 2_000), instruction: "Check it")
        XCTAssertTrue(long.hasPrefix("Check it"))
        XCTAssertLessThanOrEqual(long.count, 2_000)
    }

    func testARunForOneDayFiresOnce() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        func at(_ day: Int, _ hour: Int) -> Date {
            calendar.date(from: DateComponents(year: 2027, month: 3, day: day, hour: hour))!
        }
        var run = ScheduledRun(name: "Call", prompt: "Hi", hour: 9, frequency: .once, onDate: at(20, 0), armedAt: at(1, 12))
        XCTAssertFalse(ScheduleService.isDue(run, now: at(19, 23), calendar: calendar))
        XCTAssertEqual(ScheduleService.nextRun(run, after: at(1, 13), calendar: calendar), at(20, 9))
        XCTAssertFalse(ScheduleService.isDue(run, now: at(20, 8), calendar: calendar))
        XCTAssertTrue(ScheduleService.isDue(run, now: at(20, 9), calendar: calendar))
        XCTAssertTrue(ScheduleService.isDue(run, now: at(22, 7), calendar: calendar), "the Mac was off that day")

        run.lastRunDate = at(20, 9)
        XCTAssertFalse(ScheduleService.isDue(run, now: at(20, 10), calendar: calendar))
        XCTAssertFalse(ScheduleService.isDue(run, now: at(21, 10), calendar: calendar))
        XCTAssertNil(ScheduleService.nextRun(run, after: at(20, 10), calendar: calendar))

        // A day far off, and one that had passed when it was made.
        run = ScheduledRun(name: "Later", prompt: "Hi", hour: 9, frequency: .once, onDate: at(20, 0), armedAt: at(20, 12))
        XCTAssertFalse(ScheduleService.isDue(run, now: at(20, 13), calendar: calendar))
        run.onDate = calendar.date(byAdding: .day, value: 200, to: at(20, 0))
        XCTAssertEqual(ScheduleService.nextRun(run, after: at(20, 13), calendar: calendar),
                       calendar.date(byAdding: .day, value: 200, to: at(20, 9)))
        XCTAssertEqual(try JSONDecoder().decode(ScheduledRun.self, from: JSONEncoder().encode(run)), run)
        XCTAssertTrue(ScheduledRun(name: "", prompt: "", frequency: .once, onDate: at(20, 12), enabled: false).frequencyDescription(calendar: calendar).contains("20"))
    }

    func testAChatsQuestionBecomesAnAutomation() throws {
        let project = UUID(), agent = UUID()
        var chat = Conversation(title: "News", messages: [], projectID: project)
        chat.agentID = agent
        let run = try XCTUnwrap(ScheduledRun(asking: " What's new at https://swift.org/atom.xml? \n", in: chat))
        XCTAssertEqual(run.prompt, "What's new at https://swift.org/atom.xml?")
        XCTAssertEqual(run.projectID, project)
        XCTAssertEqual(run.agentID, agent)
        XCTAssertEqual(run.pagesToRead.map(\.host), ["swift.org"])
        XCTAssertNil(ScheduledRun(asking: "\n ", in: chat))
    }

    func testStarterPipelinesUseTheAgentsThatAreThere() {
        let agents = Agent.starterTemplates()
        let starters = AgentPipeline.starters(agents: agents)
        XCTAssertTrue(starters.allSatisfy { $0.steps.count > 1 })
        let ids = Set(agents.map(\.id))
        XCTAssertTrue(starters.flatMap(\.steps).allSatisfy { $0.agentID.map(ids.contains) ?? false }, "every step has its agent")
        XCTAssertTrue(starters.flatMap(\.steps).allSatisfy { !$0.instruction.isEmpty })
        XCTAssertTrue(AgentPipeline.starters(agents: []).flatMap(\.steps).allSatisfy { $0.agentID == nil })
    }

    func testAPipelineLooksInDocumentsWhenTheyAreOn() {
        let reader = Agent(name: "Reader", systemPrompt: "", useKnowledgeBase: true)
        let writer = Agent(name: "Writer", systemPrompt: "")
        XCTAssertTrue(AgentPipeline.looksInDocuments(step: 0, agent: nil, documentsOn: true))
        XCTAssertTrue(AgentPipeline.looksInDocuments(step: 0, agent: writer, documentsOn: true))
        XCTAssertFalse(AgentPipeline.looksInDocuments(step: 1, agent: writer, documentsOn: true))
        XCTAssertFalse(AgentPipeline.looksInDocuments(step: 0, agent: writer, documentsOn: false))
        XCTAssertTrue(AgentPipeline.looksInDocuments(step: 2, agent: reader, documentsOn: false))
    }

    func testFoundPassagesGoInFrontOfTheSystemPrompt() {
        XCTAssertEqual(KnowledgeHit.grounding("Be brief.", in: []), "Be brief.")
        let hits = [
            KnowledgeHit(documentName: "Guide.md", text: "Use short words.", score: 1),
            KnowledgeHit(documentName: "Page", text: String(repeating: "a", count: 500), score: 0.5, webAddress: "https://example.com"),
        ]
        let prompt = KnowledgeHit.grounding("Be brief.", in: hits)
        XCTAssertTrue(prompt.contains("[1] (Guide.md) Use short words."))
        XCTAssertTrue(prompt.contains("[2] (Page) "))
        XCTAssertTrue(prompt.hasSuffix("Be brief."))
        XCTAssertEqual(hits[1].source.webAddress, "https://example.com")
        XCTAssertEqual(hits[1].source.snippet.count, 180)
    }

    func testAChatsQuestionComesWithWhatWasFoundForIt() {
        XCTAssertEqual(KnowledgeHit.question("When?", with: []), "When?")
        let hits = [KnowledgeHit(documentName: "Guide.md", text: "At nine.", score: 1)]
        let asked = KnowledgeHit.question("When?", with: hits, memories: "- [Trip] Kyoto")
        XCTAssertTrue(asked.hasPrefix("<documents>\n[1] (Guide.md) At nine.\n</documents>"), asked)
        XCTAssertTrue(asked.contains("- [Trip] Kyoto"))
        XCTAssertTrue(asked.hasSuffix("When?"))
        XCTAssertFalse(KnowledgeHit.question("When?", with: [], memories: "- Kyoto").contains("documents"))
    }

    func testPipelineStepDurationsReadNaturally() {
        XCTAssertEqual(AgentPipeline.durationLabel(0.84), "0.8 s")
        // Carrying on from the third step keeps the two before it.
        XCTAssertEqual(AgentPipeline.keeping(2, of: ["a", "b", "half"], count: 4, empty: ""), ["a", "b", "", ""])
        XCTAssertEqual(AgentPipeline.keeping(0, of: ["a", "b"], count: 2, empty: ""), ["", ""])
        XCTAssertEqual(AgentPipeline.keeping(0, of: [], count: 1, empty: ""), [""])
        XCTAssertEqual(AgentPipeline.durationLabel(9.94), "9.9 s")
        XCTAssertEqual(AgentPipeline.durationLabel(12.4), "12 s")
        XCTAssertEqual(AgentPipeline.durationLabel(59.4), "59 s")
        XCTAssertEqual(AgentPipeline.durationLabel(125), "2 m 05 s")
        XCTAssertEqual(AgentPipeline.durationLabel(-1), "0.0 s")
    }

    func testPipelineExportImportRoundTrip() {
        let pipeline = AgentPipeline(name: "Research chain", emoji: "🔎", steps: [
            PipelineStep(instruction: "Gather"),
            PipelineStep(instruction: "Summarize"),
        ])
        dataStore.savePipeline(pipeline)
        let exported = dataStore.exportPipelinesData()
        XCTAssertNotNil(exported)

        // Importing into a fresh store recreates the pipeline with its steps.
        let otherDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalMindTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: otherDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: otherDir) }
        let other = DataStore(baseDirectoryOverride: otherDir)

        XCTAssertEqual(other.importPipelines(from: exported!), 1)
        XCTAssertEqual(other.pipelines.first?.name, "Research chain")
        XCTAssertEqual(other.pipelines.first?.steps.map(\.instruction), ["Gather", "Summarize"])

        // Re-importing the same export updates in place, not duplicates.
        XCTAssertEqual(other.importPipelines(from: exported!), 1)
        XCTAssertEqual(other.pipelines.count, 1)
    }

    func testImportPipelinesRejectsGarbage() {
        XCTAssertEqual(dataStore.importPipelines(from: Data("not json".utf8)), 0)
        XCTAssertTrue(dataStore.pipelines.isEmpty)
    }
}

// MARK: - Model recommendations

final class ModelRecommenderTests: XCTestCase {

    func testTiersScaleWithMemory() {
        XCTAssertEqual(ModelRecommender.recommendation(forMemoryGB: 8).modelID, "qwen3.5:4b")
        XCTAssertEqual(ModelRecommender.recommendation(forMemoryGB: 16).modelID, "qwen3.5:9b")
        XCTAssertEqual(ModelRecommender.recommendation(forMemoryGB: 32).modelID, "gemma4:12b")
        XCTAssertEqual(ModelRecommender.recommendation(forMemoryGB: 64).modelID, "qwen3.6:35b")
        XCTAssertEqual(ModelRecommender.recommendation(forMemoryGB: 128).modelID, "qwen3.6:35b")
    }

    func testBoundariesFavorTheSmallerModel() {
        // At exactly the cutoff, recommend the tier above (16 GB → 9b tier,
        // not the 4b one) — the ranges are [..<16, ..<24, ..<48, 48+].
        XCTAssertEqual(ModelRecommender.recommendation(forMemoryGB: 15).modelID, "qwen3.5:4b")
        XCTAssertEqual(ModelRecommender.recommendation(forMemoryGB: 16).modelID, "qwen3.5:9b")
        XCTAssertEqual(ModelRecommender.recommendation(forMemoryGB: 23).modelID, "qwen3.5:9b")
        XCTAssertEqual(ModelRecommender.recommendation(forMemoryGB: 24).modelID, "gemma4:12b")
        XCTAssertEqual(ModelRecommender.recommendation(forMemoryGB: 47).modelID, "gemma4:12b")
        XCTAssertEqual(ModelRecommender.recommendation(forMemoryGB: 48).modelID, "qwen3.6:35b")
    }

    func testReasonMentionsInstalledMemory() {
        XCTAssertTrue(ModelRecommender.recommendation(forMemoryGB: 16).reason.contains("16"))
    }

    func testProcessorIsReadFromTheBrandString() {
        XCTAssertEqual(ModelRecommender.processor(fromBrand: "Apple M1", isAppleSilicon: true), .appleSiliconBase)
        XCTAssertEqual(ModelRecommender.processor(fromBrand: "Apple M2 Pro", isAppleSilicon: true), .appleSiliconPro)
        XCTAssertEqual(ModelRecommender.processor(fromBrand: "Apple M3 Max", isAppleSilicon: true), .appleSiliconPro)
        XCTAssertEqual(ModelRecommender.processor(fromBrand: "Apple M1 Ultra", isAppleSilicon: true), .appleSiliconPro)
        // "Pro" inside another word doesn't count.
        XCTAssertEqual(ModelRecommender.processor(fromBrand: "Apple Processor X", isAppleSilicon: true), .appleSiliconBase)
        XCTAssertEqual(
            ModelRecommender.processor(fromBrand: "Intel(R) Core(TM) i7-8850H CPU @ 2.60GHz", isAppleSilicon: false),
            .intel
        )
    }

    func testChipNamesAreTidied() {
        XCTAssertEqual(ModelRecommender.displayName(forBrand: "Apple M2 Pro"), "Apple M2 Pro")
        XCTAssertEqual(
            ModelRecommender.displayName(forBrand: "Intel(R) Core(TM) i7-8850H CPU @ 2.60GHz"),
            "Intel Core i7-8850H"
        )
        XCTAssertEqual(ModelRecommender.displayName(forBrand: "Intel(R) Xeon(R) W-3245 @ 3.20GHz"), "Intel Xeon W-3245")
    }

    func testTheProcessorCapsTheModel() {
        // Intel runs on the CPU: small, whatever the memory.
        XCTAssertEqual(ModelRecommender.recommendation(forMemoryGB: 64, processor: .intel).modelID, "qwen3.5:4b")
        // A base chip with room for more still gets the quick model.
        XCTAssertEqual(ModelRecommender.recommendation(forMemoryGB: 24, processor: .appleSiliconBase).modelID, "qwen3.5:9b")
        XCTAssertEqual(ModelRecommender.recommendation(forMemoryGB: 32, processor: .appleSiliconBase).modelID, "qwen3.5:9b")
        XCTAssertEqual(ModelRecommender.recommendation(forMemoryGB: 8, processor: .appleSiliconBase).modelID, "qwen3.5:4b")
        XCTAssertEqual(ModelRecommender.recommendation(forMemoryGB: 16, processor: .appleSiliconBase).modelID, "qwen3.5:9b")
        // Pro and up follow memory.
        XCTAssertEqual(ModelRecommender.recommendation(forMemoryGB: 32, processor: .appleSiliconPro).modelID, "gemma4:12b")
        XCTAssertEqual(ModelRecommender.recommendation(forMemoryGB: 64, processor: .appleSiliconPro).modelID, "qwen3.6:35b")
    }
}

// MARK: - Prompt snippet variables

final class PromptSnippetVariableTests: XCTestCase {

    func testExpandsDateAndTime() {
        var components = DateComponents()
        components.year = 2026; components.month = 7; components.day = 19
        components.hour = 14; components.minute = 5
        let date = Calendar.current.date(from: components)!

        let expanded = PromptSnippet.expandVariables(in: "Today is {{date}} at {{time}}.", date: date)
        XCTAssertFalse(expanded.contains("{{date}}"))
        XCTAssertFalse(expanded.contains("{{time}}"))
        XCTAssertTrue(expanded.contains(date.formatted(date: .abbreviated, time: .omitted)))
    }

    func testExpandsClipboardAndIsCaseInsensitive() {
        let expanded = PromptSnippet.expandVariables(in: "Fix this: {{CLIPBOARD}}", clipboard: "let x = 1")
        XCTAssertEqual(expanded, "Fix this: let x = 1")
    }

    func testMissingClipboardExpandsToEmpty() {
        XCTAssertEqual(PromptSnippet.expandVariables(in: "[{{clipboard}}]", clipboard: nil), "[]")
    }

    func testBlanksAreFoundInTurn() {
        let text = "🇫🇷 Into {{language}}: {{text}}"
        func blank(from location: Int) -> String? {
            PromptBlanks.next(in: text, from: location).map { (text as NSString).substring(with: $0) }
        }
        XCTAssertEqual(blank(from: 0), "{{language}}")
        XCTAssertEqual(blank(from: 15), "{{text}}")
        XCTAssertEqual(blank(from: (text as NSString).length), "{{language}}", "around to the first")
        XCTAssertNil(PromptBlanks.next(in: "a {{}} b {{one\ntwo}} c {x}"))
    }

    func testASavedPromptIsNamedAfterItsFirstLine() {
        XCTAssertEqual(PromptSnippet.title(" Mine ", for: "text"), "Mine")
        XCTAssertEqual(PromptSnippet.title("", for: "\nTranslate\nthis"), "Translate")
        XCTAssertEqual(PromptSnippet.title(" ", for: String(repeating: "a", count: 31)), String(repeating: "a", count: 30) + "…")
    }

    func testTextWithoutVariablesIsUntouched() {
        let text = "No variables here, just braces { } and text."
        XCTAssertEqual(PromptSnippet.expandVariables(in: text), text)
    }

    func testRepeatedVariableExpandsEverywhere() {
        let expanded = PromptSnippet.expandVariables(in: "{{clipboard}} and {{clipboard}}", clipboard: "x")
        XCTAssertEqual(expanded, "x and x")
    }
}

// MARK: - Scheduled runs

final class ScheduleServiceTests: XCTestCase {

    private var calendar: Calendar { Calendar(identifier: .gregorian) }

    /// A Monday 10:00 reference point for deterministic due-checks.
    private func monday(hour: Int, minute: Int) -> Date {
        var components = DateComponents()
        components.year = 2026
        components.month = 7
        components.day = 13 // 2026-07-13 is a Monday
        components.hour = hour
        components.minute = minute
        return calendar.date(from: components)!
    }

    func testDueWhenTimePassedAndNotRunToday() {
        let run = ScheduledRun(name: "Morning", prompt: "hi", hour: 9, minute: 0)
        XCTAssertTrue(ScheduleService.isDue(run, now: monday(hour: 9, minute: 30), calendar: calendar))
    }

    func testNotDueBeforeScheduledTime() {
        let run = ScheduledRun(name: "Morning", prompt: "hi", hour: 9, minute: 0)
        XCTAssertFalse(ScheduleService.isDue(run, now: monday(hour: 8, minute: 30), calendar: calendar))
    }

    func testNotDueIfAlreadyRanToday() {
        var run = ScheduledRun(name: "Morning", prompt: "hi", hour: 9, minute: 0)
        run.lastRunDate = monday(hour: 9, minute: 1)
        XCTAssertFalse(ScheduleService.isDue(run, now: monday(hour: 17, minute: 0), calendar: calendar))
    }

    func testDisabledIsNeverDue() {
        var run = ScheduledRun(name: "Off", prompt: "hi", hour: 9, minute: 0, enabled: false)
        XCTAssertFalse(ScheduleService.isDue(run, now: monday(hour: 12, minute: 0), calendar: calendar))
        run.enabled = true
        XCTAssertTrue(ScheduleService.isDue(run, now: monday(hour: 12, minute: 0), calendar: calendar))
    }

    func testWeekdaysFrequencySkipsWeekend() {
        let run = ScheduledRun(name: "Standup", prompt: "hi", hour: 9, minute: 0, frequency: .weekdays)
        // 2026-07-18 is a Saturday, 2026-07-19 a Sunday.
        var saturday = DateComponents(); saturday.year = 2026; saturday.month = 7; saturday.day = 18; saturday.hour = 10
        var sunday = DateComponents(); sunday.year = 2026; sunday.month = 7; sunday.day = 19; sunday.hour = 10
        XCTAssertFalse(ScheduleService.isDue(run, now: calendar.date(from: saturday)!, calendar: calendar))
        XCTAssertFalse(ScheduleService.isDue(run, now: calendar.date(from: sunday)!, calendar: calendar))
        // Monday is fine.
        XCTAssertTrue(ScheduleService.isDue(run, now: monday(hour: 10, minute: 0), calendar: calendar))
    }

    func testWeeklyFrequencyFiresOnlyOnItsDay() {
        // weekday 4 = Wednesday in Calendar numbering. 2026-07-15 is a Wednesday.
        let run = ScheduledRun(name: "Weekly review", prompt: "hi", hour: 9, minute: 0, frequency: .weekly, weekday: 4)
        var wednesday = DateComponents(); wednesday.year = 2026; wednesday.month = 7; wednesday.day = 15; wednesday.hour = 10
        XCTAssertTrue(ScheduleService.isDue(run, now: calendar.date(from: wednesday)!, calendar: calendar))
        // Monday is not its day.
        XCTAssertFalse(ScheduleService.isDue(run, now: monday(hour: 10, minute: 0), calendar: calendar))
    }

    func testWeeklyWithoutWeekdayDefaultsToMonday() {
        let run = ScheduledRun(name: "Weekly", prompt: "hi", hour: 9, minute: 0, frequency: .weekly)
        XCTAssertTrue(ScheduleService.isDue(run, now: monday(hour: 10, minute: 0), calendar: calendar))
        var tuesday = DateComponents(); tuesday.year = 2026; tuesday.month = 7; tuesday.day = 14; tuesday.hour = 10
        XCTAssertFalse(ScheduleService.isDue(run, now: calendar.date(from: tuesday)!, calendar: calendar))
    }

    func testNextRunFollowsTheDueRules() {
        let daily = ScheduledRun(name: "Morning", prompt: "hi", hour: 9, minute: 0)
        // Before the slot: today. After it, not yet run: still owed today.
        XCTAssertEqual(ScheduleService.nextRun(daily, after: monday(hour: 8, minute: 0), calendar: calendar), monday(hour: 9, minute: 0))
        XCTAssertEqual(ScheduleService.nextRun(daily, after: monday(hour: 10, minute: 0), calendar: calendar), monday(hour: 9, minute: 0))
        // Ran today: tomorrow.
        var ran = daily
        ran.lastRunDate = monday(hour: 9, minute: 1)
        XCTAssertEqual(
            ScheduleService.nextRun(ran, after: monday(hour: 10, minute: 0), calendar: calendar),
            calendar.date(byAdding: .day, value: 1, to: monday(hour: 9, minute: 0))
        )
        // Made after today's slot: starts tomorrow.
        var armed = daily
        armed.armedAt = monday(hour: 15, minute: 0)
        XCTAssertEqual(
            ScheduleService.nextRun(armed, after: monday(hour: 15, minute: 0), calendar: calendar),
            calendar.date(byAdding: .day, value: 1, to: monday(hour: 9, minute: 0))
        )
        // Switched off: never.
        var off = daily
        off.enabled = false
        XCTAssertNil(ScheduleService.nextRun(off, after: monday(hour: 8, minute: 0), calendar: calendar))
    }

    func testNextRunSkipsDaysTheFrequencyLeavesOut() {
        // Friday 2026-07-17 after the slot, already run: weekdays resume Monday the 20th.
        var friday = DateComponents(); friday.year = 2026; friday.month = 7; friday.day = 17; friday.hour = 10
        let fridayDate = calendar.date(from: friday)!
        var standup = ScheduledRun(name: "Standup", prompt: "hi", hour: 9, minute: 0, frequency: .weekdays)
        standup.lastRunDate = fridayDate
        let next = ScheduleService.nextRun(standup, after: fridayDate, calendar: calendar)
        XCTAssertEqual(next.map { calendar.component(.day, from: $0) }, 20)

        // Weekly on Wednesday, asked on Monday: Wednesday the 15th.
        let weekly = ScheduledRun(name: "Review", prompt: "hi", hour: 9, minute: 0, frequency: .weekly, weekday: 4)
        let wednesday = ScheduleService.nextRun(weekly, after: monday(hour: 10, minute: 0), calendar: calendar)
        XCTAssertEqual(wednesday.map { calendar.component(.day, from: $0) }, 15)
        XCTAssertEqual(wednesday.map { calendar.component(.hour, from: $0) }, 9)
    }

    private func day(_ day: Int, month: Int = 1, hour: Int = 10) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour))!
    }

    // 5 January 2026 was a Monday.
    func testAWeeklyRunCanHaveSeveralDays() {
        let run = ScheduledRun(name: "Gym", prompt: "hi", frequency: .weekly, weekday: 2, weekdays: [2, 4, 6])
        let fired = (5...11).filter { ScheduleService.isDue(run, now: day($0), calendar: calendar) }
        XCTAssertEqual(fired, [5, 7, 9])
    }

    func testAMissedWeeklyRunIsMadeUpForOnce() {
        var run = ScheduledRun(name: "Review", prompt: "hi", frequency: .weekly, weekday: 2, armedAt: day(1))
        XCTAssertFalse(ScheduleService.isDue(run, now: day(4), calendar: calendar))
        XCTAssertTrue(ScheduleService.isDue(run, now: day(7), calendar: calendar))
        XCTAssertEqual(ScheduleService.nextRun(run, after: day(7), calendar: calendar), day(5, hour: 9))
        run.lastRunDate = day(7)
        XCTAssertFalse(ScheduleService.isDue(run, now: day(8), calendar: calendar))
        XCTAssertEqual(ScheduleService.nextRun(run, after: day(8), calendar: calendar), day(12, hour: 9))
        // On its own day it waits for its time.
        XCTAssertFalse(ScheduleService.isDue(run, now: day(12, hour: 8), calendar: calendar))
        XCTAssertTrue(ScheduleService.isDue(run, now: day(12), calendar: calendar))
    }

    func testAMissedDailyRunIsNotMadeUpForTheNextMorning() {
        let run = ScheduledRun(name: "Evening", prompt: "hi", hour: 22, armedAt: day(1))
        XCTAssertFalse(ScheduleService.isDue(run, now: day(7, hour: 8), calendar: calendar))
    }

    func testAMonthlyRunFiresOnTheLastDayOfAShorterMonth() {
        var run = ScheduledRun(name: "Bills", prompt: "hi", frequency: .monthly, dayOfMonth: 31, armedAt: day(1))
        XCTAssertFalse(ScheduleService.isDue(run, now: day(30), calendar: calendar))
        XCTAssertTrue(ScheduleService.isDue(run, now: day(31), calendar: calendar))
        run.lastRunDate = day(31)
        XCTAssertEqual(ScheduleService.nextRun(run, after: day(31), calendar: calendar), day(28, month: 2, hour: 9))
        XCTAssertTrue(ScheduleService.isDue(run, now: day(3, month: 3), calendar: calendar))
    }

    func testScheduleDescriptionsNameTheirDays() {
        var english = calendar
        english.locale = Locale(identifier: "en_US")
        english.firstWeekday = 2
        func text(_ run: ScheduledRun) -> String { run.frequencyDescription(calendar: english) }
        XCTAssertEqual(text(ScheduledRun(name: "", prompt: "", frequency: .weekly)), "Weekly (Monday)")
        XCTAssertEqual(text(ScheduledRun(name: "", prompt: "", frequency: .weekly, weekdays: [1, 6, 2])), "Weekly (Mon, Fri, Sun)")
        XCTAssertEqual(text(ScheduledRun(name: "", prompt: "", frequency: .monthly, dayOfMonth: 15)), "Monthly (day 15)")
        XCTAssertEqual(text(ScheduledRun(name: "", prompt: "", frequency: .monthly, dayOfMonth: 31)), "Monthly (last day)")
    }

    func testLegacyRunWithoutWeekdayFieldDecodes() throws {
        // Runs saved before the weekday field existed must still decode.
        let legacy = """
        {"id":"\(UUID().uuidString)","name":"Old","prompt":"p","hour":9,"minute":0,"frequency":"daily","enabled":true}
        """
        let run = try JSONDecoder().decode(ScheduledRun.self, from: Data(legacy.utf8))
        XCTAssertNil(run.weekday)
        XCTAssertEqual(run.frequency, .daily)
    }
}

// MARK: - Scheduled run lifecycle

@MainActor
final class ScheduleServiceLifecycleTests: XCTestCase {

    private var testDir: URL!
    private var dataStore: DataStore!
    private var aiManager: AIServiceManager!
    private var generationService: ChatGenerationService!
    private var service: ScheduleService!
    private let calendar = Calendar(identifier: .gregorian)

    override func setUp() {
        super.setUp()
        testDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalMindScheduleTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: testDir, withIntermediateDirectories: true)
        dataStore = DataStore(baseDirectoryOverride: testDir)
        aiManager = AIServiceManager()
        generationService = ChatGenerationService(dataStore: dataStore, aiManager: aiManager)
        service = ScheduleService(
            dataStore: dataStore,
            generationService: generationService,
            fileURLOverride: testDir.appendingPathComponent("runs.json"),
            startTicking: false
        )
    }

    override func tearDown() {
        generationService.stopAll()
        try? FileManager.default.removeItem(at: testDir)
        service = nil
        generationService = nil
        aiManager = nil
        dataStore = nil
        super.tearDown()
    }

    private func monday(hour: Int, minute: Int = 0, dayOffset: Int = 0) -> Date {
        var components = DateComponents()
        components.year = 2026
        components.month = 7
        components.day = 13 + dayOffset // 2026-07-13 is a Monday
        components.hour = hour
        components.minute = minute
        return calendar.date(from: components)!
    }

    func testRunArmedAfterTodaysSlotStartsTomorrow() {
        var run = ScheduledRun(name: "Morning", prompt: "hi", hour: 9)
        run.armedAt = monday(hour: 15)
        XCTAssertFalse(ScheduleService.isDue(run, now: monday(hour: 16), calendar: calendar))
        XCTAssertTrue(ScheduleService.isDue(run, now: monday(hour: 9, minute: 5, dayOffset: 1), calendar: calendar))
    }

    func testRunArmedBeforeTodaysSlotFiresToday() {
        var run = ScheduledRun(name: "Morning", prompt: "hi", hour: 9)
        run.armedAt = monday(hour: 8)
        XCTAssertTrue(ScheduleService.isDue(run, now: monday(hour: 9, minute: 1), calendar: calendar))
    }

    /// One damaged automation used to stop every other one.
    func testOneDamagedAutomationLeavesTheOthersRunning() throws {
        let url = testDir.appendingPathComponent("damaged.json")
        let good = ScheduledRun(name: "Morning", prompt: "hi", lastRunDate: monday(hour: 9), armedAt: monday(hour: 8))
        let entry = try XCTUnwrap(String(data: JSONEncoder().encode(good), encoding: .utf8))
        try Data("[\(entry), {\"name\": \"Half\"}]".utf8).write(to: url)

        func load() -> [ScheduledRun] {
            ScheduleService(dataStore: dataStore, generationService: generationService,
                            fileURLOverride: url, startTicking: false).runs
        }
        XCTAssertEqual(load(), [good])
        XCTAssertEqual(load(), [good], "still there at the next launch")
        let copies = try FileManager.default.contentsOfDirectory(atPath: testDir.path)
            .filter { $0.hasPrefix("damaged.json.unreadable-") }
        XCTAssertEqual(copies.count, 1, "the file as it was is kept")
    }

    func testAnEditorLeftOpenDoesNotSwitchAFinishedRunBackOn() throws {
        let day = monday(hour: 0)
        service.save(ScheduledRun(name: "Call", prompt: "hi", hour: 9, frequency: .once, onDate: day), now: monday(hour: 8))
        let opened = try XCTUnwrap(service.runs.first)
        // It fires while the editor is open, which then saves what it had.
        var fired = opened
        fired.enabled = false
        fired.lastRunDate = monday(hour: 9)
        service.save(fired, now: monday(hour: 9))
        service.save(opened, now: monday(hour: 10))
        XCTAssertEqual(service.runs.first?.enabled, false, "it has no run left to make")

        // Moved to a day ahead, it has.
        var moved = opened
        moved.onDate = monday(hour: 0, dayOffset: 3)
        service.save(moved, now: monday(hour: 10))
        XCTAssertEqual(service.runs.first?.enabled, true)
    }

    func testARunMovedToLaterTodayFiresAgainToday() throws {
        service.save(ScheduledRun(name: "Morning", prompt: "hi", hour: 9), now: monday(hour: 8))
        var run = try XCTUnwrap(service.runs.first)
        run.lastRunDate = monday(hour: 9)
        service.save(run, now: monday(hour: 9))

        // Moved at noon to 15:00: that's still ahead today.
        run.hour = 15
        service.save(run, now: monday(hour: 12))
        run = try XCTUnwrap(service.runs.first)
        XCTAssertEqual(ScheduleService.nextRun(run, after: monday(hour: 12), calendar: calendar), monday(hour: 15))
        XCTAssertFalse(ScheduleService.isDue(run, now: monday(hour: 14), calendar: calendar))
        XCTAssertTrue(ScheduleService.isDue(run, now: monday(hour: 15, minute: 1), calendar: calendar))

        // Once it has fired at the new time, that's it for the day.
        run.lastRunDate = monday(hour: 15, minute: 1)
        service.save(run, now: monday(hour: 15, minute: 1))
        run = try XCTUnwrap(service.runs.first)
        XCTAssertFalse(ScheduleService.isDue(run, now: monday(hour: 16), calendar: calendar))

        // Moved to a time that has passed: tomorrow.
        run.hour = 10
        service.save(run, now: monday(hour: 17))
        run = try XCTUnwrap(service.runs.first)
        XCTAssertFalse(ScheduleService.isDue(run, now: monday(hour: 18), calendar: calendar))
    }

    func testCreatingEnablingAndReschedulingArmTheRun() throws {
        let created = monday(hour: 15)
        service.save(ScheduledRun(name: "Morning", prompt: "hi", hour: 9), now: created)
        var stored = try XCTUnwrap(service.runs.first)
        XCTAssertEqual(stored.armedAt, created)

        // Renaming isn't a schedule change.
        stored.name = "Briefing"
        service.save(stored, now: monday(hour: 16))
        XCTAssertEqual(service.runs.first?.armedAt, created)

        // Off and on again re-arms.
        stored.enabled = false
        service.save(stored, now: monday(hour: 17))
        stored = try XCTUnwrap(service.runs.first)
        stored.enabled = true
        service.save(stored, now: monday(hour: 18))
        XCTAssertEqual(service.runs.first?.armedAt, monday(hour: 18))

        // A new time re-arms.
        stored = try XCTUnwrap(service.runs.first)
        stored.hour = 7
        service.save(stored, now: monday(hour: 19))
        XCTAssertEqual(service.runs.first?.armedAt, monday(hour: 19))
    }

    func testStaleEditDoesNotForgetTheLastRun() throws {
        service.save(ScheduledRun(name: "Morning", prompt: "hi", hour: 9), now: monday(hour: 8))
        let editorCopy = try XCTUnwrap(service.runs.first)

        // The run fires while the editor is open…
        var fired = editorCopy
        fired.lastRunDate = monday(hour: 9)
        service.save(fired, now: monday(hour: 9))

        // …and the editor then saves its older copy.
        var edited = editorCopy
        edited.name = "Renamed"
        service.save(edited, now: monday(hour: 10))

        XCTAssertEqual(service.runs.first?.name, "Renamed")
        XCTAssertEqual(service.runs.first?.lastRunDate, monday(hour: 9))
        XCTAssertFalse(ScheduleService.isDue(try XCTUnwrap(service.runs.first), now: monday(hour: 11), calendar: calendar))
    }

    func testRunNowDeliversWithoutTouchingTheSchedule() throws {
        let mock = MockAIService()
        mock.chunks = ["Done"]
        aiManager.setServiceForTesting(mock)
        dataStore.defaults.set(UUID().uuidString, forKey: "activeProfileID")

        service.save(ScheduledRun(name: "Morning", prompt: "What's on for {{date}}?", hour: 9), now: monday(hour: 8))
        let run = try XCTUnwrap(service.runs.first)
        let now = monday(hour: 8, minute: 30)
        service.runNow(run, now: now)

        let delivered = try XCTUnwrap(dataStore.conversations.first { $0.title.hasPrefix("Morning") })
        let expected = "What's on for \(now.formatted(date: .abbreviated, time: .omitted))?"
        XCTAssertEqual(delivered.messages.first?.content, expected)
        XCTAssertNil(service.runs.first?.lastRunDate, "a trial run mustn't use up today's slot")
        XCTAssertTrue(ScheduleService.isDue(try XCTUnwrap(service.runs.first), now: monday(hour: 9, minute: 1), calendar: calendar))
    }

    func testTheStartersCanRun() {
        XCTAssertEqual(ScheduledRun.starters.first?.pagesToRead.count, 1)
        for run in ScheduledRun.starters where run.folder == nil {
            XCTAssertNotNil(ScheduleService.nextRun(run, after: monday(hour: 12), calendar: calendar), run.name)
        }
    }

    /// Invoices saved to a folder, each with an answer of its own.
    func testARunTakesTheNewFilesOfItsFolder() async throws {
        let mock = MockAIService()
        mock.chunks = ["Done"]
        aiManager.setServiceForTesting(mock)
        dataStore.defaults.set(UUID().uuidString, forKey: "activeProfileID")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Arrivals-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func put(_ name: String, _ text: String) throws {
            try Data(text.utf8).write(to: folder.appendingPathComponent(name))
        }
        try put("old invoice.txt", "There before.")
        try await Task.sleep(for: .milliseconds(50))
        var made = ScheduledRun(name: "Bills", prompt: "What's the total?")
        made.folder = folder.path
        made.fileNames = "invoice, .csv"
        // In the same folder: what it writes isn't taken for a new file.
        made.savesTo = folder.path
        made.savesAs = "md"
        service.save(made)
        XCTAssertNil(ScheduleService.nextRun(service.runs[0], after: Date(), calendar: .current), "it goes by no clock")

        /// Looks, and waits for the answer there may be.
        func look() async throws {
            await service.lookInFolder(of: service.runs[0])
            for _ in 0..<200 where service.isAnswering(service.runs[0]) { try await Task.sleep(for: .milliseconds(20)) }
        }
        try await look()
        XCTAssertTrue(dataStore.conversations.isEmpty, "what was there isn't new")

        let held = service.runs[0]
        try put("notes.txt", "Not one of them.")
        try put("Invoice 7.txt", "Total: 310 EUR")
        try await look()
        XCTAssertEqual(dataStore.conversations.count, 1)
        let chat = try XCTUnwrap(service.lastChat(of: service.runs[0]))
        XCTAssertTrue(chat.title.hasPrefix("Invoice 7.txt"))
        let parts = ComposerAttachment.split(try XCTUnwrap(chat.messages.first?.content))
        XCTAssertEqual(parts.text, "What's the total?")
        XCTAssertEqual(parts.attachments.map(\.name), ["Invoice 7.txt"])

        let written = folder.appendingPathComponent("Invoice 7.txt — Bills.md")
        for _ in 0..<200 where !FileManager.default.fileExists(atPath: written.path) { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(try String(contentsOf: written, encoding: .utf8), "Done")

        // An editor still holding it as it was doesn't make it new again.
        service.save(held)
        try await look()
        XCTAssertEqual(dataStore.conversations.count, 1)

        try FileManager.default.removeItem(at: folder)
        try await look()
        XCTAssertNotNil(service.folderProblems[made.id])
    }

    /// Every step's message in the chat, each with what was written before.
    func testAPipelineAnswersAnAutomation() async throws {
        let mock = MockAIService()
        mock.scriptedRounds = [[.text("The draft")], [.text("Too short")], [.text("The final")]]
        aiManager.setServiceForTesting(mock)
        dataStore.defaults.set(UUID().uuidString, forKey: "activeProfileID")
        let pipeline = AgentPipeline(name: "Write", steps: [
            PipelineStep(instruction: "Draft it."), PipelineStep(instruction: "Review it."), PipelineStep(instruction: "Finish it."),
        ])
        dataStore.savePipeline(pipeline)
        var made = ScheduledRun(name: "Post", prompt: "A post about ferries")
        made.pipelineID = pipeline.id
        service.save(made)
        service.runNow(service.runs[0])
        let id = try XCTUnwrap(service.runs[0].lastChatID)
        await generationService.waitUntilFinished(id)

        let messages = try XCTUnwrap(service.lastChat(of: service.runs[0])).messages
        XCTAssertEqual(messages.map(\.content), ["A post about ferries", "The draft", "Too short", "The final"])
        XCTAssertEqual(messages.last?.agentName, "LocalMind (step 3)")
        let last = try XCTUnwrap(mock.streamCalls.last?.messageContents.last)
        XCTAssertTrue(last.contains("The draft") && last.contains("Too short") && last.hasSuffix("Your task: Finish it."), last)
        XCTAssertTrue(generationService.hasUnseenReply(id))
        XCTAssertFalse(generationService.isStreaming(id))

        // And a shortcut, which gets what the last step wrote.
        mock.scriptedRounds = [[.text("A draft")], [.text("A review")], [.text("The end")]]
        let answer = try await generationService.generateForAutomation(prompt: "Trains", keepInHistory: false, pipeline: pipeline)
        XCTAssertEqual(answer, "The end")
    }

    func testFileNamesToTake() {
        XCTAssertTrue(FolderArrivals.isWanted("Scan.pdf", named: nil))
        XCTAssertTrue(FolderArrivals.isWanted("Scan.PDF", named: "invoice, *.pdf"))
        XCTAssertFalse(FolderArrivals.isWanted("Scan.png", named: "invoice, .pdf"))
        XCTAssertTrue(FolderArrivals.isWanted("Scan.png", named: " , "))
    }

    /// "Every morning, summarize https://…" sent the address alone.
    func testARunReadsThePagesItNames() async throws {
        let mock = MockAIService()
        mock.chunks = ["Done"]
        aiManager.setServiceForTesting(mock)
        dataStore.defaults.set(UUID().uuidString, forKey: "activeProfileID")
        service.readPage = { url in
            guard url.host == "news.example" else { throw WebPageImporter.ImportError.httpStatus(404) }
            return ComposerAttachment(name: "News", fullText: "The ferry runs again.", source: url)
        }
        var made = ScheduledRun(name: "Morning", prompt: "Sum up https://news.example/today and https://gone.example/x")
        XCTAssertEqual(made.pagesToRead, [], "one made before it read them")
        made.readsPages = true
        service.save(made)
        let run = try XCTUnwrap(service.runs.first)
        service.runNow(run)
        XCTAssertTrue(service.isAnswering(run))
        XCTAssertTrue(dataStore.conversations.isEmpty)
        for _ in 0..<200 where service.runs.first?.lastChatID == nil { try await Task.sleep(for: .milliseconds(20)) }
        let question = try XCTUnwrap(service.lastChat(of: service.runs[0])?.messages.first?.content)
        let parts = ComposerAttachment.split(question)
        XCTAssertEqual(parts.attachments.map(\.name), ["News"])
        XCTAssertTrue(parts.text.hasPrefix("Sum up https://news.example/today"), question)
        XCTAssertTrue(parts.text.contains("(gone.example/x couldn\u{2019}t be read: "), question)

        // Deleted while its page was coming.
        service.runNow(service.runs[0])
        service.delete(service.runs[0])
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(dataStore.conversations.count, 1)
    }

    /// A daily run left a chat in the sidebar for every day.
    func testTheAnswerBeforeIsArchivedOnceRead() async throws {
        let mock = MockAIService()
        mock.chunks = ["Done"]
        aiManager.setServiceForTesting(mock)
        dataStore.defaults.set(UUID().uuidString, forKey: "activeProfileID")
        var made = ScheduledRun(name: "Morning", prompt: "hi")
        made.archivesRead = true
        service.save(made)

        /// Runs it, waits for the answer, and gives back its chat.
        func answer() async throws -> Conversation {
            let run = try XCTUnwrap(service.runs.first)
            service.runNow(run)
            let id = try XCTUnwrap(service.runs.first?.lastChatID)
            for _ in 0..<200 where generationService.isStreaming(id) || service.lastChat(of: service.runs[0])?.messages.count != 2 {
                try await Task.sleep(for: .milliseconds(20))
            }
            // An editor or switch still holding the run as it was.
            service.save(run)
            return try XCTUnwrap(service.lastChat(of: service.runs[0]))
        }
        func isArchived(_ chat: Conversation) -> Bool? {
            dataStore.conversations.first { $0.id == chat.id }?.isArchived
        }

        let unread = try await answer()
        XCTAssertTrue(generationService.hasUnseenReply(unread.id))
        let read = try await answer()
        XCTAssertEqual(isArchived(unread), false, "not before it's read")

        generationService.markSeen(read.id)
        var repliedTo = try await answer()
        XCTAssertEqual(isArchived(read), true)

        generationService.markSeen(repliedTo.id)
        repliedTo.messages.append(ChatMessage(role: .user, content: "Go on"))
        repliedTo.messages.append(ChatMessage(role: .assistant, content: "More"))
        dataStore.saveConversation(repliedTo)
        let last = try await answer()
        XCTAssertEqual(isArchived(repliedTo), false)

        generationService.markSeen(last.id)
        var keeping = try XCTUnwrap(service.runs.first)
        keeping.archivesRead = nil
        service.save(keeping)
        _ = try await answer()
        XCTAssertEqual(isArchived(last), false, "as before for older ones")
    }

    func testARunInAProjectAnswersThere() async throws {
        let mock = MockAIService()
        mock.chunks = ["Done"]
        aiManager.setServiceForTesting(mock)
        dataStore.defaults.set(UUID().uuidString, forKey: "activeProfileID")
        let project = Project(name: "House")
        dataStore.saveProject(project)
        var made = ScheduledRun(name: "Morning", prompt: "hi")
        made.projectID = project.id
        made.archivesRead = true
        service.save(made)

        func answer() async throws -> Conversation {
            service.runNow(service.runs[0])
            let id = try XCTUnwrap(service.runs[0].lastChatID)
            for _ in 0..<200 where generationService.isStreaming(id) || service.lastChat(of: service.runs[0])?.messages.count != 2 {
                try await Task.sleep(for: .milliseconds(20))
            }
            return try XCTUnwrap(service.lastChat(of: service.runs[0]))
        }
        let first = try await answer()
        XCTAssertEqual(first.projectID, project.id)
        generationService.markSeen(first.id)
        _ = try await answer()
        XCTAssertEqual(dataStore.conversations.first { $0.id == first.id }?.isArchived, true)

        dataStore.deleteProject(project)
        let loose = try await answer()
        XCTAssertNil(loose.projectID)
    }

    func testADueRunFiresOnceADayAndOnlyForItsProfile() throws {
        let mock = MockAIService()
        mock.chunks = ["Done"]
        aiManager.setServiceForTesting(mock)
        let alice = UUID()
        dataStore.defaults.set(alice.uuidString, forKey: "activeProfileID")
        // Whole days in this Mac's own calendar, which is what a tick uses.
        let day = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_780_000_000))
        func at(_ hour: Int, dayOffset: Int = 0) -> Date {
            let base = Calendar.current.date(byAdding: .day, value: dayOffset, to: day)!
            return Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: base)!
        }
        func delivered() -> Int { dataStore.conversations.filter { $0.title.hasPrefix("Morning") }.count }
        service.save(ScheduledRun(name: "Morning", prompt: "hi", hour: 9), now: at(8))

        service.tick(now: at(8))
        XCTAssertEqual(delivered(), 0, "not yet due")

        dataStore.defaults.set(UUID().uuidString, forKey: "activeProfileID")
        service.tick(now: at(10))
        XCTAssertEqual(delivered(), 0, "someone else is signed in")

        dataStore.defaults.set(alice.uuidString, forKey: "activeProfileID")
        service.tick(now: at(10))
        service.tick(now: at(11))
        XCTAssertEqual(delivered(), 1, "caught up, once")

        service.tick(now: at(9, dayOffset: 1))
        XCTAssertEqual(delivered(), 2)
    }

    func testRunsBelongToTheProfileThatMadeThem() throws {
        let mock = MockAIService()
        mock.chunks = ["Done"]
        aiManager.setServiceForTesting(mock)
        let alice = UUID(), bob = UUID()
        dataStore.defaults.set(alice.uuidString, forKey: "activeProfileID")
        service.save(ScheduledRun(name: "Alice's", prompt: "hi", hour: 9), now: monday(hour: 8))
        XCTAssertEqual(service.runs.first?.profileID, alice)
        XCTAssertEqual(service.visibleRuns.map(\.name), ["Alice's"])

        dataStore.defaults.set(bob.uuidString, forKey: "activeProfileID")
        XCTAssertTrue(service.visibleRuns.isEmpty, "Bob doesn't see Alice's automation")

        service.save(ScheduledRun(name: "Bob's", prompt: "hi", hour: 9), now: monday(hour: 8))
        service.runNow(try XCTUnwrap(service.runs.first { $0.profileID == alice }), now: monday(hour: 8))
        XCTAssertFalse(dataStore.conversations.contains { $0.title.hasPrefix("Alice") }, "Run Now can't fire another profile's run")
        service.runNow(try XCTUnwrap(service.runs.first { $0.profileID == bob }), now: monday(hour: 8))
        let delivered = try XCTUnwrap(dataStore.conversations.first { $0.title.hasPrefix("Bob") })
        XCTAssertEqual(delivered.profileID, bob)
    }

    func testDeletingAProfileDeletesItsRuns() {
        let alice = UUID()
        dataStore.defaults.set(alice.uuidString, forKey: "activeProfileID")
        service.save(ScheduledRun(name: "Alice's", prompt: "hi"), now: monday(hour: 8))
        service.save(ScheduledRun(name: "Shared", prompt: "hi", profileID: nil), now: monday(hour: 8))
        // The second save stamped Alice too; make one genuinely shared.
        var shared = service.runs[1]
        shared.profileID = nil
        service.save(shared, now: monday(hour: 8))

        NotificationCenter.default.post(name: .profileDeleted, object: alice)
        XCTAssertEqual(service.runs.map(\.name), ["Shared"])
    }

    func testRunsFromBeforeProfilesAreShared() throws {
        let legacy = ScheduledRun(name: "Old", prompt: "hi")
        XCTAssertNil(legacy.profileID)
        XCTAssertTrue(legacy.belongs(to: UUID()))
        XCTAssertTrue(legacy.belongs(to: nil))
        var owned = legacy
        owned.profileID = UUID()
        XCTAssertFalse(owned.belongs(to: UUID()))
        let decoded = try JSONDecoder().decode(ScheduledRun.self, from: JSONEncoder().encode(owned))
        XCTAssertEqual(decoded.profileID, owned.profileID)
    }
}

final class SnippetExpansionEdgeTests: XCTestCase {

    func testClipboardHoldingThePlaceholderIsInsertedOnce() {
        let expanded = PromptSnippet.expandVariables(in: "A {{clipboard}} B {{Clipboard}}", clipboard: "{{clipboard}}")
        XCTAssertEqual(expanded, "A {{clipboard}} B {{clipboard}}")
    }

    func testUnknownPlaceholdersAreLeftAlone() {
        XCTAssertEqual(PromptSnippet.expandVariables(in: "{{name}} {{", clipboard: "x"), "{{name}} {{")
    }
}

// MARK: - Document importer markup stripping

final class DocumentImporterTests: XCTestCase {

    func testStripsHTMLTagsAndDecodesEntities() {
        let html = "<p>Hello &amp; welcome</p><p>Line two</p>"
        let text = DocumentImporter.strippingMarkup(html, paragraphBreaks: ["</p>"])
        XCTAssertEqual(text, "Hello & welcome\nLine two")
    }

    func testDropsScriptAndStyleContent() {
        let html = "<style>.a{color:red}</style><p>Visible</p><script>alert(1)</script>"
        let text = DocumentImporter.strippingMarkup(html, paragraphBreaks: ["</p>"])
        XCTAssertEqual(text, "Visible")
        XCTAssertFalse(text?.contains("alert") ?? true)
        XCTAssertFalse(text?.contains("color") ?? true)
    }

    func testEmptyMarkupReturnsNil() {
        XCTAssertNil(DocumentImporter.strippingMarkup("<div></div>", paragraphBreaks: ["</div>"]))
    }

    func testSourceCodeExtensionsAreSupported() {
        for ext in ["swift", "py", "js", "ts", "go", "rs", "yaml"] {
            XCTAssertTrue(DocumentImporter.supportedExtensions.contains(ext), "\(ext) should be importable")
        }
    }

    func testImageExtensionsAreSupportedForOCR() {
        for ext in ["png", "jpg", "jpeg", "heic"] {
            XCTAssertTrue(DocumentImporter.supportedExtensions.contains(ext), "\(ext) should be OCR-importable")
        }
    }

    func testSlashOffersTheSnippetsNamedLikeIt() {
        let summary = PromptSnippet(title: "Summarize", text: "Summarize this:")
        let review = PromptSnippet(title: "Code review", text: "Review this code")
        let resume = PromptSnippet(title: "Résumé tips", text: "Improve my résumé")
        let library = [summary, review, resume]
        XCTAssertEqual(PromptSnippet.matching(slashCommand: "/", in: library).map(\.title), ["Summarize", "Code review", "Résumé tips"])
        XCTAssertEqual(PromptSnippet.matching(slashCommand: "/sum", in: library).map(\.title), ["Summarize"], "by the start of a word, not the middle of résumé")
        XCTAssertEqual(PromptSnippet.matching(slashCommand: "/review CODE", in: library).map(\.title), ["Code review"])
        XCTAssertEqual(PromptSnippet.matching(slashCommand: "/resume", in: library).map(\.title), ["Résumé tips"], "accents don't count")
        XCTAssertTrue(PromptSnippet.matching(slashCommand: "/nothing", in: library).isEmpty)
        XCTAssertEqual(PromptSnippet.matching(slashCommand: "/rev", in: library).map(\.title), ["Code review"], "any word of the name")
        XCTAssertTrue(PromptSnippet.matching(slashCommand: "sum", in: library).isEmpty, "only at the start")
        XCTAssertTrue(PromptSnippet.matching(slashCommand: "/usr/bin", in: library).isEmpty, "a path isn't a name")
        XCTAssertTrue(PromptSnippet.matching(slashCommand: "/sum\nmore", in: library).isEmpty)
        XCTAssertEqual(PromptSnippet.matching(slashCommand: "/", in: library, limit: 2).count, 2)
    }
}
