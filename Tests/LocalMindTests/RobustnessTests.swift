//
//  RobustnessTests.swift
//  LocalMindTests
//
//  Hostile and degenerate inputs across the data layer.
//
//  The app reads files it wrote on a previous version, text extracted from
//  arbitrary documents, and JSON produced by third-party MCP servers and by
//  models. None of that is guaranteed well-formed, and the failure mode that
//  matters is losing a user's history — so the bias here is "degrade, don't
//  crash, and never silently delete".
//

import XCTest
@testable import LocalMind

final class StoreRobustnessTests: XCTestCase {

    private var testDir: URL!
    private var store: DataStore!

    override func setUp() {
        super.setUp()
        testDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalMindRobust-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: testDir, withIntermediateDirectories: true)
        store = DataStore(baseDirectoryOverride: testDir)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: testDir)
        super.tearDown()
    }

    private var conversationsDir: URL {
        testDir.appendingPathComponent("conversations")
    }

    private func saved(_ title: String, _ text: String) -> Conversation {
        var convo = Conversation(title: title)
        convo.messages.append(ChatMessage(role: .user, content: text))
        store.saveConversation(convo)
        return convo
    }

    // MARK: - Corrupt and unreadable files

    func testCorruptFileDoesNotPreventLoadingTheRest() throws {
        let good = saved("Good", "readable content")

        // A truncated write, the shape a crash mid-save would leave behind.
        try "{ this is not json".write(
            to: conversationsDir.appendingPathComponent("\(UUID().uuidString).json"),
            atomically: true, encoding: .utf8
        )

        let reloaded = DataStore(baseDirectoryOverride: testDir, defaults: store.defaults)
        XCTAssertTrue(reloaded.conversations.contains { $0.id == good.id },
                      "one unreadable file must not cost the user everything else")
    }

    func testEmptyAndStrayFilesAreIgnored() throws {
        let good = saved("Good", "content")
        try Data().write(to: conversationsDir.appendingPathComponent("\(UUID().uuidString).json"))
        try "not ours".write(to: conversationsDir.appendingPathComponent("README.txt"),
                             atomically: true, encoding: .utf8)

        let reloaded = DataStore(baseDirectoryOverride: testDir, defaults: store.defaults)
        XCTAssertTrue(reloaded.conversations.contains { $0.id == good.id })
    }

    func testGarbageGzipIsSkippedNotFatal() throws {
        _ = saved("Good", "content")
        // A .json.gz whose bytes aren't valid zlib.
        try Data([0x1f, 0x8b, 0x00, 0x01, 0x02, 0x03]).write(
            to: conversationsDir.appendingPathComponent("\(UUID().uuidString).json.gz")
        )
        let reloaded = DataStore(baseDirectoryOverride: testDir, defaults: store.defaults)
        XCTAssertEqual(reloaded.conversations.count, 1)
    }

    // MARK: - Large and unusual content

    func testLargeConversationCompressesAndRoundTrips() {
        // Past the 50KB threshold, so it takes the gzip path.
        let paragraph = String(repeating: "The quick brown fox jumps over the lazy dog. ", count: 40)
        var convo = Conversation(title: "Big")
        for index in 0..<80 {
            convo.messages.append(ChatMessage(role: index.isMultiple(of: 2) ? .user : .assistant,
                                              content: paragraph))
        }
        store.saveConversation(convo)

        let reloaded = DataStore(baseDirectoryOverride: testDir, defaults: store.defaults)
        let restored = reloaded.conversations.first { $0.id == convo.id }
        XCTAssertEqual(restored?.messages.count, 80)
        XCTAssertEqual(restored?.messages.last?.content, paragraph, "compression must be lossless")
    }

    func testUnicodeSurvivesAndIsSearchable() {
        let text = "emoji 🧠🚀 · CJK 日本語のテキスト · Cyrillic Привет · RTL مرحبا · combining é vs é"
        let convo = saved("Unicode", text)

        let reloaded = DataStore(baseDirectoryOverride: testDir, defaults: store.defaults)
        XCTAssertEqual(reloaded.conversations.first { $0.id == convo.id }?.messages.first?.content, text)

        XCTAssertFalse(store.searchConversations(query: "日本語").isEmpty)
        XCTAssertFalse(store.searchConversations(query: "Привет").isEmpty)
        XCTAssertFalse(store.searchConversations(query: "🚀").isEmpty)
    }

    func testSearchTermsAreSplitOnAnyWhitespace() {
        let convo = saved("Job hunt", "I updated my résumé and the cover letter today.")
        XCTAssertEqual(store.searchConversations(query: "RÉSUMÉ\tcover\nletter").map(\.id), [convo.id])
        XCTAssertEqual(store.searchSnippet(for: convo, query: " résumé"), "I updated my résumé and the cover letter today.")
    }

    /// The last search is kept for redraws; it mustn't outlive a change.
    func testARepeatedSearchSeesWhatChanged() {
        let first = saved("Trip", "Kyoto in spring")
        XCTAssertEqual(store.searchConversations(query: "kyoto").map(\.id), [first.id])
        XCTAssertEqual(store.searchConversations(query: "kyoto").map(\.id), [first.id])

        let second = saved("Food", "Where to eat in Kyoto")
        XCTAssertEqual(Set(store.searchConversations(query: "kyoto").map(\.id)), [first.id, second.id])

        store.deleteConversation(first)
        XCTAssertEqual(store.searchConversations(query: "kyoto").map(\.id), [second.id])

        store.renameConversation(second, to: "Osaka")
        XCTAssertEqual(store.searchConversations(query: "kyoto").first?.title, "Osaka")
    }

    func testSearchTermsWithRegexMetacharactersAreLiteral() {
        _ = saved("Regexy", "cost is $5.00 (approx) [see notes] a+b")
        // These must be treated as text, not patterns — and must not throw.
        XCTAssertFalse(store.searchConversations(query: "$5.00").isEmpty)
        XCTAssertFalse(store.searchConversations(query: "(approx)").isEmpty)
        XCTAssertFalse(store.searchConversations(query: "a+b").isEmpty)
        XCTAssertTrue(store.searchConversations(query: ".*").isEmpty, "a wildcard must not match everything")
    }

    func testEmptyAndWhitespaceQueriesReturnNothing() {
        _ = saved("Something", "content")
        XCTAssertTrue(store.searchConversations(query: "").isEmpty)
        XCTAssertTrue(store.searchConversations(query: "   ").isEmpty)
        XCTAssertTrue(store.searchConversations(query: "\n\t").isEmpty)
    }

    // MARK: - Tags

    func testTagsRejectJunkAndDeduplicate() {
        let convo = saved("Tagged", "x")
        store.setTags(["  ", "", "Work", "work", "WORK  ", "  spaced  "], for: convo)
        let stored = store.conversations.first { $0.id == convo.id }
        XCTAssertEqual(stored?.tags, ["work", "spaced"])
    }

    func testTagWithUnicodeIsPreserved() {
        let convo = saved("Tagged", "x")
        store.setTags(["日本語", "🚀launch"], for: convo)
        XCTAssertEqual(store.conversations.first { $0.id == convo.id }?.tags.count, 2)
    }

    // MARK: - Search snippets

    func testSearchSnippetShowsTheMatchInContext() throws {
        let text = String(repeating: "padding ", count: 20) + "the Kyoto itinerary" + String(repeating: " more", count: 20)
        let convo = saved("Notes", text)
        let snippet = try XCTUnwrap(store.searchSnippet(for: convo, query: "kyoto"))
        XCTAssertTrue(snippet.contains("Kyoto"))
        XCTAssertTrue(snippet.hasPrefix("…"))
        XCTAssertTrue(snippet.hasSuffix("…"))
    }

    func testSearchSnippetAtTheStartHasNoLeadingEllipsis() throws {
        let convo = saved("Short", "Kyoto first")
        XCTAssertEqual(store.searchSnippet(for: convo, query: "kyoto"), "Kyoto first")
    }

    func testSearchSnippetFallsBackToALaterWord() {
        // "trip" is only in the title; the chat was found by "kyoto" too.
        let convo = saved("Trip", "Kyoto first")
        XCTAssertEqual(store.searchSnippet(for: convo, query: "trip kyoto"), "Kyoto first")
        XCTAssertNil(store.searchSnippet(for: convo, query: "trip"))
    }

    func testSearchSnippetLeavesOutMarkdown() {
        let convo = saved("Trip", "Start in **Kyoto**, then [Nara](https://nara.jp).")
        XCTAssertEqual(store.searchSnippet(for: convo, query: "kyoto"), "Start in Kyoto, then Nara (https://nara.jp).")
    }

    func testSearchSnippetShowsATablesCells() {
        let convo = saved("Prices", "| Size | Price |\n|:--|--:|\n| Small | $4 |\n| Medium | -5 |")
        XCTAssertEqual(store.searchSnippet(for: convo, query: "medium"), "Size · Price · Small · $4 · Medium · -5")
    }

    func testSearchSnippetLeavesOutTheMarksOfLists() {
        let convo = saved("Trip", "- [x] Book the train\n- [ ] Pack\n\n> A quoted remark\n\n## Costs")
        XCTAssertEqual(store.searchSnippet(for: convo, query: "quoted"), "☑ Book the train ☐ Pack A quoted remark Costs")

        let code = saved("Code", "Run it:\n\n```swift\nprint(1)\n```")
        XCTAssertEqual(store.searchSnippet(for: code, query: "swift")?.contains("swift"), true)
    }

    func testAComparisonStartsWithAnotherModel() {
        XCTAssertEqual(ModelComparisonRequest.firstChoice(among: ["a", "b"], answeredBy: "a"), "b")
        XCTAssertEqual(ModelComparisonRequest.firstChoice(among: ["a", "b"], answeredBy: "b"), "a")
        XCTAssertEqual(ModelComparisonRequest.firstChoice(among: ["a"], answeredBy: "a"), "a")
        XCTAssertEqual(ModelComparisonRequest.firstChoice(among: [], answeredBy: nil), "")
    }

    func testSearchSnippetSurvivesTextThatChangesWhenLowercased() {
        // Dotted capital I lowercases to two scalars; offsets taken from a
        // lowercased copy used to be applied to the original.
        let convo = saved("Turkish", String(repeating: "İ", count: 120) + " Ankara")
        XCTAssertNotNil(store.searchSnippet(for: convo, query: "ankara"))
    }

    func testSnippetHighlightLandsOnTheMatch() throws {
        // The sidebar highlighted the snippet the same broken way: positions
        // from a lowercased copy. The snippet above, drawn, would have trapped.
        let convo = saved("Turkish", String(repeating: "İ", count: 120) + " Ankara")
        let snippet = try XCTUnwrap(store.searchSnippet(for: convo, query: "ankara"))
        let range = try XCTUnwrap(SearchSnippetView.highlight(in: snippet, term: "ankara"))
        XCTAssertEqual(String(Array(snippet)[range]), "Ankara")

        XCTAssertEqual(SearchSnippetView.highlight(in: "İİİİ x", term: "x"), 5..<6)
        XCTAssertEqual(SearchSnippetView.highlight(in: "İstanbul trip", term: "TRIP plans"), 9..<13,
                       "the first term of the query, ignoring case")
        XCTAssertEqual(SearchSnippetView.highlight(in: "Kyoto first", term: "trip kyoto"), 0..<5)
        XCTAssertNil(SearchSnippetView.highlight(in: "nothing here", term: "kyoto"))
        XCTAssertNil(SearchSnippetView.highlight(in: "anything", term: "   "))
    }

    // MARK: - Import

    func testImportRejectsGarbageWithoutThrowing() {
        XCTAssertEqual(store.importConversations(from: Data("nonsense".utf8)), 0)
        XCTAssertEqual(store.importConversations(from: Data()), 0)
        XCTAssertEqual(store.importAgents(from: Data("[1,2,3]".utf8)), 0)
        XCTAssertEqual(store.importPipelines(from: Data("{}".utf8)), 0)
    }

    func testImportingTheSameConversationTwiceDoesNotDuplicate() throws {
        var convo = Conversation(title: "Imported")
        convo.messages.append(ChatMessage(role: .user, content: "hello"))
        let data = try JSONEncoder().encode([convo])

        XCTAssertEqual(store.importConversations(from: data), 1)
        let afterFirst = store.conversations.count
        // Re-importing an unchanged export is a no-op, not a second copy.
        _ = store.importConversations(from: data)
        XCTAssertEqual(store.conversations.count, afterFirst)
    }

    func testAChatPickedTwiceComesInOnceAndNewest() throws {
        var older = Conversation(title: "Draft")
        older.messages.append(ChatMessage(role: .user, content: "hello"))
        var newer = older
        newer.title = "Final"
        newer.updatedAt = older.updatedAt.addingTimeInterval(60)
        let before = store.conversations.count
        XCTAssertEqual(store.importConversations([older, newer, older]), 1)
        XCTAssertEqual(store.conversations.count, before + 1)
        XCTAssertEqual(store.conversations.first { $0.id == older.id }?.title, "Final")
    }

    func testThousandsOfChatsImportAtOnce() {
        let chats = (0..<3_000).map { index in
            Conversation(title: "Chat \(index)", messages: [ChatMessage(role: .user, content: "Question \(index)")])
        }
        let start = Date()
        XCTAssertEqual(store.importConversations(chats), 3_000)
        XCTAssertEqual(store.importConversations(chats), 0)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
    }

    func testASingleChatExportWithISODatesImports() throws {
        // The chat menu's "Export as JSON" writes ISO 8601 dates; import
        // used to reject them, so those exports could never come back.
        var convo = Conversation(title: "From the chat menu")
        convo.messages.append(ChatMessage(role: .user, content: "hello"))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(convo)

        XCTAssertNotNil(ExportedList<Conversation>(data))
        XCTAssertEqual(store.importConversations(from: data), 1)
        XCTAssertEqual(store.conversations.first { $0.id == convo.id }?.messages.first?.content, "hello")
    }

    func testAChatFromAnotherMacJoinsTheActiveProfile() throws {
        var convo = Conversation(title: "Elsewhere")
        convo.messages.append(ChatMessage(role: .user, content: "hi"))
        convo.profileID = UUID() // a profile that doesn't exist on this Mac
        _ = store.importConversations(from: try JSONEncoder().encode([convo]))

        XCTAssertTrue(store.conversationsForActiveProfile().contains { $0.id == convo.id },
                      "an imported chat must be visible, not owned by an unknown profile")
    }

    func testAChatFromAnotherProfileHereJoinsTheImporter() throws {
        let other = UUID(), me = UUID()
        let profiles = testDir.appendingPathComponent("profiles", isDirectory: true)
        try FileManager.default.createDirectory(at: profiles, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: profiles.appendingPathComponent("\(other.uuidString).json"))
        store.defaults.set(me.uuidString, forKey: "activeProfileID")

        var convo = Conversation(title: "Theirs")
        convo.messages.append(ChatMessage(role: .user, content: "hi"))
        convo.profileID = other
        _ = store.importConversations(from: try JSONEncoder().encode([convo]))

        XCTAssertEqual(store.conversations.first { $0.id == convo.id }?.profileID, me,
                       "a chat imported in this profile shows up in it")
    }

    func testAChatSomeoneElseHereHasIsImportedAsOnesOwnOnce() throws {
        let other = UUID(), me = UUID()
        store.defaults.set(other.uuidString, forKey: "activeProfileID")
        let theirs = saved("Trip", "Where to?")
        let data = try JSONEncoder().encode([theirs])

        store.defaults.set(me.uuidString, forKey: "activeProfileID")
        XCTAssertEqual(store.importConversations(from: data), 1)
        XCTAssertEqual(store.conversationsForActiveProfile().map(\.title), ["Trip"])
        XCTAssertEqual(store.conversations.first { $0.id == theirs.id }?.profileID, other)
        XCTAssertEqual(store.importConversations(from: data), 0, "a second import adds nothing")
    }

    func testAnImportedChatOfAnUnknownProjectOrToolIsListed() throws {
        var convo = Conversation(title: "Elsewhere", customToolID: "Translator", projectID: UUID())
        convo.messages.append(ChatMessage(role: .user, content: "hi"))
        _ = store.importConversations(from: try JSONEncoder().encode([convo]))
        XCTAssertTrue(store.conversationsForSelection(.chat).contains { $0.id == convo.id })
    }

    // MARK: - Custom tools

    func testAToolWithASlashInItsNameIsKept() {
        store.saveCustomTool(CustomTool(name: "Q/A", icon: "hammer", systemPrompt: "Answer briefly."))
        store.saveCustomTool(CustomTool(name: "Editor", icon: "pencil", systemPrompt: "Edit."))
        let relaunched = DataStore(baseDirectoryOverride: testDir)
        XCTAssertEqual(relaunched.customTools.map(\.name), ["Editor", "Q/A"])

        relaunched.deleteCustomTool(relaunched.customTools[1])
        XCTAssertEqual(DataStore(baseDirectoryOverride: testDir).customTools.map(\.name), ["Editor"])
    }

    func testDeletingAToolMovesItsChatsToChats() {
        let tool = CustomTool(name: "Translator", icon: "globe", systemPrompt: "Translate.")
        store.saveCustomTool(tool)
        var convo = Conversation(title: "Menu", customToolID: tool.id)
        convo.messages.append(ChatMessage(role: .user, content: "Speisekarte"))
        store.saveConversation(convo)
        XCTAssertFalse(store.conversationsForSelection(.chat).contains { $0.id == convo.id })

        store.deleteCustomTool(tool)
        XCTAssertTrue(store.conversationsForSelection(.chat).contains { $0.id == convo.id })
    }

    func testRenamingAToolTakesItsChatsAlong() throws {
        let old = CustomTool(name: "translator", icon: "globe", systemPrompt: "Translate.")
        store.saveCustomTool(old)
        store.saveCustomTool(CustomTool(name: "Cook", icon: "leaf", systemPrompt: "Cook."))
        var convo = Conversation(title: "Menu", customToolID: old.id)
        convo.messages.append(ChatMessage(role: .user, content: "Speisekarte"))
        store.saveConversation(convo)

        // The same file, on a disk that doesn't tell the cases apart.
        var new = old
        new.name = "Translator"
        let before = store.customTools
        store.renameCustomTool(old, to: new)
        XCTAssertEqual(store.customTools.map(\.name), ["Cook", "Translator"])
        XCTAssertEqual(DataStore.newName(of: old.id, from: before, to: store.customTools), "Translator")
        XCTAssertEqual(store.conversationsForSelection(.customTool("Translator")).map(\.id), [convo.id])

        // An answer that began before is saved with the old name.
        var newest = new
        newest.name = "Dolmetscher"
        store.renameCustomTool(new, to: newest)
        convo.messages.append(ChatMessage(role: .assistant, content: "Menu"))
        store.saveConversation(convo)
        XCTAssertEqual(store.conversationsForSelection(.customTool("Dolmetscher")).map(\.messages.count), [2])

        DataStore.waitForPendingSaves()
        let relaunched = DataStore(baseDirectoryOverride: testDir)
        XCTAssertEqual(relaunched.customTools.map(\.name), ["Cook", "Dolmetscher"])
        XCTAssertEqual(relaunched.conversations.first?.customToolID, "Dolmetscher")
    }

    func testAChatIsInOneListOnly() throws {
        let tool = CustomTool(name: "Cook", icon: "leaf", systemPrompt: "Cook.")
        store.saveCustomTool(tool)
        let project = Project(name: "House")
        store.saveProject(project)
        let chat = saved("Dinner", "Rice and peas")
        func lists() -> [SidebarSelection] {
            [.chat, .customTool(tool.id), .project(project.id)].filter { list in
                store.conversationsForSelection(list).contains { $0.id == chat.id }
            }
        }
        for list in [SidebarSelection.chat, .customTool(tool.id), .project(project.id)] {
            XCTAssertEqual(SidebarSelection(for: list.newConversation()), list)
        }
        store.moveConversation(chat, to: .customTool(tool.id))
        XCTAssertEqual(lists(), [.customTool(tool.id)])
        store.moveConversation(chat, to: .project(project.id))
        XCTAssertEqual(lists(), [.project(project.id)])
        store.moveConversation(chat, to: .customTool(tool.id))
        XCTAssertEqual(lists(), [.customTool(tool.id)])
        store.moveConversation(chat, toProject: nil)
        XCTAssertEqual(lists(), [.chat])
    }

    func testADeletedToolHasNoNewName() {
        let tools = CustomTool.starters(language: "German")
        XCTAssertNil(DataStore.newName(of: "Cook", from: tools, to: tools.filter { $0.name != "Cook" }))
        XCTAssertTrue(tools[0].systemPrompt.contains("German"))
        let english = Locale(identifier: "en")
        XCTAssertEqual(CustomTool.languageName("en-US", in: english), "English")
        XCTAssertEqual(CustomTool.languageName("bg", in: english), "Bulgarian")
        XCTAssertTrue(CustomTool.languageName("zh-Hant-TW", in: english).contains("Traditional"))
        for tool in tools { XCTAssertTrue(IconPicker.choices.contains { $0.symbol == tool.icon }, tool.icon) }
    }

    func testDecodeRejectsNonExports() {
        XCTAssertNil(ExportedList<Conversation>(Data("{\"a\":1}".utf8)))
        XCTAssertEqual(ExportedList<Conversation>(Data("[]".utf8))?.items.count, 0)
    }

    // MARK: - Deletion

    func testDeletingAChatDropsItsUnsentDraft() {
        let convo = saved("Draft", "x")
        store.defaults.set("half-typed secret", forKey: DataStore.draftKey(for: convo.id))
        store.deleteConversation(convo)
        XCTAssertNil(store.defaults.string(forKey: DataStore.draftKey(for: convo.id)))
    }

    func testClearingAllHistoryDropsEveryDraft() {
        let a = saved("A", "x")
        let b = saved("B", "y")
        store.defaults.set("one", forKey: DataStore.draftKey(for: a.id))
        store.defaults.set("two", forKey: DataStore.draftKey(for: b.id))
        store.deleteAllConversations()
        XCTAssertNil(store.defaults.string(forKey: DataStore.draftKey(for: a.id)))
        XCTAssertNil(store.defaults.string(forKey: DataStore.draftKey(for: b.id)))
    }

    func testDeleteRemovesBothPlainAndCompressedFiles() throws {
        let paragraph = String(repeating: "compress me ", count: 6000)
        var convo = Conversation(title: "Big")
        convo.messages.append(ChatMessage(role: .user, content: paragraph))
        store.saveConversation(convo)
        store.deleteConversation(convo)
        DataStore.waitForPendingSaves()

        let remaining = try FileManager.default.contentsOfDirectory(at: conversationsDir, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.contains(convo.id.uuidString) }
        XCTAssertTrue(remaining.isEmpty, "neither the .json nor the .json.gz may be left behind")
    }
}

