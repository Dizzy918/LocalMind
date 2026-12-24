//
//  ConversationTests.swift
//  LocalMindTests
//
//  Tests for Conversation and ChatMessage model logic.
//

import XCTest
import SwiftUI
@testable import LocalMind

final class ConversationTests: XCTestCase {

    func testNewConversationHasDefaults() {
        let conversation = Conversation()
        XCTAssertEqual(conversation.title, "New Conversation")
        XCTAssertEqual(conversation.toolType, .chat)
        XCTAssertNil(conversation.emoji)
        XCTAssertNil(conversation.customToolID)
        XCTAssertTrue(conversation.messages.isEmpty)
        XCTAssertEqual(conversation.createdAt, conversation.updatedAt)
    }

    func testUpdateTitleIfNeededUsesFirstUserMessage() {
        var conversation = Conversation()
        conversation.messages.append(ChatMessage(role: .user, content: "How do I deploy a Vapor app?"))
        conversation.updateTitleIfNeeded()

        XCTAssertEqual(conversation.title, "How do I deploy a Vapor app?")
    }

    func testUpdateTitleIfNeededTruncatesLongMessages() {
        var conversation = Conversation()
        let longContent = String(repeating: "a", count: 100)
        conversation.messages.append(ChatMessage(role: .user, content: longContent))
        conversation.updateTitleIfNeeded()

        XCTAssertTrue(conversation.title.hasSuffix("..."))
        XCTAssertLessThanOrEqual(conversation.title.count, 53)
    }

    func testUpdateTitleIfNeededKeepsTheTitleOnOneLine() {
        var conversation = Conversation()
        conversation.messages.append(ChatMessage(role: .user, content: "\n\n  Fix this:\n\tlet x = 1  \n"))
        conversation.updateTitleIfNeeded()

        XCTAssertEqual(conversation.title, "Fix this: let x = 1")
    }

    func testAFileOnlyMessageIsTitledAfterTheFile() {
        let files = [ComposerAttachment(name: "Q3 report.pdf", fullText: "Revenue"), ComposerAttachment(name: "notes.txt", fullText: "x")]
        XCTAssertEqual(Conversation.provisionalTitle(from: ComposerAttachment.message(text: "", attachments: files)), "Q3 report.pdf, notes.txt")
        XCTAssertEqual(Conversation.provisionalTitle(from: ComposerAttachment.message(text: "Sum up", attachments: files)), "Sum up")
    }