// MARK: - Chunking and retrieval edges

final class RetrievalRobustnessTests: XCTestCase {

    func testChunkerHandlesDegenerateInput() {
        XCTAssertTrue(EmbeddingService.chunk("").isEmpty)
        XCTAssertTrue(EmbeddingService.chunk("   \n\n\t  ").isEmpty)
        XCTAssertEqual(EmbeddingService.chunk("one").count, 1)
    }

    func testChunkerHandlesTextWithNoParagraphBreaks() {
        let wall = String(repeating: "word ", count: 2000)
        let chunks = EmbeddingService.chunk(wall, maxChars: 500, overlapChars: 50)
        XCTAssertGreaterThan(chunks.count, 1)
        XCTAssertTrue(chunks.allSatisfy { !$0.isEmpty })
    }

    func testChunkerPreservesUnicodeBoundaries() {
        // Slicing by character offsets must not split a grapheme cluster.
        let text = String(repeating: "👨‍👩‍👧‍👦 家族 ", count: 200)
        let chunks = EmbeddingService.chunk(text, maxChars: 120, overlapChars: 20)
        XCTAssertFalse(chunks.isEmpty)
        XCTAssertTrue(chunks.joined().contains("家族"))
    }

    func testStitchUndoesOverlapSoRebuildsDontCompound() {
        let chunks = EmbeddingService.chunk(
            (0..<12).map { "Paragraph number \($0) with some filler text to push length." }.joined(separator: "\n\n"),
            maxChars: 200, overlapChars: 40
        )
        XCTAssertGreaterThan(chunks.count, 1)

        let stitched = KnowledgeBaseStore.stitch(chunks)
        // Re-chunking the stitched text must not grow without bound, which is
        // what happens if the carried context is folded back in each time.
        let rechunked = EmbeddingService.chunk(stitched, maxChars: 200, overlapChars: 40)
        XCTAssertLessThanOrEqual(rechunked.count, chunks.count + 1)
    }

    func testLexicalIndexHandlesEmptyAndSymbolOnlyText() {
        let index = LexicalIndex(documents: [(UUID(), ""), (UUID(), "!!! ??? ***")])
        XCTAssertTrue(index.scores(for: "anything").isEmpty)
    }

    func testLexicalIndexIsCaseInsensitive() {
        let id = UUID()
        let index = LexicalIndex(documents: [(id, "Deployment FAILED with ERROR")])
        XCTAssertNotNil(index.scores(for: "error")[id])
        XCTAssertNotNil(index.scores(for: "ERROR")[id])
    }

    func testCosineHandlesDegenerateVectors() {
        XCTAssertEqual(EmbeddingService.cosineSimilarity([], []), 0)
        XCTAssertEqual(EmbeddingService.cosineSimilarity([0, 0, 0], [1, 1, 1]), 0)
        XCTAssertEqual(EmbeddingService.cosineSimilarity([1, 2], [1, 2, 3]), 0)
    }
}

// MARK: - Message and tool-run edges

final class MessageRobustnessTests: XCTestCase {

    func testToolRunToleratesHostileArguments() {
        // Whatever a model emits, the transcript has to render something and
        // must never crash — malformed JSON falls back to the raw string.
        let hostile = ["", "{", "null", "[]", "\"just a string\"",
                       String(repeating: "{\"a\":", count: 200), "🚀", "{\"a\": NaN}"]
        for arguments in hostile {
            let run = ToolRun(name: "t", arguments: arguments, result: "r")
            let formatted = run.formattedArguments
            if arguments.isEmpty {
                XCTAssertTrue(formatted.isEmpty)
            } else {
                XCTAssertFalse(formatted.isEmpty, "should render something for: \(arguments.prefix(20))")
            }
        }
    }