    func testMessageTimesNameTheDayOnlyWhenItIsntToday() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 15))!
        let earlierToday = calendar.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 9, minute: 5))!
        let spring = calendar.date(from: DateComponents(year: 2026, month: 3, day: 3, hour: 9))!
        let longAgo = calendar.date(from: DateComponents(year: 2020, month: 3, day: 3, hour: 9))!
        XCTAssertEqual(MessageBubble.timeLabel(for: earlierToday, now: now, calendar: calendar),
                       earlierToday.formatted(date: .omitted, time: .shortened))
        XCTAssertFalse(MessageBubble.timeLabel(for: spring, now: now, calendar: calendar).contains("2026"))
        XCTAssertTrue(MessageBubble.timeLabel(for: longAgo, now: now, calendar: calendar).contains("2020"))
    }

    func testUpdateTitleIfNeededIgnoresAlreadyTitled() {
        var conversation = Conversation(title: "Custom Title")
        conversation.messages.append(ChatMessage(role: .user, content: "Other content"))
        conversation.updateTitleIfNeeded()

        XCTAssertEqual(conversation.title, "Custom Title",
                       "Should not overwrite an already-set custom title")
    }

    func testUpdateTitleIfNeededSkipsAssistantOnly() {
        var conversation = Conversation()
        conversation.messages.append(ChatMessage(role: .assistant, content: "Hello!"))
        conversation.updateTitleIfNeeded()

        XCTAssertEqual(conversation.title, "New Conversation",
                       "Should not generate title from assistant-only messages")
    }

    func testDisplayEmojiFallsBackToToolEmoji() {
        let conversation = Conversation(toolType: .chat)
        XCTAssertEqual(conversation.displayEmoji, ToolType.chat.emoji)
    }

    func testDisplayEmojiPrefersCustomEmoji() {
        let conversation = Conversation(emoji: "🎨")
        XCTAssertEqual(conversation.displayEmoji, "🎨")
    }

    // MARK: - Codable Round-Trip

    func testConversationEncodingRoundTrip() throws {
        var original = Conversation(
            title: "Round Trip Test",
            messages: [
                ChatMessage(role: .user, content: "Hello"),
                ChatMessage(role: .assistant, content: "World")
            ],
            emoji: "🚀"
        )
        original.updatedAt = Date()

        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(Conversation.self, from: data)

        XCTAssertEqual(decoded.id, original.id)
        XCTAssertEqual(decoded.title, original.title)
        XCTAssertEqual(decoded.emoji, original.emoji)
        XCTAssertEqual(decoded.messages.count, 2)
        XCTAssertEqual(decoded.messages[0].content, "Hello")
        XCTAssertEqual(decoded.messages[1].content, "World")
    }

    func testToolTypeGracefulFallbackOnUnknownValue() throws {
        // Simulate an old JSON file that referenced a removed tool type (e.g. "Summarizer")
        let json = """
        {
            "id": "\(UUID().uuidString)",
            "title": "Old Conversation",
            "messages": [],
            "toolType": "Summarizer",
            "createdAt": 0,
            "updatedAt": 0
        }
        """.data(using: .utf8)!

        let conversation = try JSONDecoder().decode(Conversation.self, from: json)
        XCTAssertEqual(conversation.toolType, .chat,
                       "Unknown tool types should gracefully convert to .chat")
    }

    // MARK: - ChatMessage

    func testChatMessageEncodingPreservesAllFields() throws {
        let original = ChatMessage(
            role: .user,
            content: "Look at this",
            imageData: Data([0x01, 0x02, 0x03]),
            attachedFileName: "report.pdf",
            attachedFileContent: "PDF contents here"
        )

        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(ChatMessage.self, from: data)

        XCTAssertEqual(decoded.id, original.id)
        XCTAssertEqual(decoded.role, .user)
        XCTAssertEqual(decoded.content, "Look at this")
        XCTAssertEqual(decoded.imageData, Data([0x01, 0x02, 0x03]))
        XCTAssertEqual(decoded.attachedFileName, "report.pdf")
        XCTAssertEqual(decoded.attachedFileContent, "PDF contents here")
    }
}

final class GeneratedTitleTests: XCTestCase {

    func testThinkingIsNotTheTitle() {
        let reply = "<think>\nThe user asks about sorting.\n</think>\n\nPython Sorting Algorithm Help"
        XCTAssertEqual(ConversationName.title(in: reply), "Python Sorting Algorithm Help")
    }

    func testPreambleQuotesAndEmphasisAreRemoved() {
        XCTAssertEqual(ConversationName.title(in: "Title: \"Trip Planning for Kyoto\""), "Trip Planning for Kyoto")
        XCTAssertEqual(ConversationName.title(in: "**Budget Spreadsheet Formulas**"), "Budget Spreadsheet Formulas")
        XCTAssertEqual(ConversationName.title(in: "Planning a **Kyoto** Trip"), "Planning a Kyoto Trip")
        XCTAssertEqual(ConversationName.title(in: "Using `git rebase` Safely"), "Using git rebase Safely")
        XCTAssertEqual(ConversationName.title(in: "Fixing a Leaky Faucet."), "Fixing a Leaky Faucet")
    }

    func testTheIconAndTheTitleComeInOneReply() {
        for reply in ["🐍 Python Sorting Help", "🐍\nPython Sorting Help", "<think>🎉?</think>\n🐍 **Python Sorting Help**", "🐍 Title: Python Sorting Help"] {
            let name = ConversationName(reply: reply)
            XCTAssertEqual(name.emoji, "🐍", reply)
            XCTAssertEqual(name.title, "Python Sorting Help", reply)
        }
        XCTAssertEqual(ConversationName(reply: "👩‍💻 7 Tips for Interviews").title, "7 Tips for Interviews")
        XCTAssertEqual(ConversationName(reply: "✈️ Полет до София").emoji, "✈️")
        XCTAssertEqual(ConversationName(reply: "✈️ Полет до София").title, "Полет до София")
        XCTAssertNil(ConversationName(reply: "Python Sorting Help").emoji)
        XCTAssertNil(ConversationName(reply: "🐍").title)
        XCTAssertNil(ConversationName(reply: "7 Tips").emoji, "a digit isn't an icon")
    }