    func testThinkBlockEdgeCases() {
        XCTAssertEqual("".strippingThinkBlocks, "")
        XCTAssertEqual("<think></think>".strippingThinkBlocks, "")
        XCTAssertEqual("<think>only thinking".strippingThinkBlocks, "")
        XCTAssertEqual("</think>orphan close".strippingThinkBlocks, "</think>orphan close")
        // Nested-looking markers shouldn't lose the answer.
        XCTAssertTrue("<think>a<think>b</think>answer".strippingThinkBlocks.contains("answer"))
    }

    func testContextSelectionAlwaysKeepsTheNewestMessage() {
        let huge = ChatMessage(role: .user, content: String(repeating: "x", count: 100_000))
        let selection = ChatGenerationService.selectContext(messages: [huge], maxMessages: 10, tokenBudget: 10)
        XCTAssertEqual(selection.included.count, 1, "sending nothing is worse than sending one truncated message")
    }

    func testContextSelectionWithNoMessages() {
        let selection = ChatGenerationService.selectContext(messages: [], maxMessages: 10, tokenBudget: 1000)
        XCTAssertTrue(selection.included.isEmpty)
        XCTAssertEqual(selection.excludedCount, 0)
    }

    /// Counted with the tokenizers of Qwen 3, Gemma 3, Mistral NeMo,
    /// DeepSeek V3 and Llama 3.1: the second highest of the five.
    func testTokenEstimatesAreCloseToRealTokenizers() {
        let counted: [(String, Int)] = [
            ("The cat sat on the mat", 6),
            ("""
             The library opens at nine and closes at six. On Fridays it stays open until eight, and the reading room \
             upstairs can be booked for meetings by anyone who has a card.
             """, 35),
            ("Die Bibliothek öffnet um neun Uhr und schließt um sechs, freitags bleibt sie länger geöffnet.", 29),
            ("let total = items.map(\\.price).reduce(0, +)\nguard total > 0 else { return nil }", 25),
            ("id,city,date,amount\n4821,Sofia,2024-03-14,199.90\n7730,Varna,2024-11-02,45.10", 57),
            ("Здравейте как мога да ви помогна днес", 15),
            ("Καλημέρα σας, πώς είστε σήμερα;", 18),
            ("मुझे मौसम के बारे में बताओ", 16),
            ("我今天去商店买了很多水果和蔬菜", 14),
            ("東京タワーに行きました", 6),
            ("오늘 날씨가 정말 좋네요", 9)
        ]
        for (text, tokens) in counted {
            let estimate = TokenEstimator.estimate(text)
            XCTAssertLessThanOrEqual(abs(estimate - tokens), max(2, tokens * 3 / 10), "\(estimate), not \(tokens): \(text)")
        }
        XCTAssertEqual(TokenEstimator.estimate("e\u{301}te\u{301}"), TokenEstimator.estimate("\u{E9}t\u{E9}"),
                       "however the accents are written")
    }

    func testTheChatTokenCountFollowsItsMessages() {
        let counter = ConversationTokenCounter()
        var messages = [ChatMessage(role: .user, content: "How do I sort a list in Python?")]
        XCTAssertEqual(counter.tokens(in: messages), TokenEstimator.estimate("How do I sort a list in Python?"))
        messages.append(ChatMessage(role: .assistant, content: "Use sorted(items)."))
        XCTAssertEqual(counter.tokens(in: messages), TokenEstimator.estimate("How do I sort a list in Python?") + TokenEstimator.estimate("Use sorted(items)."))
        messages[1].content = "Call sorted(items), or items.sort() to sort in place."
        XCTAssertEqual(counter.tokens(in: messages), TokenEstimator.estimate("How do I sort a list in Python?") + TokenEstimator.estimate("Call sorted(items), or items.sort() to sort in place."))
        XCTAssertEqual(counter.tokens(in: []), 0)
    }

    func testTokenEstimatorHandlesExtremes() {
        XCTAssertEqual(TokenEstimator.estimate(""), 0)
        XCTAssertGreaterThan(TokenEstimator.estimate("🚀🚀🚀"), 0)
        XCTAssertGreaterThan(TokenEstimator.estimate(String(repeating: "a", count: 10_000)), 0)
    }
}