    func testEmptyOrRamblingReplyGivesNoTitle() {
        XCTAssertNil(ConversationName.title(in: "<think>only thinking</think>"))
        XCTAssertNil(ConversationName.title(in: String(repeating: "word ", count: 30)))
    }
}

final class AppAppearanceTests: XCTestCase {
    func testMatchSystemWinsOverTheStoredDarkMode() {
        XCTAssertEqual(AppAppearance(matchSystem: true, isDarkMode: true), .system)
        XCTAssertEqual(AppAppearance(matchSystem: true, isDarkMode: false), .system)
        XCTAssertEqual(AppAppearance(matchSystem: false, isDarkMode: true), .dark)
        XCTAssertEqual(AppAppearance(matchSystem: false, isDarkMode: false), .light)
    }

    func testOnlyMatchSystemLeavesTheSchemeToMacOS() {
        XCTAssertNil(AppAppearance.system.colorScheme)
        XCTAssertEqual(AppAppearance.light.colorScheme, .light)
        XCTAssertEqual(AppAppearance.dark.colorScheme, .dark)
    }

    func testChoosingMatchSystemKeepsTheLightDarkChoiceForLater() {
        let stored = AppAppearance.system.storedValues(currentDarkMode: false)
        XCTAssertTrue(stored.matchSystem)
        XCTAssertFalse(stored.isDarkMode)
        XCTAssertEqual(AppAppearance(matchSystem: false, isDarkMode: stored.isDarkMode), .light)
    }

    func testEveryChoiceRoundTripsThroughItsStoredValues() {
        for choice in AppAppearance.allCases {
            for current in [true, false] {
                let stored = choice.storedValues(currentDarkMode: current)
                XCTAssertEqual(AppAppearance(matchSystem: stored.matchSystem, isDarkMode: stored.isDarkMode), choice)
            }
        }
    }

    func testTheQuickToggleHoldsTheOtherAppearance() {
        XCTAssertEqual(AppAppearance.opposite(of: .dark), .light)
        XCTAssertEqual(AppAppearance.opposite(of: .light), .dark)
    }

    func testAnAnswerComingInOnlyScrollsAChatThatIsFollowingIt() {
        let atEnd = ChatScrollSpot(top: 900, fromBottom: 0)
        let grown = ChatScrollSpot(top: 900, fromBottom: 300)
        XCTAssertTrue(ChatScrollSpot.follows(was: true, from: atEnd, to: grown), "text arriving below keeps it following")

        let readingUp = ChatScrollSpot(top: 400, fromBottom: 800)
        XCTAssertFalse(ChatScrollSpot.follows(was: true, from: grown, to: readingUp), "scrolling up stops it")
        XCTAssertFalse(ChatScrollSpot.follows(was: false, from: readingUp, to: ChatScrollSpot(top: 400, fromBottom: 1_200)),
                       "more text below while reading doesn't pull the chat down")
        XCTAssertFalse(ChatScrollSpot.follows(was: false, from: readingUp, to: ChatScrollSpot(top: 700, fromBottom: 500)),
                       "scrolling down part of the way doesn't resume it")
        XCTAssertTrue(ChatScrollSpot.follows(was: false, from: readingUp, to: ChatScrollSpot(top: 1_180, fromBottom: 20)),
                      "back at the end, it follows again")
        XCTAssertTrue(ChatScrollSpot.follows(was: true, from: atEnd, to: ChatScrollSpot(top: 860, fromBottom: 10)),
                      "a nudge near the end doesn't stop it")
        XCTAssertTrue(ChatScrollSpot.follows(was: true, from: grown, to: ChatScrollSpot(top: 500, fromBottom: 300)),
                      "messages above turning out shorter isn't scrolling up")
    }