final class MemoryPressureTransitionTests: XCTestCase {

    func testOnlyARiseIsAnnounced() {
        var result = MemoryPressureMonitor.transition(from: .normal, event: .warning)
        XCTAssertEqual(result.level, .warning)
        XCTAssertTrue(result.announce)

        result = MemoryPressureMonitor.transition(from: .warning, event: .warning)
        XCTAssertFalse(result.announce, "a repeat warning shouldn't notify again")

        result = MemoryPressureMonitor.transition(from: .warning, event: .critical)
        XCTAssertEqual(result.level, .critical)
        XCTAssertTrue(result.announce)
    }

    func testRecoveryClearsThePressure() {
        let result = MemoryPressureMonitor.transition(from: .critical, event: .normal)
        XCTAssertEqual(result.level, .normal)
        XCTAssertFalse(result.announce)
    }
}

/// A damaged single-file store is moved aside, not overwritten by the next save.
final class UnreadableFileTests: XCTestCase {

    private var dir: URL!

    override func setUp() {
        super.setUp()
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalMindTests-unreadable-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        ChatMemoryStore.waitForPendingSaves()
        try? FileManager.default.removeItem(at: dir)
        super.tearDown()
    }

    private func asideCopies(of url: URL) -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.lastPathComponent.hasPrefix(url.lastPathComponent + ".unreadable-") }
    }

    @MainActor
    func testDamagedMemoryFileIsKeptAside() throws {
        let url = dir.appendingPathComponent("memory.json")
        let garbage = Data("{ not json".utf8)
        try garbage.write(to: url)

        let store = ChatMemoryStore(fileURLOverride: url)
        XCTAssertTrue(store.entries.isEmpty)

        let copies = asideCopies(of: url)
        XCTAssertEqual(copies.count, 1)
        XCTAssertEqual(try Data(contentsOf: copies[0]), garbage)
    }

    /// A folder in its place can't be opened as a file, like one without
    /// permission to read it.
    @MainActor
    func testADocumentLibraryThatCannotBeOpenedIsKeptAside() async throws {
        let url = dir.appendingPathComponent("knowledge-base.json")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)

        let store = KnowledgeBaseStore(directoryOverride: dir)
        XCTAssertTrue(store.documents.isEmpty)
        XCTAssertEqual(asideCopies(of: url).count, 1)
    }

    func testSecondFailureDoesNotReplaceFirstCopy() throws {
        let url = dir.appendingPathComponent("runs.json")
        let when = Date(timeIntervalSince1970: 1_700_000_000)
        struct Damaged: Error {}

        try Data("first".utf8).write(to: url)
        let first = try XCTUnwrap(UnreadableFile.setAside(url, error: Damaged(), at: when))
        try Data("second".utf8).write(to: url)
        let second = try XCTUnwrap(UnreadableFile.setAside(url, error: Damaged(), at: when))

        XCTAssertNotEqual(first, second)
        XCTAssertEqual(try Data(contentsOf: first), Data("first".utf8))
        XCTAssertEqual(try Data(contentsOf: second), Data("second".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }
}

final class SaveFailureReporterTests: XCTestCase {
    func testFirstFailureShowsAndRepeatsWaitForTheQuietPeriod() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertTrue(SaveFailureReporter.shouldShow(lastShown: nil, now: start))
        XCTAssertFalse(SaveFailureReporter.shouldShow(lastShown: start, now: start.addingTimeInterval(30)))
        XCTAssertTrue(SaveFailureReporter.shouldShow(
            lastShown: start, now: start.addingTimeInterval(SaveFailureReporter.quietPeriod)))
    }
}