    func testAChatOpenedFromASearchFindsTheWordsItShows() {
        let messages = [
            ChatMessage(role: .user, content: "When is the tax deadline?"),
            ChatMessage(role: .tool, content: "secret tool output"),
            ChatMessage(role: .assistant, content: "Your return is due in April.")
        ]
        XCTAssertEqual(ConversationExport.findText(for: " tax deadline ", in: messages), "tax deadline")
        XCTAssertEqual(ConversationExport.findText(for: "tax return", in: messages), "tax", "words found apart: the first one shown")
        XCTAssertEqual(ConversationExport.findText(for: "deadline return", in: messages), "deadline")
        XCTAssertNil(ConversationExport.findText(for: "secret", in: messages), "a tool turn isn't shown, so there's nothing to find")
        XCTAssertNil(ConversationExport.findText(for: "  ", in: messages))
    }

    func testTheSidebarGroupsChatsByWhenTheyWereLastActive() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_US")
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 9))!
        func group(daysAgo: Int, hour: Int = 9, pinned: Bool = false) -> String {
            let day = calendar.date(byAdding: .day, value: -daysAgo, to: now)!
            let date = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day)!
            return Conversation.listGroup(lastActive: date, isPinned: pinned, now: now, calendar: calendar)
        }
        XCTAssertEqual(group(daysAgo: 0, hour: 0), "Today")
        XCTAssertEqual(group(daysAgo: 1, hour: 23), "Yesterday", "by calendar day, not 24 hours")
        XCTAssertEqual(group(daysAgo: 6), "Previous 7 Days")
        XCTAssertEqual(group(daysAgo: 7), "Previous 30 Days")
        XCTAssertEqual(group(daysAgo: 29), "Previous 30 Days")
        XCTAssertEqual(group(daysAgo: 60), "October")
        XCTAssertEqual(group(daysAgo: 400), "2025")
        XCTAssertEqual(group(daysAgo: 400, pinned: true), "Pinned")
        XCTAssertEqual(group(daysAgo: -1), "Today", "a clock set back still lists it first")
    }

    func testUsingAComparedAnswerKeepsTheOriginalAsAVersion() {
        var original = ChatMessage(role: .assistant, content: "First take")
        original.modelUsed = "llama3"
        original.completionTokens = 40
        let swapped = original.addingVersion("Second take", reasoning: "thought", model: "qwen")
        XCTAssertEqual(swapped.content, "Second take")
        XCTAssertEqual(swapped.variants, ["First take", "Second take"])
        XCTAssertEqual(swapped.activeVariantIndex, 1)
        XCTAssertEqual(swapped.modelUsed, "qwen")
        XCTAssertNil(swapped.completionTokens, "the counts were the first answer's")
        XCTAssertEqual(swapped.addingVersion("Third", reasoning: nil, model: nil).variants, ["First take", "Second take", "Third"])
    }

    func testAComparedAnswerShowsItsOwnSourcesAndNoneOfTheOriginalsTools() {
        var original = ChatMessage(role: .assistant, content: "First take")
        original.toolRuns = [ToolRun(name: "search", arguments: "{}", result: "found", isError: false, seconds: 1)]
        var details = AnswerDetails()
        details.modelUsed = "qwen"
        details.sources = [MessageSource(documentName: "Notes.pdf", snippet: "…")]
        details.figures = ["15% of 80 = 12"]
        var answer = original.addingVersion("Second take", details: details)
        XCTAssertNil(answer.toolRuns)
        XCTAssertEqual(answer.sources?.first?.documentName, "Notes.pdf")
        answer.showVersion(at: 0)
        XCTAssertEqual(answer.toolRuns?.first?.name, "search")
        XCTAssertNil(answer.sources)
    }

    func testSwitchingVersionsBringsBackWhatEachCameWith() throws {
        var original = ChatMessage(role: .assistant, content: "First take")
        original.modelUsed = "llama3"
        original.reasoning = "llama's thoughts"
        original.completionTokens = 40
        original.sources = [MessageSource(documentName: "Notes.pdf", snippet: "…")]
        var answer = original.addingVersion("Second take", reasoning: "qwen's thoughts", model: "qwen")

        answer.showVersion(at: 0)
        XCTAssertEqual(answer.content, "First take")
        XCTAssertEqual(answer.modelUsed, "llama3")
        XCTAssertEqual(answer.reasoning, "llama's thoughts")
        XCTAssertEqual(answer.completionTokens, 40)
        XCTAssertEqual(answer.sources?.first?.documentName, "Notes.pdf")

        // Kept through saving, and the other way round.
        answer = try JSONDecoder().decode(ChatMessage.self, from: JSONEncoder().encode(answer))
        answer.showVersion(at: 1)
        XCTAssertEqual(answer.content, "Second take")
        XCTAssertEqual(answer.modelUsed, "qwen")
        XCTAssertEqual(answer.reasoning, "qwen's thoughts")
        XCTAssertNil(answer.completionTokens)

        answer.showVersion(at: 7)
        XCTAssertEqual(answer.content, "Second take", "no such version: nothing changes")
    }

    func testAnOlderVersionWithoutDetailsDoesNotBorrowAnothers() {
        // Saved before versions kept more than their text.
        var answer = ChatMessage(role: .assistant, content: "New")
        answer.variants = ["Old", "New"]
        answer.activeVariantIndex = 1
        answer.modelUsed = "qwen"
        answer.agentName = "Researcher"
        answer.showVersion(at: 0)
        XCTAssertEqual(answer.content, "Old")
        XCTAssertNil(answer.modelUsed)
        XCTAssertEqual(answer.agentName, "Researcher")
        answer.showVersion(at: 1)
        XCTAssertEqual(answer.modelUsed, "qwen")
    }

    func testAStoppedAnswerKnowsItWasStopped() {
        XCTAssertTrue(ChatMessage(role: .assistant, content: "Half" + ChatMessage.stoppedMarker).wasStopped)
        XCTAssertFalse(ChatMessage(role: .assistant, content: "Whole").wasStopped)
        XCTAssertFalse(ChatMessage(role: .user, content: "Quoting" + ChatMessage.stoppedMarker).wasStopped)
    }

    func testAChatSpanningDaysIsDividedByDay() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_US")
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 12))!
        func at(daysAgo: Int, hour: Int) -> Date {
            calendar.date(bySettingHour: hour, minute: 0, second: 0,
                          of: calendar.date(byAdding: .day, value: -daysAgo, to: now)!)!
        }
        let old = ChatMessage(role: .user, content: "a", timestamp: at(daysAgo: 30, hour: 9))
        let oldAnswer = ChatMessage(role: .assistant, content: "b", timestamp: at(daysAgo: 30, hour: 10))
        let yesterday = ChatMessage(role: .user, content: "c", timestamp: at(daysAgo: 1, hour: 23))
        let today = ChatMessage(role: .assistant, content: "d", timestamp: at(daysAgo: 0, hour: 1))
        let dividers = Conversation.dayDividers(in: [old, oldAnswer, yesterday, today], now: now, calendar: calendar)
        XCTAssertEqual(dividers.count, 3)
        XCTAssertNil(dividers[oldAnswer.id], "same day as the message before it")
        XCTAssertEqual(dividers[yesterday.id], "Yesterday")
        XCTAssertEqual(dividers[today.id], "Today")
        XCTAssertTrue(dividers[old.id]?.contains("November") == true, dividers[old.id] ?? "")
        XCTAssertEqual(Conversation.dayHeading(for: at(daysAgo: 3, hour: 9), now: now, calendar: calendar), "Saturday")
        XCTAssertTrue(Conversation.dayDividers(in: [old, oldAnswer], now: now, calendar: calendar).isEmpty,
                      "a chat from one day needs no dividers")
    }

    func testOnlyAnAnswerThatJustCameInWholeIsReadAloud() {
        let now = Date()
        XCTAssertTrue(ChatMessage(role: .assistant, content: "Done.", timestamp: now).isNewAnswer(at: now))
        XCTAssertFalse(ChatMessage(role: .user, content: "Done?", timestamp: now).isNewAnswer(at: now))
        XCTAssertFalse(ChatMessage(role: .assistant, content: "⚠️ No backend.", timestamp: now).isNewAnswer(at: now))
        XCTAssertFalse(ChatMessage(role: .assistant, content: "Half" + ChatMessage.stoppedMarker, timestamp: now).isNewAnswer(at: now))
        XCTAssertFalse(ChatMessage(role: .assistant, content: "Done.", timestamp: now.addingTimeInterval(-3600)).isNewAnswer(at: now),
                       "an old answer put back")
    }

    func testFindMarksEachPlaceItsWordsAppear() throws {
        let marked = try XCTUnwrap(MessageMarkdownView.marked("The **Café** and the cafe", term: "cafe"))
        let hits = marked.runs.filter { $0.backgroundColor != nil }.map { String(marked[$0.range].characters) }
        XCTAssertEqual(hits, ["Café", "cafe"], "bold and accented both count")
        XCTAssertEqual(String(marked.characters), "The Café and the cafe", "the markdown is still formatted")
        XCTAssertNil(MessageMarkdownView.marked("Nothing here", term: "cafe"))
        XCTAssertNil(MessageMarkdownView.marked("Anything", term: " "))
        XCTAssertNil(MessageMarkdownView.marked("Anything", term: nil))
    }

    func testAMessageHoldsSeveralPictures() throws {
        var message = ChatMessage(role: .user, content: "Which is newer?")
        XCTAssertEqual(message.images, [])
        message.images = [Data([1]), Data([2]), Data([3])]
        XCTAssertEqual(message.imageData, Data([1]), "older versions still show the first")
        let read = try JSONDecoder().decode(ChatMessage.self, from: JSONEncoder().encode(message))
        XCTAssertEqual(read.images, message.images)

        message.images.remove(at: 0)
        XCTAssertEqual(message.images, [Data([2]), Data([3])])
        message.images = [Data([4])]
        XCTAssertNil(message.moreImages)
        XCTAssertTrue(ConversationExport.markdown(title: "T", messages: [message]).contains("🖼️ Picture attached"))
        message.images = [Data([4]), Data([5])]
        XCTAssertTrue(ConversationExport.markdown(title: "T", messages: [message]).contains("🖼️ 2 pictures attached"))
        XCTAssertTrue(ConversationExport.plainText(title: "T", messages: [message]).contains("Attached: 2 pictures"))
    }

    func testAnAnswerReadyNoticeShowsTheStartOfTheAnswer() {
        XCTAssertEqual(AnswerNotifier.preview(of: "<think>planning</think>\n\nLisbon,\n in May."), "Lisbon, in May.")
        let long = String(repeating: "word ", count: 100)
        let preview = AnswerNotifier.preview(of: long, limit: 20)
        XCTAssertEqual(preview, "word word word word…")
        XCTAssertEqual(AnswerNotifier.preview(of: "## Plan\n- **Pack** light\n- See [the map](https://m.org)"),
                       "Plan • Pack light • See the map (https://m.org)", "no Markdown symbols")
        var chat = Conversation(title: "Trips")
        XCTAssertTrue(AnswerNotifier.words(for: chat, answer: "**Lisbon**.") == ("Trips", "Lisbon."))
        chat.isTemporary = true
        XCTAssertTrue(AnswerNotifier.words(for: chat, answer: "**Lisbon**.") == ("Temporary Chat", "Your answer is ready."))
        XCTAssertEqual(AnswerNotifier.announcement(of: "**Lisbon**, in May.", in: "Trips"), "Trips answered: Lisbon, in May.")
    }

    func testExportedFileNamesNeverClash() {
        XCTAssertEqual(ConversationExport.uniqueFileNames(for: ["Trip", "Trip", "trip", "Notes/Ideas"], ext: "md"),
                       ["Trip.md", "Trip 2.md", "trip 3.md", "Notes-Ideas.md"])
    }

    func testVoiceOverHearsAChatRowsState() {
        XCTAssertEqual(ConversationRow.accessibilityState(isPinned: true, isAnswering: false, hasUnseenReply: true, lastActive: "2 hours ago"),
                       "pinned, new reply, 2 hours ago")
        XCTAssertEqual(ConversationRow.accessibilityState(isPinned: false, isAnswering: true, hasUnseenReply: true, lastActive: "now"),
                       "answering, now", "answering outranks an older unread reply")
        XCTAssertEqual(ConversationRow.accessibilityState(isPinned: false, isAnswering: false, hasUnseenReply: false, lastActive: "yesterday"),
                       "yesterday")
    }

    func testQuotingAMessageForAReply() {
        var answer = ChatMessage(role: .assistant, content: "First line\n\nSecond line")
        answer.reasoning = "hidden"
        XCTAssertEqual(ConversationExport.quote(of: answer), "> First line\n>\n> Second line")
        let withFile = ChatMessage(role: .user, content: ComposerAttachment.message(
            text: "What does it say?", attachments: [ComposerAttachment(name: "a.txt", fullText: "long text")]))
        XCTAssertEqual(ConversationExport.quote(of: withFile), "> What does it say?", "the file's text stays out")
    }

    func testEditingAnAnswerKeepsTheModelsOwn() {
        var answer = ChatMessage(role: .assistant, content: "The capital is Lyon.")
        answer.modelUsed = "llama3.2"
        answer.reasoning = "thinking"
        answer.tokensPerSecond = 40
        let edited = answer.editedAnswer("  The capital is Paris.\n")
        XCTAssertEqual(edited?.content, "The capital is Paris.")
        XCTAssertEqual(edited?.variants, ["The capital is Lyon.", "The capital is Paris."])
        XCTAssertEqual(edited?.activeVariantIndex, 1)
        XCTAssertEqual(edited?.modelUsed, "llama3.2", "still labelled with the model that wrote it")
        XCTAssertEqual(edited?.reasoning, "thinking")
        XCTAssertNil(edited?.tokensPerSecond, "the speed was the model's, not the edit's")
        XCTAssertNil(answer.editedAnswer("The capital is Lyon.  "), "no change, no new version")
        XCTAssertNil(answer.editedAnswer("   "))

        let stopped = ChatMessage(role: .assistant, content: "Half an answer" + ChatMessage.stoppedMarker)
        XCTAssertNil(stopped.editedAnswer("Half an answer"), "the editor leaves the marker out")
        let finished = stopped.editedAnswer("Half an answer, finished by hand")
        XCTAssertEqual(finished?.wasStopped, false)
    }

    func testCopyingAStoppedAnswerLeavesOutItsNote() {
        let stopped = ChatMessage(role: .assistant, content: "Half an answer" + ChatMessage.stoppedMarker)
        XCTAssertEqual(ConversationExport.copiedText(of: stopped), "Half an answer")
        XCTAssertEqual(ConversationExport.quote(of: stopped), "> Half an answer")
        let question = ChatMessage(role: .user, content: "Why?")
        XCTAssertEqual(ConversationExport.copiedText(of: question), "Why?")
    }

    func testAChatsLinkOpensThatChat() {
        let id = UUID()
        let link = ConversationLink.url(for: id)
        XCTAssertEqual(link.absoluteString, "localmind://open?id=\(id.uuidString)")
        XCTAssertEqual(ConversationLink.conversationID(from: link), id)
        XCTAssertNil(ConversationLink.conversationID(from: URL(string: "localmind://ask?prompt=hi")!))
        XCTAssertNil(ConversationLink.conversationID(from: URL(string: "localmind://open?id=nonsense")!))
        XCTAssertNil(ConversationLink.conversationID(from: URL(string: "https://open?id=\(id.uuidString)")!))
    }
}

final class ExportFileNameTests: XCTestCase {
    func testExportIsNamedWithTheLocalDate() {
        // 23:30 on 14 March in New York is already 15 March in UTC.
        let date = Date(timeIntervalSince1970: 1_710_473_400)
        let newYork = TimeZone(identifier: "America/New_York")!
        XCTAssertEqual(SettingsView.exportFileName(on: date, timeZone: newYork), "LocalMind Export 2024-03-14.json")
    }
}