final class LatestTicketTests: XCTestCase {
    func testOnlyTheNewestTicketIsLatest() {
        let tickets = LatestTicket()
        let first = tickets.issue()
        XCTAssertTrue(tickets.isLatest(first))
        let second = tickets.issue()
        XCTAssertFalse(tickets.isLatest(first))
        XCTAssertTrue(tickets.isLatest(second))
    }
}

final class KeyedLatestTicketTests: XCTestCase {
    func testKeysAreIndependentAndOnlyTheNewestClaims() {
        let tickets = KeyedLatestTicket<String>()
        let a1 = tickets.issue(for: "a")
        let b1 = tickets.issue(for: "b")
        let a2 = tickets.issue(for: "a")
        XCTAssertFalse(tickets.claimIfLatest(a1, for: "a"))
        XCTAssertTrue(tickets.claimIfLatest(b1, for: "b"))
        XCTAssertTrue(tickets.claimIfLatest(a2, for: "a"))
        // Claimed once; a later save of the same file starts afresh.
        XCTAssertTrue(tickets.claimIfLatest(tickets.issue(for: "a"), for: "a"))
    }

    func testAnEarlierVersionIsToldByItsFirstDifferentMessage() {
        let question = ChatMessage(role: .user, content: "Where do herons nest")
        let answer = ChatMessage(role: .assistant, content: "In trees.")
        let more = ChatMessage(role: .user, content: "And in winter?")
        let version = ConversationBranch(label: "Before edit", messages: [question, answer, more, answer])

        let edited = ChatMessage(role: .user, content: "Where do herons nest now")
        XCTAssertEqual(version.tellingMessage(besides: [edited, answer])?.id, question.id)
        // Cut short after the first answer.
        XCTAssertEqual(version.tellingMessage(besides: [question, answer])?.id, more.id)
        // Nothing in it is different.
        XCTAssertEqual(version.tellingMessage(besides: version.messages)?.id, answer.id)
        XCTAssertNil(ConversationBranch(label: "Empty", messages: []).tellingMessage(besides: [question]))
    }
}
