//
//  LocalMindUITests.swift
//  LocalMindUITests
//
//  UI smoke tests: launch the real app and click through the primary
//  chrome. These deliberately avoid sending messages (no backend in CI) —
//  they exist to catch broken launch paths, missing views, and dead
//  buttons, the class of bug unit tests can't see.
//

import AppKit
import PDFKit
import XCTest

final class LocalMindUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// Launches signed in (creating a guest profile on fresh machines), past
    /// the first-run wizard: on a fresh machine (CI) its sheet covers the
    /// window. Passed as launch arguments, the setting lasts for this launch
    /// only and doesn't touch the machine's saved preferences.
    private func launchApp(settings: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        // The setting first. Arguments are read as "-key value" pairs, so with
        // the flag in front it took "-hasCompletedOnboarding" as its value and
        // left "YES" on its own, which AppKit opens as a file. A launch that
        // opens a file opens no other window, so the app came up without one.
        // Documents one test adds aren't read for another's questions.
        app.launchArguments = ["-hasCompletedOnboarding", "YES", "-useKnowledgeBase", "NO"] + settings + ["--uitest-autosignin"]
        app.launch()
        return app
    }

    /// Waits for the welcome screen. If it doesn't come, records what was on
    /// screen instead — the element tree in the log and a screenshot in the
    /// result bundle — since nobody can look at a CI machine's screen.
    @MainActor
    private func reachWelcome(_ app: XCUIApplication, timeout: TimeInterval = 15) -> Bool {
        if app.staticTexts["What can I help you with?"].waitForExistence(timeout: timeout) { return true }

        print("UI tree when the welcome screen didn't appear:\n\(app.debugDescription)")
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "Screen when the welcome screen didn't appear"
        shot.lifetime = .keepAlways
        add(shot)
        return false
    }

    @MainActor
    func testLaunchShowsWelcomeScreen() throws {
        let app = launchApp()

        // The centered welcome prompt is the app's resting state.
        XCTAssertTrue(reachWelcome(app), "welcome screen should appear after launch")
        // Sidebar chrome.
        XCTAssertTrue(app.staticTexts["LocalMind"].exists)
    }

    @MainActor
    func testAgentTeamPanelOpensAndCloses() throws {
        let app = launchApp()
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }

        // The welcome layout offers "Ask multiple agents" when agents exist
        // (starter agents are seeded on first launch).
        let teamButton = app.buttons["Ask multiple agents"].firstMatch
        guard teamButton.waitForExistence(timeout: 5) else {
            throw XCTSkip("No agents present on this machine — team entry point hidden")
        }
        teamButton.click()

        XCTAssertTrue(
            app.staticTexts["Agent Team"].waitForExistence(timeout: 5),
            "the Agent Team sheet should open"
        )

        app.buttons["Close"].firstMatch.click()
        XCTAssertTrue(
            app.staticTexts["What can I help you with?"].waitForExistence(timeout: 5),
            "closing the sheet should return to the welcome screen"
        )
    }

    /// A file of this project, there wherever the tests run.
    private var someFile: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("PRIVACY.md")
    }

    /// Opens something with the app, as the Finder or a browser does.
    @MainActor
    private func open(_ url: URL, with bundle: URL, arguments: [String] = []) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.arguments = arguments
        let opened = expectation(description: "opened")
        NSWorkspace.shared.open([url], withApplicationAt: bundle, configuration: configuration) { _, error in
            if let error { print("Opening \(url): \(error)") }
            opened.fulfill()
        }
        wait(for: [opened], timeout: 20)
    }

    private var appBundle: URL? {
        NSRunningApplication.runningApplications(withBundleIdentifier: "RS.LocalAIHelper").first?.bundleURL
    }

    @MainActor
    private func assertFileWaits(in app: XCUIApplication, line: UInt = #line) {
        if !app.staticTexts[someFile.lastPathComponent].firstMatch.waitForExistence(timeout: 20) {
            print("What was there when the file didn't arrive:\n\(app.debugDescription)")
            XCTFail("the file should wait with a new chat's message", line: line)
        }
        // The updater's question is a window as well: opened by a file, the
        // app isn't given the argument that keeps the updater quiet.
        let ours = app.windows.matching(NSPredicate(format: "identifier BEGINSWITH 'main'"))
        XCTAssertEqual(ours.count, 1, line: line)
    }

    /// Open With → LocalMind: the file waits with a new chat's message, in
    /// the window that's open, or in one of its own when the file is what
    /// starts the app.
    @MainActor
    func testFilesOpenWithTheApp() throws {
        let app = launchApp()
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        guard let bundle = appBundle else { return XCTFail("the app should be running") }
        open(someFile, with: bundle)
        assertFileWaits(in: app)

        app.terminate()
        open(someFile, with: bundle, arguments: ["-hasCompletedOnboarding", "YES", "--uitest-autosignin"])
        assertFileWaits(in: app)
        app.terminate()
    }

    @MainActor
    func testALinkOpensInTheWindowThatIsOpen() throws {
        let app = launchApp()
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        guard let bundle = appBundle, let link = URL(string: "localmind://new") else { return XCTFail("the app should be running") }
        open(link, with: bundle)
        Thread.sleep(forTimeInterval: 2)
        XCTAssertEqual(app.windows.count, 1)
    }

    @MainActor
    func testTypingEnablesInput() throws {
        let app = launchApp()
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }

        let field = app.textFields["Message LocalMind..."].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "message input should exist")
        field.click()
        field.typeText("hello from the UI test")
        // Draft text lands in the field (not asserting send — no backend in CI).
        XCTAssertTrue((field.value as? String)?.contains("hello from the UI test") ?? false)
    }

    /// The menu bar panel is for a quick question: what is typed once it's
    /// open goes in its field, without a click there first.
    @MainActor
    func testTheMenuBarPanelTakesTypingAtOnce() throws {
        let app = launchApp()
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        let item = app.statusItems.firstMatch
        guard item.waitForExistence(timeout: 5) else {
            throw XCTSkip("No menu bar icon on this machine")
        }
        item.click()
        let field = app.textFields["Ask LocalMind..."].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "the panel should open")
        Thread.sleep(forTimeInterval: 1)
        app.typeText("quick question")
        let typed = field.value as? String
        if typed != "quick question" { print("UI tree when the panel didn't take typing:\n\(app.debugDescription)") }
        XCTAssertEqual(typed, "quick question")

        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(field.waitForNonExistence(timeout: 5), "Esc should put the panel away")
        item.click()
        XCTAssertTrue(field.waitForExistence(timeout: 5), "one click should bring it back")
    }

    /// What's typed after a dialog or a search is closed goes in the message
    /// box; it went nowhere.
    @MainActor
    func testTheMessageBoxGetsTheKeyboardBack() throws {
        let app = launchApp()
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        let field = app.textFields["Message LocalMind..."].firstMatch
        field.click()
        app.typeText("a")
        app.typeKey("t", modifierFlags: .command)
        XCTAssertTrue(app.textFields["Search conversations…"].firstMatch.waitForExistence(timeout: 5))
        app.typeKey(.escape, modifierFlags: [])
        Thread.sleep(forTimeInterval: 1)
        app.typeText("b")
        app.typeKey("f", modifierFlags: [.command, .option])
        XCTAssertTrue(app.textFields["Search..."].firstMatch.waitForExistence(timeout: 5))
        app.typeKey(.escape, modifierFlags: [])
        Thread.sleep(forTimeInterval: 1)
        app.typeText("c")
        XCTAssertEqual(app.textFields["Message"].firstMatch.value as? String, "abc")
    }

    /// A message typed in a new chat and not sent is offered on the next new
    /// chat's welcome screen. It was lost.
    @MainActor
    func testAnUnsentMessageIsOfferedAgain() throws {
        let app = launchApp()
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        app.textFields["Message LocalMind..."].firstMatch.click()
        app.typeText("walrus plans")
        app.typeKey("n", modifierFlags: .command)
        let offer = app.buttons["Not sent yet: walrus plans"].firstMatch
        XCTAssertTrue(offer.waitForExistence(timeout: 10), "the new chat should offer the message")
        offer.click()
        let field = app.textFields["Message"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "walrus plans")
        app.typeKey("n", modifierFlags: .command)
        XCTAssertTrue(offer.waitForExistence(timeout: 10))
        app.buttons["Throw this message away"].firstMatch.click()
        XCTAssertTrue(offer.waitForNonExistence(timeout: 5))
    }

    /// Return opens a chat found in the sidebar's search, with Find on the
    /// words. It did nothing.
    @MainActor
    func testReturnOpensAChatFoundInTheSidebar() throws {
        let app = launchApp(settings: ["-preferredBackend", "OpenAI Compatible",
                                       "-openAIServerURL", "http://localhost:1234"])
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        app.textFields["Message LocalMind..."].firstMatch.click()
        app.typeText("Where do narwhals sleep")
        let send = app.buttons["Send"].firstMatch
        expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: send)
        waitForExpectations(timeout: 20)
        send.click()
        XCTAssertTrue(app.staticTexts["Hello from the test model."].firstMatch.waitForExistence(timeout: 20))
        app.typeKey("n", modifierFlags: .command)
        XCTAssertTrue(app.staticTexts["What can I help you with?"].waitForExistence(timeout: 10))
        app.typeKey("f", modifierFlags: [.command, .option])
        XCTAssertTrue(app.textFields["Search..."].firstMatch.waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 0.5)
        app.typeText("narwhals")
        app.typeKey(.downArrow, modifierFlags: [])
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(app.staticTexts["1 of 1"].firstMatch.waitForExistence(timeout: 10), "the chat should open at the words")
    }

    /// A tool made with the keyboard: ⌘Return saves it from the box for its
    /// instructions, where Return starts a new line.
    @MainActor
    func testAToolIsSavedWithCommandReturn() throws {
        let app = launchApp()
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        app.typeKey(",", modifierFlags: .command)
        let tools = app.toolbars.buttons["Tools"].firstMatch
        guard tools.waitForExistence(timeout: 10) else {
            return XCTFail("Settings window did not appear")
        }
        tools.click()
        app.buttons["Add Tool"].firstMatch.click()
        let icon = app.sheets.buttons["Icon: Hammer"].firstMatch
        XCTAssertTrue(icon.waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 0.5)
        app.sheets.textFields["Tool Name"].firstMatch.click()
        app.typeText("Haiku")
        icon.click()
        let leaf = app.buttons["Leaf"].firstMatch
        XCTAssertTrue(leaf.waitForExistence(timeout: 5), "the icons should be offered")
        leaf.click()
        XCTAssertTrue(app.sheets.buttons["Icon: Leaf"].firstMatch.waitForExistence(timeout: 5))
        let instructions = app.sheets.textViews["Instructions"].firstMatch
        instructions.click()
        app.typeText("Answer in haiku.\nOnly that.")
        XCTAssertEqual(instructions.value as? String, "Answer in haiku.\nOnly that.")
        app.typeKey(.return, modifierFlags: .command)
        XCTAssertTrue(instructions.waitForNonExistence(timeout: 5), "⌘Return should save and close")
        XCTAssertTrue(app.staticTexts["Haiku"].firstMatch.exists)
    }

    /// Esc asks before the agents' answers are thrown away. It closed the
    /// sheet, and them with it.
    @MainActor
    func testEscAsksBeforeTheAgentsAnswersAreLost() throws {
        let app = launchApp(settings: ["-preferredBackend", "OpenAI Compatible", "-openAIServerURL", "http://localhost:1234"])
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        let field = app.textFields["Message LocalMind..."].firstMatch
        field.click()
        field.typeText("a")
        expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: app.buttons["Send"].firstMatch)
        waitForExpectations(timeout: 20)
        app.buttons["Ask multiple agents"].firstMatch.click()
        XCTAssertTrue(app.buttons["Run"].firstMatch.waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 0.5)
        app.typeText("Which is best?")
        app.typeKey(.return, modifierFlags: .command)
        XCTAssertTrue(app.buttons["Open all as chat"].firstMatch.waitForExistence(timeout: 20), "the agents should answer")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(app.buttons["Open All as Chat"].firstMatch.waitForExistence(timeout: 5), "Esc should ask first")
        app.typeKey(.escape, modifierFlags: [])
        Thread.sleep(forTimeInterval: 1)
        XCTAssertTrue(app.buttons["Open all as chat"].firstMatch.exists, "Cancel should keep the answers")
    }

    /// ⌘Return on an edited question asks it again as edited. The old question
    /// came back with its old answer, and a second answer under them.
    @MainActor
    func testAnEditedQuestionIsSavedWithTheKeyboard() throws {
        let app = launchApp(settings: ["-preferredBackend", "OpenAI Compatible", "-openAIServerURL", "http://localhost:1234"])
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        let field = app.textFields["Message LocalMind..."].firstMatch
        field.click()
        field.typeText("Pangolin facts")
        let send = app.buttons["Send"].firstMatch
        expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: send)
        waitForExpectations(timeout: 20)
        send.click()

        func text(_ words: String) -> XCUIElement {
            app.staticTexts.matching(NSPredicate(format: "value == %@ OR label == %@", words, words)).firstMatch
        }
        // The chat is called what was asked until the model names it.
        let asked = app.staticTexts.matching(NSPredicate(format: "value == 'Pangolin facts' OR label == 'Pangolin facts'"))
        expectation(for: NSPredicate(format: "count == 1"), evaluatedWith: asked)
        waitForExpectations(timeout: 20)
        text("Pangolin facts").hover()
        let edit = app.buttons["Edit"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        edit.click()
        Thread.sleep(forTimeInterval: 0.8)
        app.typeText(" please")
        app.typeKey(.return, modifierFlags: .command)
        XCTAssertTrue(text("Pangolin facts please").waitForExistence(timeout: 10), "the edit should be kept")
        XCTAssertFalse(text("Pangolin facts").exists, "the old question should be gone")
    }

    /// "/" in the panel offers the saved prompts, as in the chat.
    @MainActor
    func testTheMenuBarPanelOffersSavedPrompts() throws {
        let app = launchApp()
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        let item = app.statusItems.firstMatch
        guard item.waitForExistence(timeout: 5) else {
            throw XCTSkip("No menu bar icon on this machine")
        }
        let message = app.textFields["Message LocalMind..."].firstMatch
        for text in ["zebra stripes", "zebra crossing"] {
            message.click()
            app.typeKey("a", modifierFlags: .command)
            app.typeText(text)
            app.buttons["Prompt library"].firstMatch.click()
            let save = app.buttons["Save draft"].firstMatch
            XCTAssertTrue(save.waitForExistence(timeout: 5))
            save.click()
            app.typeKey(.escape, modifierFlags: [])
            Thread.sleep(forTimeInterval: 0.5)
        }
        item.click()
        let field = app.textFields["Ask LocalMind..."].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "the panel should open")
        Thread.sleep(forTimeInterval: 1)
        app.typeText("/zebra")
        app.typeText("\r")
        let first = field.value as? String ?? ""
        app.typeKey("a", modifierFlags: .command)
        app.typeText("/zebra")
        app.typeKey(.downArrow, modifierFlags: [])
        app.typeText("\r")
        let second = field.value as? String ?? ""
        if !first.hasPrefix("zebra") || !second.hasPrefix("zebra") { print("UI tree of the panel:\n\(app.debugDescription)") }
        XCTAssertTrue(first.hasPrefix("zebra"), first)
        XCTAssertTrue(second.hasPrefix("zebra"), second)
        XCTAssertNotEqual(first, second, "↓ should choose the next prompt")
    }

    /// A saved prompt with blanks: typing fills the first, Tab goes on to the
    /// next. And one can be changed after it's saved.
    @MainActor
    func testASavedPromptsBlanksAreFilledInByTyping() throws {
        let app = launchApp()
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        let message = app.textFields["Message LocalMind..."].firstMatch
        message.click()
        app.typeText("Quokka into {{language}}: {{text}}")
        app.buttons["Prompt library"].firstMatch.click()
        let save = app.buttons["Save draft"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        save.click()
        app.buttons["Edit prompt"].firstMatch.click()
        let title = app.textFields["Title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5), "the pencil should open the prompt")
        title.click()
        app.typeKey("a", modifierFlags: .command)
        app.typeText("Wombat")
        app.buttons["Save"].firstMatch.click()
        app.typeKey(.escape, modifierFlags: [])
        Thread.sleep(forTimeInterval: 0.5)

        message.click()
        app.typeKey("a", modifierFlags: .command)
        app.typeText("/wombat")
        app.typeText("\r")
        Thread.sleep(forTimeInterval: 1.5)
        app.typeText("French")
        app.typeKey(.tab, modifierFlags: [])
        app.typeText("hello")
        let filled = message.value as? String
        if filled != "Quokka into French: hello" { print("UI tree of the filled prompt:\n\(app.debugDescription)") }
        XCTAssertEqual(filled, "Quokka into French: hello")
    }

    /// ⌘-click chooses several chats, deleted and brought back together.
    @MainActor
    func testSeveralChatsAreDeletedTogether() throws {
        let app = launchApp(settings: [
            "-preferredBackend", "OpenAI Compatible",
            "-openAIServerURL", "http://localhost:1234",
        ])
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        func shows(_ text: String) -> XCUIElement {
            app.staticTexts.matching(NSPredicate(format: "value == %@ OR label == %@", text, text)).firstMatch
        }
        // Earlier tests' chats are listed too, under the same name, so rows
        // aren't counted.
        for count in 1...2 {
            if count > 1 {
                app.typeKey("n", modifierFlags: .command)
                Thread.sleep(forTimeInterval: 1)
            }
            let message = app.textFields["Message LocalMind..."].firstMatch
            message.click()
            app.typeText("Hello \(count)")
            let send = app.buttons["Send"].firstMatch
            expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: send)
            waitForExpectations(timeout: 20)
            send.click()
            XCTAssertTrue(shows("Hello from the test model.").waitForExistence(timeout: 30), "chat \(count) should be answered")
            Thread.sleep(forTimeInterval: 2)
        }
        let rows = app.buttons.matching(NSPredicate(format: "label == 'Hello from the test model'"))
        // The second is open, so it's chosen with the first ⌘-click.
        XCUIElement.perform(withKeyModifiers: .command) { rows.element(boundBy: 1).click() }
        if !shows("2 chats selected").waitForExistence(timeout: 5) { print("UI tree without a selection:\n\(app.debugDescription)") }
        XCTAssertTrue(shows("2 chats selected").exists, "⌘-click should choose the chat along with the open one")
        app.buttons["Delete selected chats"].firstMatch.click()
        let confirm = app.sheets.buttons["Delete"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.click()
        XCTAssertTrue(shows("Deleted 2 chats").waitForExistence(timeout: 5))
        XCTAssertFalse(shows("2 chats selected").exists)
        app.buttons["Undo"].firstMatch.click()
        XCTAssertTrue(shows("Hello from the test model.").waitForExistence(timeout: 5), "Undo should open the chat again")
        XCTAssertFalse(shows("Deleted 2 chats").exists)
    }

    @MainActor
    func testSettingsOpensAgentsTab() throws {
        let app = launchApp()
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }

        app.typeKey(",", modifierFlags: .command)

        // Settings is its own window; the Agents tab is in its toolbar.
        let agentsTab = app.buttons["Agents"].firstMatch
        guard agentsTab.waitForExistence(timeout: 10) else {
            return XCTFail("Settings window (or its Agents tab) did not appear")
        }
        agentsTab.click()
        XCTAssertTrue(
            app.buttons["New Agent"].firstMatch.waitForExistence(timeout: 5),
            "the Agents tab should show the New Agent button"
        )

        // Asked for another tab while it's open, the window goes there.
        app.menuBars.menuBarItems["File"].click()
        XCTAssertTrue(app.menuBars.menuItems["Export As"].firstMatch.exists, "File → Export As is missing")
        app.menuBars.menuItems["Import Chats…"].firstMatch.click()
        XCTAssertTrue(
            app.buttons["Import Conversations…"].firstMatch.waitForExistence(timeout: 5),
            "File → Import Chats… should open the Data tab"
        )
    }

    /// The More button under an answer, and an answer asked for again in
    /// another way: it joins the first behind the ‹ › arrows.
    @MainActor
    func testAnAnswerCanBeRegeneratedShorter() throws {
        let app = launchApp(settings: ["-preferredBackend", "OpenAI Compatible", "-openAIServerURL", "http://localhost:1234"])
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        let field = app.textFields["Message LocalMind..."].firstMatch
        field.click()
        field.typeText("Say hello")
        let send = app.buttons["Send"].firstMatch
        expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: send)
        waitForExpectations(timeout: 20)
        send.click()

        let answer = app.staticTexts.matching(
            NSPredicate(format: "value == 'Hello from the test model.' OR label == 'Hello from the test model.'")
        ).firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 20), "no answer came")
        // The buttons come up under the pointer.
        answer.hover()
        let more = app.menuButtons["More"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 10), "an answer should have a More button")
        more.click()
        app.menuItems["Regenerate As"].firstMatch.click()
        app.menuItems["Shorter"].firstMatch.click()
        let count = app.staticTexts.matching(NSPredicate(format: "value == '2/2' OR label == '2/2'")).firstMatch
        XCTAssertTrue(count.waitForExistence(timeout: 20), "the new answer should join the first")
    }

    /// Numbers in an answer's table can be drawn, and read again.
    @MainActor
    func testATableCanBeShownAsAChart() throws {
        let app = launchApp(settings: ["-preferredBackend", "OpenAI Compatible", "-openAIServerURL", "http://localhost:1234"])
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        let field = app.textFields["Message LocalMind..."].firstMatch
        field.click()
        field.typeText("Show me the figures")
        let send = app.buttons["Send"].firstMatch
        expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: send)
        waitForExpectations(timeout: 20)
        send.click()

        let show = app.buttons["Show as Chart"].firstMatch
        XCTAssertTrue(show.waitForExistence(timeout: 20), "a table of numbers should offer a chart")
        show.click()
        let back = app.buttons["Show as Table"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 5), "the chart should take the table's place")
        XCTAssertTrue(app.buttons["Copy Picture"].firstMatch.exists)
        back.click()
        XCTAssertTrue(back.waitForNonExistence(timeout: 5), "the table should come back")
    }

    /// A follow-up offered under an answer is asked with a click, and an
    /// answer bookmarked is found again.
    @MainActor
    func testFollowUpsAndBookmarks() throws {
        let app = launchApp(settings: ["-preferredBackend", "OpenAI Compatible", "-openAIServerURL", "http://localhost:1234"])
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        let field = app.textFields["Message LocalMind..."].firstMatch
        field.click()
        field.typeText("Show me the figures")
        let send = app.buttons["Send"].firstMatch
        expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: send)
        waitForExpectations(timeout: 20)
        send.click()

        let next = app.buttons["What changed in 2023?"].firstMatch
        XCTAssertTrue(next.waitForExistence(timeout: 30), "questions to go on with should be offered")
        next.click()
        let answer = app.staticTexts.matching(
            NSPredicate(format: "value == 'Hello from the test model.' OR label == 'Hello from the test model.'")
        ).firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 20), "the question should be asked and answered")

        answer.hover()
        let bookmark = app.buttons["Bookmark"].firstMatch
        XCTAssertTrue(bookmark.waitForExistence(timeout: 5))
        bookmark.click()
        app.typeKey("b", modifierFlags: [.command, .shift])
        XCTAssertTrue(app.sheets.staticTexts["Bookmarks"].waitForExistence(timeout: 5), "⇧⌘B should open the bookmarks")
        let kept = app.sheets.buttons.matching(NSPredicate(format: "label CONTAINS 'What changed in 2023?'")).firstMatch
        XCTAssertTrue(kept.waitForExistence(timeout: 5), "with the answer and its question")
        kept.click()
        XCTAssertTrue(app.sheets.firstMatch.waitForNonExistence(timeout: 5), "and go to it")
    }

    /// An answer on the page beside the chat, changed by the model and back.
    @MainActor
    func testAnAnswerIsEditedBesideTheChat() throws {
        let app = launchApp(settings: ["-preferredBackend", "OpenAI Compatible", "-openAIServerURL", "http://localhost:1234"])
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        let field = app.textFields["Message LocalMind..."].firstMatch
        field.click()
        field.typeText("Show me the figures")
        let send = app.buttons["Send"].firstMatch
        expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: send)
        waitForExpectations(timeout: 20)
        send.click()
        let done = app.staticTexts.matching(NSPredicate(format: "value CONTAINS 's all.' OR label CONTAINS 's all.'")).firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 40), "no answer came")
        Thread.sleep(forTimeInterval: 4)
        done.hover()
        let more = app.menuButtons["More"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 10))
        more.click()
        app.menuItems["Edit Beside the Chat"].firstMatch.click()

        let page = app.textViews["Page"].firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: 5), "the answer should be on a page")
        XCTAssertTrue((page.value as? String ?? "").contains("Bulgaria"))
        let wish = app.textFields["Ask for a change…"].firstMatch
        wish.click()
        wish.typeText("Say hello instead\n")
        let changed = NSPredicate { _, _ in (page.value as? String) == "Hello from the test model." }
        wait(for: [expectation(for: changed, evaluatedWith: nil)], timeout: 20)
        app.buttons["Take back the last change"].firstMatch.click()
        XCTAssertTrue((page.value as? String ?? "").contains("Bulgaria"), "Undo should bring the text back")
        app.buttons["Close the page"].firstMatch.click()
        XCTAssertTrue(page.waitForNonExistence(timeout: 5))
    }

    /// The page of what there is, and one of them tried from it.
    @MainActor
    func testWhatItCanDoIsShownAndTried() throws {
        let app = launchApp(settings: ["-seenFeaturesEdition", "0"])
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        let link = app.buttons["See what LocalMind can do"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 5))
        link.click()
        let study = app.sheets.buttons["Try Study"].firstMatch
        XCTAssertTrue(study.waitForExistence(timeout: 5))
        study.click()
        XCTAssertTrue(app.sheets.textFields.firstMatch.waitForExistence(timeout: 10), "it should open Study")
    }

    /// What an answer says has to be done, into Reminders.
    @MainActor
    func testToDosGoToReminders() throws {
        let app = launchApp(settings: ["-uitestReminders", "YES", "-preferredBackend", "OpenAI Compatible", "-openAIServerURL", "http://localhost:1234"])
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        let field = app.textFields["Message LocalMind..."].firstMatch
        field.click()
        field.typeText("What is there to do?")
        let send = app.buttons["Send"].firstMatch
        expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: send)
        waitForExpectations(timeout: 20)
        send.click()
        let done = app.staticTexts.matching(NSPredicate(format: "value CONTAINS 's all.' OR label CONTAINS 's all.'")).firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 40), "no answer came")
        Thread.sleep(forTimeInterval: 4)
        done.hover()
        let more = app.menuButtons["More"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 10))
        more.click()
        app.menuItems["Add to Reminders…"].firstMatch.click()

        let add = app.sheets.buttons["Add 2 Reminders"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 5), "the two under To do, not what was decided")
        app.sheets.checkBoxes.firstMatch.click()
        app.sheets.buttons["Add 1 Reminder"].firstMatch.click()
        XCTAssertTrue(app.sheets.buttons["Open Reminders"].firstMatch.waitForExistence(timeout: 5))
        app.sheets.buttons["Done"].firstMatch.click()
    }

    /// A presentation written, changed and shown.
    @MainActor
    func testSlidesAreMadeAndShown() throws {
        let app = launchApp(settings: ["-preferredBackend", "OpenAI Compatible", "-openAIServerURL", "http://localhost:1234"])
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        app.typeKey("p", modifierFlags: [.command, .option])
        let topic = app.sheets.textFields.firstMatch
        XCTAssertTrue(topic.waitForExistence(timeout: 10))
        topic.click()
        topic.typeText("bees\n")
        let show = app.buttons["Show"].firstMatch
        XCTAssertTrue(show.waitForExistence(timeout: 20), "the presentation should open once it's written")
        show.click()
        let line = app.staticTexts.matching(NSPredicate(format: "value == 'A third of our food needs them' OR label == 'A third of our food needs them'")).firstMatch
        // The first slide's own line, on the screen and in the editor's field.
        Thread.sleep(forTimeInterval: 2)
        XCTAssertFalse(line.exists)
        app.typeKey(.rightArrow, modifierFlags: [])
        XCTAssertTrue(line.waitForExistence(timeout: 5), "the arrow should go to the next slide")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(line.waitForNonExistence(timeout: 5), "Esc should end the show")
        XCTAssertTrue(show.exists, "and leave the presentation open")

        app.sheets.menuButtons["Change This Slide"].firstMatch.click()
        app.menuItems["Write the Notes"].firstMatch.click()
        let notes = app.sheets.textFields.matching(NSPredicate(format: "value == 'Ask who had honey this morning.'")).firstMatch
        XCTAssertTrue(notes.waitForExistence(timeout: 15), "the slide should have the new notes")
    }

    /// Back and forth between a chat's questions. The third one, near the end,
    /// froze the app.
    @MainActor
    func testAQuestionIsGoneBackTo() throws {
        let app = launchApp(settings: ["-preferredBackend", "OpenAI Compatible", "-openAIServerURL", "http://localhost:1234"])
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        for question in ["What is there to do?", "Give me a long answer", "Show me the figures", "Hello"] {
            let field = app.textFields["Message LocalMind..."].firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 10))
            field.click()
            field.typeText(question)
            let send = app.buttons["Send"].firstMatch
            wait(for: [expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: send)], timeout: 20)
            send.click()
            Thread.sleep(forTimeInterval: 3)
        }
        func go(to question: String) {
            app.buttons["Questions in this chat"].firstMatch.click()
            let row = app.buttons[question].firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            row.click()
            Thread.sleep(forTimeInterval: 2.5)
        }
        func isShown(_ words: String) -> Bool {
            app.staticTexts.matching(NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", words, words))
                .allElementsBoundByIndex.contains { $0.isHittable }
        }
        go(to: "Question 1: What is there to do?")
        XCTAssertTrue(isShown("The office moves in March"))
        go(to: "Question 3: Show me the figures")
        XCTAssertTrue(isShown("Here are the figures"))
        XCTAssertFalse(isShown("The office moves in March"))
        go(to: "Question 1: What is there to do?")
        XCTAssertTrue(isShown("The office moves in March"))
    }

    /// A podcast written, spoken by the Mac's voices and played.
    @MainActor
    func testAPodcastIsMadeAndPlayed() throws {
        let app = launchApp(settings: ["-preferredBackend", "OpenAI Compatible", "-openAIServerURL", "http://localhost:1234"])
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        app.typeKey("a", modifierFlags: [.command, .option])
        let window = app.windows["Podcasts"].firstMatch
        let topic = window.textFields.firstMatch
        XCTAssertTrue(topic.waitForExistence(timeout: 10))
        topic.click()
        topic.typeText("bees\n")
        XCTAssertTrue(window.buttons["Play"].firstMatch.waitForExistence(timeout: 90), "it should be ready to play once it's spoken")
        XCTAssertTrue(window.buttons["Coffee too? Then I'm listening."].firstMatch.exists, "with what's said beside it")

        window.menuButtons["More"].firstMatch.click()
        app.menuItems["Change the Words"].firstMatch.click()
        let words = window.textViews.firstMatch
        XCTAssertTrue(words.waitForExistence(timeout: 5))
        words.click()
        app.typeKey("a", modifierFlags: .command)
        app.typeText("A: Why bees?\nB: They feed us.")
        window.buttons["Save and Record"].firstMatch.click()
        XCTAssertTrue(window.buttons["They feed us."].firstMatch.waitForExistence(timeout: 10), "the new words should be in it")
    }

    /// A mind map drawn, gone deeper into, and changed back.
    @MainActor
    func testAMindMapIsDrawnAndGrown() throws {
        let app = launchApp(settings: ["-preferredBackend", "OpenAI Compatible", "-openAIServerURL", "http://localhost:1234"])
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        app.typeKey("i", modifierFlags: [.command, .option])
        let window = app.windows["Mind Maps"].firstMatch
        let topic = window.textFields.firstMatch
        XCTAssertTrue(topic.waitForExistence(timeout: 10))
        topic.click()
        topic.typeText("bees\n")
        let wax = window.buttons["Wax for the comb"].firstMatch
        XCTAssertTrue(window.buttons["All mind maps"].firstMatch.waitForExistence(timeout: 30), "it should open once it's drawn")
        XCTAssertTrue(wax.exists)
        wax.click()
        window.buttons["Go Deeper"].firstMatch.click()
        let candles = window.buttons["Candles that burn clean"].firstMatch
        XCTAssertTrue(candles.waitForExistence(timeout: 20), "more should hang from it")
        app.typeKey("z", modifierFlags: .command)
        XCTAssertTrue(candles.waitForNonExistence(timeout: 5), "and be gone when undone")
        XCTAssertTrue(wax.exists)
        window.buttons["Add"].firstMatch.click()
        Thread.sleep(forTimeInterval: 1)
        app.typeText("Sealing wax\n")
        XCTAssertTrue(window.buttons["Sealing wax"].firstMatch.waitForExistence(timeout: 5), "one's own is named as it's typed")
        // The map has the keys again: one more beside it, without a click.
        app.typeKey(.return, modifierFlags: [])
        Thread.sleep(forTimeInterval: 1)
        app.typeText("Royal jelly\n")
        let jelly = window.buttons["Royal jelly"].firstMatch
        XCTAssertTrue(jelly.waitForExistence(timeout: 5), "Return should add one beside it")
        app.typeKey(.delete, modifierFlags: [])
        XCTAssertTrue(jelly.waitForNonExistence(timeout: 5), "and Delete remove it")
        let sealing = window.buttons["Sealing wax"].firstMatch
        let before = sealing.frame
        let honey = window.buttons["Honey, from two million flowers a jar"].firstMatch
        XCTAssertTrue(honey.exists)
        sealing.click(forDuration: 0.3, thenDragTo: honey)
        let isMoved = NSPredicate { _, _ in sealing.exists && sealing.frame != before }
        wait(for: [expectation(for: isMoved, evaluatedWith: nil)], timeout: 5)
        app.typeKey("z", modifierFlags: .command)
        let isBack = NSPredicate { _, _ in sealing.frame == before }
        wait(for: [expectation(for: isBack, evaluatedWith: nil)], timeout: 5)
    }

    /// A note written, gone on with, found again and let into the documents.
    @MainActor
    func testANoteIsWrittenAndGoneOnWith() throws {
        let app = launchApp(settings: ["-preferredBackend", "OpenAI Compatible", "-openAIServerURL", "http://localhost:1234"])
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        app.typeKey("j", modifierFlags: [.command, .option])
        let window = app.windows["Notes"].firstMatch
        let new = window.buttons["New note (⌘N)"].firstMatch
        XCTAssertTrue(new.waitForExistence(timeout: 10))
        new.click()
        let text = window.textViews["Page"].firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        text.click()
        text.typeText("Garden diary\nIt was a quiet May.\n- [ ] Buy seeds")
        XCTAssertTrue(window.buttons["Garden diary"].firstMatch.waitForExistence(timeout: 5), "it should be listed by its first line")
        window.menuButtons["Change the page"].firstMatch.click()
        app.menuItems["Continue Writing"].firstMatch.click()
        let isGoneOn = NSPredicate { _, _ in
            (text.value as? String)?.hasPrefix("Garden diary\nIt was a quiet May.\n- [ ] Buy seeds\n\nThen the bees came back") == true
        }
        wait(for: [expectation(for: isGoneOn, evaluatedWith: nil)], timeout: 20)
        window.buttons["Let chats answer from this note"].firstMatch.click()
        XCTAssertTrue(window.buttons["Keep this note out of chats"].firstMatch.waitForExistence(timeout: 30))
        window.buttons["See it formatted"].firstMatch.click()
        window.buttons["To do: Buy seeds"].firstMatch.click()
        XCTAssertTrue(window.buttons["Done: Buy seeds"].firstMatch.waitForExistence(timeout: 5), "a click should tick it")
        app.typeKey("k", modifierFlags: .command)
        XCTAssertTrue(app.textFields["Go to a chat, do something, or ask…"].waitForExistence(timeout: 5), "⌘K should work from here too")
    }

    /// A passage of a book is explained beside it, and what's been read is
    /// summed up.
    @MainActor
    func testABookIsReadAndExplained() throws {
        let app = launchApp(settings: ["-preferredBackend", "OpenAI Compatible", "-openAIServerURL", "http://localhost:1234"])
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        app.typeKey("o", modifierFlags: [.command, .option])
        let window = app.windows["Reader"].firstMatch
        let story = window.descendants(matching: .any)["Try a Short Story"].firstMatch
        if story.waitForExistence(timeout: 10) {
            story.click()
        } else {
            // On the shelf from before.
            window.buttons.matching(NSPredicate(format: "label BEGINSWITH 'The Lamplighter'")).firstMatch.click()
        }
        let page = window.textViews["Text of the book"].firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: 10))
        XCTAssertTrue((page.value as? String)?.contains("forty lamps of Harrow Quay") == true)
        // A word further on is found, and the page isn't lost.
        window.typeKey("f", modifierFlags: .command)
        let find = window.textFields["Find in the book"].firstMatch
        XCTAssertTrue(find.waitForExistence(timeout: 5))
        // The keyboard is in it without a click.
        Thread.sleep(forTimeInterval: 1)
        find.typeText("slippers")
        let back = window.buttons["Back to My Page"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 10))
        XCTAssertTrue(window.staticTexts["1 of 1"].firstMatch.exists)
        XCTAssertTrue((page.value as? String)?.contains("She came out in her slippers") == true)
        back.click()
        XCTAssertTrue(back.waitForNonExistence(timeout: 5))
        XCTAssertTrue((page.value as? String)?.contains("forty lamps of Harrow Quay") == true)
        window.buttons["Done"].firstMatch.click()
        XCTAssertTrue(find.waitForNonExistence(timeout: 5))
        page.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).doubleClick()
        let explain = window.buttons["Explain"].firstMatch
        XCTAssertTrue(explain.waitForExistence(timeout: 5), "words selected should offer what to do with them")
        explain.click()
        XCTAssertTrue(window.staticTexts["Someone in town is lighting a lamp of their own."].waitForExistence(timeout: 20))
        window.buttons["The Story So Far"].firstMatch.click()
        XCTAssertTrue(window.staticTexts.matching(NSPredicate(format: "value BEGINSWITH 'Tomas'")).firstMatch.waitForExistence(timeout: 30))
        window.buttons["Read aloud"].firstMatch.click()
        let stop = window.buttons["Stop reading aloud"].firstMatch
        XCTAssertTrue(stop.waitForExistence(timeout: 5))
        stop.click()
        XCTAssertTrue(window.buttons["Read aloud"].firstMatch.waitForExistence(timeout: 5))
        window.buttons["All books"].firstMatch.click()
        XCTAssertTrue(window.buttons.matching(NSPredicate(format: "label BEGINSWITH 'The Lamplighter'")).firstMatch.waitForExistence(timeout: 5))
    }

    /// A question about a table becomes a sum the app works out itself.
    @MainActor
    func testATableIsAskedAbout() throws {
        let app = launchApp(settings: ["-preferredBackend", "OpenAI Compatible", "-openAIServerURL", "http://localhost:1234"])
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        app.typeKey("b", modifierFlags: [.command, .option])
        let window = app.windows["Tables"].firstMatch
        let example = window.descendants(matching: .any)["Try an Example"].firstMatch
        XCTAssertTrue(example.waitForExistence(timeout: 10))
        example.click()
        let field = window.textFields["Ask about it"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        // One month is looked into, and back again.
        let into = window.menuButtons["Look Into"].firstMatch
        XCTAssertTrue(into.waitForExistence(timeout: 5))
        into.click()
        app.typeKey(.downArrow, modifierFlags: [])
        app.typeKey(.return, modifierFlags: [])
        let back = window.buttons["Back"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        back.click()
        XCTAssertTrue(back.waitForNonExistence(timeout: 5))
        field.click()
        field.typeText("What do I spend on besides the rent?\r")
        let condition = window.buttons["Only where Shop is not Rent. Take away"].firstMatch
        XCTAssertTrue(condition.waitForExistence(timeout: 20), "how it was understood should be shown")
        condition.click()
        XCTAssertTrue(condition.waitForNonExistence(timeout: 5))
        // The rent, in the first row, is the largest there is.
        let rent = window.staticTexts["780.00"].firstMatch
        XCTAssertTrue(rent.waitForExistence(timeout: 5))
        let before = rent.frame.minY
        window.buttons["Amount"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5)).click()
        // The least comes to the top. Where the rent went can't be asked: a row
        // out of sight says it's just below the window, or nowhere.
        let least = window.staticTexts["3.86"].firstMatch
        let isSorted = NSPredicate { _, _ in least.exists && abs(least.frame.minY - before) < 12 }
        wait(for: [expectation(for: isSorted, evaluatedWith: nil)], timeout: 30)
    }

    /// The day's events and to-dos, a briefing on them, and one more typed.
    @MainActor
    func testTheDayIsShownAndAddedTo() throws {
        let app = launchApp(settings: ["-uitestCalendar", "YES", "-usesMacCalendar", "NO", "-preferredBackend", "OpenAI Compatible", "-openAIServerURL", "http://localhost:1234"])
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        app.typeKey("y", modifierFlags: [.command, .option])
        let window = app.windows["Today"].firstMatch
        XCTAssertTrue(window.buttons["Connect"].waitForExistence(timeout: 10))
        window.buttons["Connect"].firstMatch.click()
        XCTAssertTrue(window.staticTexts["Dentist"].waitForExistence(timeout: 10))
        window.buttons["Not done: Pay the rent"].firstMatch.click()
        XCTAssertTrue(window.buttons["Not done: Pay the rent"].waitForNonExistence(timeout: 5))
        window.buttons["Brief Me"].firstMatch.click()
        XCTAssertTrue(window.staticTexts.matching(NSPredicate(format: "value CONTAINS 'clash in the afternoon'")).firstMatch.waitForExistence(timeout: 20))
        let add = window.textFields["Add to the day"].firstMatch
        add.click()
        add.typeText("buy milk\n")
        XCTAssertTrue(window.buttons["Not done: Buy milk"].waitForExistence(timeout: 5))
        // A chat knows of it too.
        app.typeKey("w", modifierFlags: .command)
        let message = app.textFields["Message LocalMind..."].firstMatch
        message.click()
        message.typeText("What do I have tomorrow?\n")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "value CONTAINS 'pack for Vienna' OR label CONTAINS 'pack for Vienna'")).firstMatch.waitForExistence(timeout: 20))
    }

    /// A model works something out with code, and a program it writes is run.
    @MainActor
    func testCodeIsRun() throws {
        let app = launchApp(settings: ["-modelsRunCode", "YES", "-preferredBackend", "OpenAI Compatible", "-openAIServerURL", "http://localhost:1234"])
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        func text(_ part: String) -> XCUIElement {
            app.staticTexts.matching(NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", part, part)).firstMatch
        }
        app.typeText("What do the odd numbers up to 99 come to?")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(text("They come to 2500.").waitForExistence(timeout: 30))
        app.typeText("Write me a program")
        app.typeKey(.return, modifierFlags: [])
        let run = app.buttons["Run"].firstMatch
        XCTAssertTrue(run.waitForExistence(timeout: 30))
        run.click()
        XCTAssertTrue(text("Both: 1610000").waitForExistence(timeout: 15))
    }

    /// An app is made from a sentence, keeps what's put in it, asks the
    /// model, and is changed.
    @MainActor
    func testAMiniAppIsMadeUsedAndChanged() throws {
        let app = launchApp(settings: ["-preferredBackend", "OpenAI Compatible", "-openAIServerURL", "http://localhost:1234"])
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        app.typeKey("u", modifierFlags: [.command, .option])
        let all = app.windows["Mini Apps"].firstMatch
        let wish = all.descendants(matching: .any)["What the app should do"].firstMatch
        XCTAssertTrue(wish.waitForExistence(timeout: 10))
        wish.click()
        wish.typeText("Count my glasses of water")
        all.buttons["Make It"].firstMatch.click()

        let page = app.windows["Water Counter"].firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: 30))
        let web = page.webViews.firstMatch
        XCTAssertTrue(web.staticTexts["Count 0"].waitForExistence(timeout: 20))
        web.buttons["Add one"].click()
        web.buttons["Add one"].click()
        XCTAssertTrue(web.staticTexts["Count 2"].waitForExistence(timeout: 5))
        web.buttons["Ask"].click()
        XCTAssertTrue(web.staticTexts["Counting is fun."].waitForExistence(timeout: 20))
        web.buttons["Break"].click()
        XCTAssertTrue(page.buttons["Have It Fixed"].waitForExistence(timeout: 10))
        page.buttons["Ignore"].firstMatch.click()

        let change = page.descendants(matching: .any)["What to change"].firstMatch
        XCTAssertTrue(change.waitForExistence(timeout: 5))
        change.click()
        change.typeText("Call the button Count it")
        page.buttons["Change It"].firstMatch.click()
        // What was in it is still there, changed or changed back.
        XCTAssertTrue(web.buttons["Count it"].waitForExistence(timeout: 30))
        XCTAssertTrue(web.staticTexts["Count 2"].exists)
        page.buttons["Undo the Change"].firstMatch.click()
        XCTAssertTrue(web.buttons["Add one"].waitForExistence(timeout: 10))
        XCTAssertTrue(web.staticTexts["Count 2"].exists)
    }

    /// A goal becomes steps to tick off, and one of them smaller ones.
    @MainActor
    func testAPlanIsMadeAndTickedOff() throws {
        let app = launchApp(settings: ["-preferredBackend", "OpenAI Compatible", "-openAIServerURL", "http://localhost:1234"])
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        app.typeKey("s", modifierFlags: [.command, .option])
        let window = app.windows["Plans"].firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 10))
        // Another run's plans are listed first.
        if window.buttons["New Plan"].firstMatch.waitForExistence(timeout: 2) { window.buttons["New Plan"].firstMatch.click() }
        let goal = window.descendants(matching: .any)["Goal"].firstMatch
        XCTAssertTrue(goal.waitForExistence(timeout: 10))
        goal.click()
        goal.typeText("Move to a new flat")
        window.buttons["Make a Plan"].firstMatch.click()
        let first = window.buttons["Not done: Compare three movers"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 20))
        first.click()
        XCTAssertTrue(window.staticTexts["1 of 4 done"].waitForExistence(timeout: 5))
        window.menuButtons["More for Tell the landlord"].firstMatch.click()
        app.menuItems["Break It Down"].firstMatch.click()
        XCTAssertTrue(window.staticTexts["Call each one"].waitForExistence(timeout: 20))
        window.buttons["All plans"].firstMatch.click()
        XCTAssertTrue(window.buttons["Move to a new flat, 1 of 4 done"].waitForExistence(timeout: 5))
    }

    /// An email is written from a few words, then shortened.
    @MainActor
    func testAnEmailIsWritten() throws {
        let app = launchApp(settings: ["-preferredBackend", "OpenAI Compatible", "-openAIServerURL", "http://localhost:1234"])
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        app.typeKey("k", modifierFlags: [.command, .option])
        let window = app.windows["Write"].firstMatch
        let points = window.textViews["What you want to say"].firstMatch
        XCTAssertTrue(points.waitForExistence(timeout: 10))
        points.click()
        points.typeText("Can't come Friday, next week instead?")
        app.typeKey(.return, modifierFlags: .command)
        let draft = window.textViews["Draft"].firstMatch
        XCTAssertTrue(draft.waitForExistence(timeout: 20))
        func reads(_ words: String) -> XCTestExpectation {
            expectation(for: NSPredicate { _, _ in (draft.value as? String) == words }, evaluatedWith: nil)
        }
        wait(for: [reads("Dear Ana,\n\nI'm sorry, but I can't come on Friday. Could we meet next week instead?\n\nBest regards")], timeout: 20)
        XCTAssertEqual(window.textFields["Subject"].firstMatch.value as? String, "Our meeting on Friday")
        window.buttons["Shorter"].firstMatch.click()
        wait(for: [reads("Ana, I can't make Friday. Next week?")], timeout: 20)
        XCTAssertTrue(window.staticTexts["2 of 2"].exists)
        window.buttons["The version before"].firstMatch.click()
        XCTAssertTrue((draft.value as? String)?.hasPrefix("Dear Ana") == true)
    }

    /// The model plays the other side, and says how it went when asked.
    @MainActor
    func testAnInterviewIsPractised() throws {
        let app = launchApp(settings: ["-preferredBackend", "OpenAI Compatible", "-openAIServerURL", "http://localhost:1234"])
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        app.menuBars.menuBarItems["File"].click()
        app.menuBars.menuItems["Practice a Conversation…"].click()
        let field = app.sheets.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("Beekeeper")
        app.sheets.buttons["Start"].click()
        XCTAssertTrue(app.staticTexts["Good morning, please sit down. What brings you to us?"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.buttons["Give me a hint"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["How did I do?"].exists, "nothing has been said yet")
        app.typeText("I have kept bees for years.\r")
        let feedback = app.buttons["How did I do?"].firstMatch
        XCTAssertTrue(feedback.waitForExistence(timeout: 20))
        feedback.click()
        XCTAssertTrue(app.staticTexts["You were clear about your experience. Say next time what you did yourself."].waitForExistence(timeout: 20))
    }

    /// Corrections are taken one by one, and taken back.
    @MainActor
    func testATextIsProofread() throws {
        let app = launchApp(settings: ["-preferredBackend", "OpenAI Compatible", "-openAIServerURL", "http://localhost:1234"])
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        app.typeKey("g", modifierFlags: [.command, .option])
        let window = app.windows["Proofread"].firstMatch
        let text = window.textViews["Text to proofread"].firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 10))
        text.click()
        text.typeText("Every garden needs bees. I has two apple and a pear.")
        app.typeKey(.return, modifierFlags: .command)
        let has = window.buttons["Grammar: have instead of has"].firstMatch
        XCTAssertTrue(has.waitForExistence(timeout: 20))
        XCTAssertTrue(window.staticTexts["2 suggestions"].exists)
        window.buttons["Apply"].firstMatch.click()
        XCTAssertTrue(window.staticTexts["1 suggestion"].waitForExistence(timeout: 5))
        XCTAssertEqual(text.value as? String, "Every garden needs bees. I have two apple and a pear.")
        text.click()
        app.typeKey("z", modifierFlags: .command)
        XCTAssertEqual(text.value as? String, "Every garden needs bees. I has two apple and a pear.")
        XCTAssertTrue(window.staticTexts["2 suggestions"].waitForExistence(timeout: 5), "what's taken back can be chosen again")
        window.links["Why?"].firstMatch.click()
        XCTAssertTrue(window.staticTexts["After I, it is have."].waitForExistence(timeout: 20))
        window.buttons["Apply All"].firstMatch.click()
        XCTAssertEqual(text.value as? String, "Every garden needs bees. I have two apples and a pear.")
        XCTAssertTrue(window.staticTexts["All done"].waitForExistence(timeout: 5))
    }

    /// A text typed in the Translate window is translated by itself.
    @MainActor
    func testATextIsTranslated() throws {
        let app = launchApp(settings: ["-preferredBackend", "OpenAI Compatible", "-openAIServerURL", "http://localhost:1234", "-translationTargets", "(bg)"])
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        app.typeKey("l", modifierFlags: [.command, .option])
        let source = app.textViews["Text to translate"].firstMatch
        XCTAssertTrue(source.waitForExistence(timeout: 10))
        source.click()
        source.typeText("Hello, my dear old friend.")
        let translation = app.textViews["Translation"].firstMatch
        let done = NSPredicate { _, _ in (translation.value as? String) == "Здравей, скъпи приятелю." }
        wait(for: [expectation(for: done, evaluatedWith: nil)], timeout: 20)
    }

    /// A report planned, written section by section, and one answer in the end.
    @MainActor
    func testAReportIsWritten() throws {
        let app = launchApp(settings: ["-preferredBackend", "OpenAI Compatible", "-openAIServerURL", "http://localhost:1234"])
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        app.typeKey("e", modifierFlags: [.command, .option])
        let write = app.sheets.buttons["Write Report"].firstMatch
        XCTAssertTrue(write.waitForExistence(timeout: 10))
        XCTAssertFalse(write.isEnabled, "there's nothing to write about yet")
        app.typeText("bees in the city")
        write.click()
        func text(_ part: String) -> XCUIElement {
            app.staticTexts.matching(NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", part, part)).firstMatch
        }
        XCTAssertTrue(text("Writing part").waitForExistence(timeout: 20), "how far it is should show")
        XCTAssertTrue(text("That's the whole report.").waitForExistence(timeout: 30))
        XCTAssertTrue(text("Writing part").waitForNonExistence(timeout: 10))
        XCTAssertTrue(text("Why they come").exists)
    }

    /// A meeting recorded, written down and written up in a new chat.
    @MainActor
    func testAMeetingIsRecordedAndWrittenUp() throws {
        let app = launchApp(settings: ["-uitestRecording", "YES", "-preferredBackend", "OpenAI Compatible", "-openAIServerURL", "http://localhost:1234"])
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        app.typeKey("r", modifierFlags: [.command, .option])
        let pause = app.buttons["Pause"].firstMatch
        XCTAssertTrue(pause.waitForExistence(timeout: 10), "the bar should show while it records")
        pause.click()
        let resume = app.buttons["Resume"].firstMatch
        XCTAssertTrue(resume.waitForExistence(timeout: 5))
        resume.click()
        app.buttons["Stop and Write Up"].firstMatch.click()
        let answer = app.staticTexts.matching(NSPredicate(format: "value == 'I read all of it.' OR label == 'I read all of it.' OR value CONTAINS 'Hello from the test model' OR label CONTAINS 'Hello from the test model' OR value == 'The notes were missing.' OR label == 'The notes were missing.'")).firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 30), "the write-up should come in a new chat")
        XCTAssertFalse(app.buttons["Stop and Write Up"].exists)
    }

    /// A document too long for the model, read part by part and answered from
    /// the notes.
    @MainActor
    func testAWholeDocumentIsSummarized() throws {
        let app = launchApp(settings: ["-preferredBackend", "OpenAI Compatible", "-openAIServerURL", "http://localhost:1234"])
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        let text = (1...900).map { "Clause \($0). The parties agree on matter \($0) in writing, until they say otherwise." }.joined(separator: "\n\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        let field = app.textFields["Message LocalMind..."].firstMatch
        field.click()
        app.typeKey("v", modifierFlags: .command)
        // The server doesn't say how much its model reads, so nothing is
        // said about the length: it's asked from the file's own menu.
        let chip = app.staticTexts["Pasted text"].firstMatch
        XCTAssertTrue(chip.waitForExistence(timeout: 10), "a long paste should wait as a file")
        chip.rightClick()
        app.menuItems["Read All of It"].firstMatch.click()
        field.click()
        field.typeText("What is agreed?")
        let send = app.buttons["Send"].firstMatch
        expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: send)
        waitForExpectations(timeout: 20)
        send.click()
        let reading = app.staticTexts.matching(NSPredicate(format: "value BEGINSWITH 'Reading part' OR label BEGINSWITH 'Reading part'")).firstMatch
        XCTAssertTrue(reading.waitForExistence(timeout: 10), "it should say how far it has read")
        let answer = app.staticTexts.matching(NSPredicate(format: "value == 'I read all of it.' OR label == 'I read all of it.'")).firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 60), "the answer should come from the notes")
    }

    /// Cards about a topic, gone through once, and a quiz of them.
    @MainActor
    func testFlashcardsAreMadeAndStudied() throws {
        let app = launchApp(settings: ["-preferredBackend", "OpenAI Compatible", "-openAIServerURL", "http://localhost:1234"])
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        Thread.sleep(forTimeInterval: 4)
        app.typeKey("y", modifierFlags: [.command, .shift])
        let topic = app.sheets.textFields.firstMatch
        XCTAssertTrue(topic.waitForExistence(timeout: 5), "⇧⌘Y should open Study")
        topic.click()
        topic.typeText("Bees\n")

        let study = app.sheets.buttons["Study 3 Cards"].firstMatch
        XCTAssertTrue(study.waitForExistence(timeout: 20), "the deck should open once it's made")
        study.click()
        for _ in 1...3 {
            let show = app.sheets.buttons["Show Answer"].firstMatch
            XCTAssertTrue(show.waitForExistence(timeout: 5))
            show.click()
            app.sheets.buttons["Knew It"].firstMatch.click()
        }
        let back = app.sheets.buttons["Back to the Deck"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 5), "three cards known should be the end of it")
        back.click()
        app.sheets.buttons["Take a Quiz"].firstMatch.click()
        XCTAssertTrue(app.sheets.staticTexts["Question 1 of 3"].waitForExistence(timeout: 5))
        app.sheets.buttons["Honey"].firstMatch.click()
        XCTAssertTrue(app.sheets.buttons["Next"].firstMatch.isEnabled)
        app.sheets.buttons["Next"].firstMatch.click()
        app.sheets.buttons["Honey"].firstMatch.click()
        app.sheets.buttons["Next"].firstMatch.click()
        app.sheets.buttons["Honey"].firstMatch.click()
        app.sheets.buttons["See Result"].firstMatch.click()
        app.sheets.buttons["Try the Missed Ones Again"].firstMatch.click()
        XCTAssertTrue(app.sheets.staticTexts["Question 1 of 2"].waitForExistence(timeout: 5), "honey is the answer to one of the three")
        app.sheets.buttons["Done"].firstMatch.click()

        // Found again by its name.
        XCTAssertTrue(app.sheets.firstMatch.waitForNonExistence(timeout: 5))
        app.typeKey("k", modifierFlags: .command)
        Thread.sleep(forTimeInterval: 1)
        app.typeText("bees")
        Thread.sleep(forTimeInterval: 1)
        app.typeText("\r")
        XCTAssertTrue(app.sheets.buttons["Take a Quiz"].firstMatch.waitForExistence(timeout: 5), "⌘K should open the deck")

        // Asked once more with the answers typed.
        app.sheets.menuButtons["More"].firstMatch.click()
        app.menuItems["Type the Answers"].firstMatch.click()
        app.sheets.buttons.matching(NSPredicate(format: "label == 'Go Through All' OR label BEGINSWITH 'Study '")).firstMatch.click()
        XCTAssertTrue(app.sheets.textFields.firstMatch.waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 1)
        app.typeText("nectar\r")
        XCTAssertTrue(app.sheets.buttons["Didn't Know"].firstMatch.waitForExistence(timeout: 5), "Return should show the answer")
        app.typeText("2")
        XCTAssertTrue(app.sheets.textFields.firstMatch.waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 1)
        app.typeText("honey\r")
        XCTAssertTrue(app.sheets.buttons["Didn't Know"].firstMatch.waitForExistence(timeout: 5), "the next card should have the keyboard too")
    }

    /// A web page added to the documents, and the text that was read in it.
    @MainActor
    func testADocumentsTextCanBeRead() throws {
        let app = launchApp()
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        app.buttons["Chat with your documents"].firstMatch.click()
        let addButton = app.sheets.menuButtons["Add Documents"].firstMatch
        guard addButton.waitForExistence(timeout: 10) else {
            return XCTFail("the documents window should have an Add button")
        }
        addButton.click()
        app.menuItems["Web Page…"].firstMatch.click()
        app.typeText("http://localhost:1234/article\r")

        let actions = app.menuButtons.matching(NSPredicate(format: "label BEGINSWITH 'Actions for Keeping bees'")).firstMatch
        guard actions.waitForExistence(timeout: 30) else {
            return XCTFail("the page should be listed with a menu")
        }
        actions.click()
        app.menuItems["Show Text"].firstMatch.click()
        let search = app.textFields["Find in text"].firstMatch
        guard search.waitForExistence(timeout: 10) else {
            return XCTFail("Show Text should open the page's text")
        }
        search.click()
        search.typeText("bees")
        let count = app.staticTexts.matching(NSPredicate(format: "value BEGINSWITH '1 of ' OR label BEGINSWITH '1 of '")).firstMatch
        XCTAssertTrue(count.waitForExistence(timeout: 5), "the search should say how many it found")
        let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        picture.name = "Tool document text"
        picture.lifetime = .keepAlways
        add(picture)

        // Asked about by itself: it waits in a new chat's message box.
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(search.waitForNonExistence(timeout: 5))
        actions.click()
        app.menuItems["Ask About It…"].firstMatch.click()
        let waiting = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Remove Keeping bees'")).firstMatch
        XCTAssertTrue(waiting.waitForExistence(timeout: 10), "the page should be in the message box")
    }

    /// A source under an answer shows the passage that was used.
    @MainActor
    func testASourceShowsWhatWasUsedOfIt() throws {
        let app = launchApp(settings: ["-preferredBackend", "OpenAI Compatible", "-openAIServerURL", "http://localhost:1234", "-useKnowledgeBase", "YES"])
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        app.buttons["Chat with your documents"].firstMatch.click()
        let addButton = app.sheets.menuButtons["Add Documents"].firstMatch
        guard addButton.waitForExistence(timeout: 10) else {
            return XCTFail("the documents window should have an Add button")
        }
        addButton.click()
        app.menuItems["Web Page…"].firstMatch.click()
        app.typeText("http://localhost:1234/article\r")
        XCTAssertTrue(app.menuButtons.matching(NSPredicate(format: "label BEGINSWITH 'Actions for Keeping bees'")).firstMatch.waitForExistence(timeout: 30))
        app.typeKey(.escape, modifierFlags: [])

        let field = app.textFields["Message LocalMind..."].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("When can the first honey be taken from the hive, in one word?")
        let send = app.buttons["Send"].firstMatch
        expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: send)
        waitForExpectations(timeout: 20)
        send.click()

        let source = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Source: Keeping bees'")).firstMatch
        guard source.waitForExistence(timeout: 30) else {
            return XCTFail("the answer should name the page as its source")
        }
        source.click()
        XCTAssertTrue(app.popovers.buttons["Open Web Page"].firstMatch.waitForExistence(timeout: 5))
        let passage = app.popovers.staticTexts.matching(NSPredicate(format: "value CONTAINS 'taken in June' OR label CONTAINS 'taken in June'")).firstMatch
        XCTAssertTrue(passage.exists, "the passage should be there to read")
        app.typeKey(.escape, modifierFlags: [])

        // The number in the answer shows it too.
        let number = app.links["[1]"].firstMatch
        guard number.waitForExistence(timeout: 5) else {
            return XCTFail("the number should be a link\n\(app.windows.firstMatch.debugDescription)")
        }
        number.click()
        XCTAssertTrue(app.popovers.buttons["Open Web Page"].firstMatch.waitForExistence(timeout: 5))
        let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        picture.name = "Tool passage of a number"
        picture.lifetime = .keepAlways
        add(picture)
    }

    /// A word selected in an answer is quoted alone, and what's typed next
    /// goes under the quote instead of replacing it.
    @MainActor
    func testSelectedWordsAreQuotedInAReply() throws {
        let app = launchApp(settings: ["-preferredBackend", "OpenAI Compatible", "-openAIServerURL", "http://localhost:1234"])
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        let field = app.textFields["Message LocalMind..."].firstMatch
        field.click()
        field.typeText("Say hello")
        let send = app.buttons["Send"].firstMatch
        expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: send)
        waitForExpectations(timeout: 20)
        send.click()

        let answer = app.staticTexts.matching(
            NSPredicate(format: "value == 'Hello from the test model.' OR label == 'Hello from the test model.'")
        ).firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 20), "no answer came")
        XCTAssertTrue(app.menuBars.menuBarItems["Chat"].waitForExistence(timeout: 5))
        answer.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)).doubleClick()
        app.typeKey("r", modifierFlags: [.command, .shift])
        Thread.sleep(forTimeInterval: 1)
        app.typeText("Why this word?")
        Thread.sleep(forTimeInterval: 1)
        let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        picture.name = "Tool quoted words"
        picture.lifetime = .keepAlways
        add(picture)
        let written = app.textFields["Message"].firstMatch.value as? String ?? ""
        XCTAssertEqual(written.filter { !$0.isNewline }, "> HelloWhy this word?")
    }

    /// Settings → Providers says what Ollama has in memory, and frees it.
    @MainActor
    func testAModelInMemoryCanBeFreed() throws {
        let app = launchApp(settings: ["-preferredBackend", "Ollama", "-ollamaAddress", "http://localhost:1234"])
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        app.typeKey(",", modifierFlags: .command)
        let providers = app.toolbars.buttons["Providers"].firstMatch
        guard providers.waitForExistence(timeout: 10) else {
            return XCTFail("Settings window did not appear")
        }
        providers.click()

        let free = app.buttons["Unload test-model:4b"].firstMatch
        guard free.waitForExistence(timeout: 20) else {
            return XCTFail("the model in memory should have a button that frees it")
        }
        let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        picture.name = "Tool models in memory"
        picture.lifetime = .keepAlways
        add(picture)
        XCTAssertTrue(app.buttons["Update test-model:9b"].firstMatch.exists)
        free.click()
        XCTAssertTrue(free.waitForNonExistence(timeout: 10), "a freed model shouldn't be listed as in memory")
    }

    /// Every Settings tab draws: a tab whose view traps on first show would
    /// only be found by someone clicking it.
    @MainActor
    func testEverySettingsTabOpens() throws {
        let app = launchApp()
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }

        app.typeKey(",", modifierFlags: .command)
        guard app.buttons["General"].firstMatch.waitForExistence(timeout: 10) else {
            return XCTFail("Settings window did not appear")
        }

        let tabs = ["General", "Profile", "Providers", "Chat", "Data", "Agents",
                    "Automations", "Tools", "MCP Servers", "Usage", "About"]
        for name in tabs {
            let inToolbar = app.toolbars.buttons[name].firstMatch
            let tab = inToolbar.exists ? inToolbar : app.buttons[name].firstMatch
            guard tab.waitForExistence(timeout: 5) else {
                return XCTFail("Settings has no \(name) tab")
            }
            tab.click()
            XCTAssertEqual(app.state, .runningForeground, "the app quit on opening the \(name) tab")
        }
    }

    /// The Focus Timer is its own window, opened from the Window menu.
    @MainActor
    func testFocusTimerWindowOpens() throws {
        let app = launchApp()
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }

        app.menuBars.menuBarItems["Window"].click()
        app.menuBars.menuBarItems["Window"].menuItems["Focus Timer"].firstMatch.click()
        XCTAssertTrue(
            app.windows["Focus Timer"].waitForExistence(timeout: 10),
            "the Focus Timer window should open"
        )
    }

    /// They could only be opened from a chat.
    @MainActor
    func testYourDocumentsOpenWithTheKeyboard() throws {
        let app = launchApp()
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        app.typeKey("d", modifierFlags: [.command, .shift])
        let title = app.sheets.staticTexts["Your Documents"]
        XCTAssertTrue(title.waitForExistence(timeout: 5), "⇧⌘D should open Your Documents")
        app.sheets.buttons["Done"].firstMatch.click()
        XCTAssertTrue(title.waitForNonExistence(timeout: 5), "Done should close it")
    }

    /// ⌘K finds a command by what's typed and Return runs it.
    @MainActor
    func testCommandKGoesToWhatIsTyped() throws {
        let app = launchApp()
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        app.typeKey("k", modifierFlags: .command)
        let field = app.textFields["Go to a chat, do something, or ask…"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), "⌘K should open the list")
        Thread.sleep(forTimeInterval: 1)
        app.typeText("library")
        XCTAssertTrue(app.buttons["Your Documents"].waitForExistence(timeout: 5), "other words for it should find it")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(app.sheets.staticTexts["Your Documents"].waitForExistence(timeout: 5), "Return should open it")
        XCTAssertFalse(field.exists, "and close the list")
        app.sheets.buttons["Done"].firstMatch.click()

        Thread.sleep(forTimeInterval: 1)
        app.typeKey("k", modifierFlags: .command)
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(field.waitForNonExistence(timeout: 5), "Esc should close it")

        app.typeKey("k", modifierFlags: .command)
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 1)
        app.typeText("1240*0.2")
        XCTAssertTrue(app.buttons["1240 * 0.2 = 248"].waitForExistence(timeout: 5), "a sum should be worked out as it's typed")
        app.typeKey("a", modifierFlags: .command)
        app.typeText("library")
        let row = app.buttons["Your Documents"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.click()
        XCTAssertTrue(app.sheets.staticTexts["Your Documents"].waitForExistence(timeout: 5), "a click should open it too")
    }

    /// The app carries on in the menu bar with every window closed. File →
    /// New Conversation has to bring one back: it stands where New Window was.
    @MainActor
    func testNewChatOpensAWindowWhenNoneIsOpen() throws {
        let app = launchApp()
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }

        app.windows.firstMatch.buttons[XCUIIdentifierCloseWindow].click()
        let welcome = app.staticTexts["What can I help you with?"]
        XCTAssertTrue(welcome.waitForNonExistence(timeout: 5), "the window should close")

        let file = app.menuBars.menuBarItems["File"]
        file.click()
        let newChat = file.menuItems
            .matching(NSPredicate(format: "title IN %@", ["New Conversation", "New Tab"]))
            .firstMatch
        newChat.click()
        XCTAssertTrue(reachWelcome(app), "a window with a new chat should open")
    }

    /// The first-run wizard, as a new user meets it, through to the chat.
    /// Shown only on a machine with no chats, such as CI's.
    @MainActor
    func testFirstRunWizardReachesTheChat() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-hasCompletedOnboarding", "NO", "--uitest-autosignin"]
        app.launch()

        // Its first button: the sign-in screen has the same title.
        let getStarted = app.buttons["Get Started"]
        guard getStarted.waitForExistence(timeout: 15) else {
            throw XCTSkip("This machine has chats, so the first-run wizard doesn't show")
        }
        getStarted.click()
        XCTAssertTrue(app.staticTexts["Set up your AI"].waitForExistence(timeout: 5), "the AI setup step should follow")

        // "Continue" once a backend is found; CI has none.
        let continueButton = app.buttons["Continue"]
        (continueButton.exists ? continueButton : app.buttons["Skip for now"]).click()
        XCTAssertTrue(app.staticTexts["What LocalMind can do"].waitForExistence(timeout: 5), "the features step should follow")

        app.buttons["Start Chatting"].click()
        XCTAssertTrue(app.staticTexts["What LocalMind can do"].waitForNonExistence(timeout: 5), "the wizard should close")
        XCTAssertTrue(reachWelcome(app), "the chat should be waiting behind it")
    }

    /// A message sent gets its answer: the app's main path, from the message
    /// field to the streamed reply. Runs against scripts/fake-model-server.py,
    /// which CI starts on LM Studio's port and says so with
    /// TEST_RUNNER_LOCALMIND_FAKE_MODEL=1.
    @MainActor
    func testSendingAMessageShowsTheReply() throws {
        guard ProcessInfo.processInfo.environment["LOCALMIND_FAKE_MODEL"] == "1" else {
            throw XCTSkip("Needs scripts/fake-model-server.py running; CI starts it")
        }
        // That server, for this launch only, over Apple Intelligence or an
        // Ollama on the machine.
        let app = launchApp(settings: [
            "-preferredBackend", "OpenAI Compatible",
            "-openAIServerURL", "http://localhost:1234",
        ])
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }

        let field = app.textFields["Message LocalMind..."].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "message input should exist")
        // Sending needs a connected backend; finding the server can take a
        // probe or two after launch.
        let send = app.buttons["Send"].firstMatch
        field.click()
        field.typeText("Say hello")
        let connected = NSPredicate(format: "isEnabled == true")
        expectation(for: connected, evaluatedWith: send)
        waitForExpectations(timeout: 20)
        send.click()

        // Selectable text keeps its words in the value, not the label.
        let reply = "Hello from the test model."
        let answer = app.staticTexts
            .matching(NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", reply, reply))
            .firstMatch
        guard answer.waitForExistence(timeout: 30) else {
            print("UI tree when the reply didn't appear:\n\(app.debugDescription)")
            return XCTFail("the model's reply should appear in the chat")
        }
    }

    /// The bubble's field stays where it is while an answer grows above it.
    /// The window crept down with each line, until the field was behind the
    /// Dock.
    @MainActor
    func testTheBubblesFieldStaysPutUnderALongAnswer() throws {
        guard ProcessInfo.processInfo.environment["LOCALMIND_FAKE_MODEL"] == "1" else {
            throw XCTSkip("Needs scripts/fake-model-server.py running; CI starts it")
        }
        let app = launchApp(settings: [
            "-preferredBackend", "OpenAI Compatible",
            "-openAIServerURL", "http://localhost:1234",
            "-enableGlobalShortcut", "YES",
            "-bubbleWindowAlwaysOnTop", "YES",
        ])
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        Thread.sleep(forTimeInterval: 4) // for the server to be found
        app.typeKey(.space, modifierFlags: .option)
        let field = app.textFields["Ask LocalMind..."].firstMatch
        guard field.waitForExistence(timeout: 5) else {
            print("UI tree without the bubble:\n\(app.debugDescription)")
            return XCTFail("the shortcut should open the bubble")
        }
        let before = field.frame
        app.typeText("Give me a long answer\r")
        let end = NSPredicate(format: "value CONTAINS 'everything' OR label CONTAINS 'everything'")
        XCTAssertTrue(app.staticTexts.matching(end).firstMatch.waitForExistence(timeout: 30), "the answer should appear")
        XCTAssertEqual(field.frame.midY, before.midY, accuracy: 3)
    }

    /// A file copied in the Finder goes with a question asked in the bubble,
    /// which took only screenshots.
    @MainActor
    func testTheBubbleTakesAFile() throws {
        guard ProcessInfo.processInfo.environment["LOCALMIND_FAKE_MODEL"] == "1" else {
            throw XCTSkip("Needs scripts/fake-model-server.py running; CI starts it")
        }
        let app = launchApp(settings: [
            "-preferredBackend", "OpenAI Compatible",
            "-openAIServerURL", "http://localhost:1234",
            "-enableGlobalShortcut", "YES",
        ])
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        Thread.sleep(forTimeInterval: 4) // for the server to be found
        app.typeKey(.space, modifierFlags: .option)
        XCTAssertTrue(app.textFields["Ask LocalMind..."].firstMatch.waitForExistence(timeout: 5), "the shortcut should open the bubble")

        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([someFile as NSURL])
        app.typeKey("v", modifierFlags: .command)
        let remove = app.buttons["Remove \(someFile.lastPathComponent)"].firstMatch
        guard remove.waitForExistence(timeout: 15) else {
            print("UI tree without the file:\n\(app.debugDescription)")
            return XCTFail("the file should wait with the question")
        }
        app.typeText("What is this about?")
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "Tool bubble file"
        shot.lifetime = .keepAlways
        add(shot)
        app.typeText("\r")
        let reply = "Hello from the test model."
        let answer = app.staticTexts.matching(NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", reply, reply)).firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 30), "the answer should appear")
        XCTAssertFalse(remove.exists, "the file went with the question")
    }

    /// What's typed in the message box goes along to an agent team, which
    /// takes files too. It opened empty, and took only text.
    @MainActor
    func testAnAgentTeamTakesTheMessageAndAFile() throws {
        guard ProcessInfo.processInfo.environment["LOCALMIND_FAKE_MODEL"] == "1" else {
            throw XCTSkip("Needs scripts/fake-model-server.py running; CI starts it")
        }
        let app = launchApp(settings: [
            "-preferredBackend", "OpenAI Compatible",
            "-openAIServerURL", "http://localhost:1234",
        ])
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        Thread.sleep(forTimeInterval: 4) // for the server to be found
        app.typeText("What is this about?")
        app.buttons["Ask multiple agents"].firstMatch.click()
        let run = app.sheets.buttons["Run"].firstMatch
        XCTAssertTrue(run.waitForExistence(timeout: 5))
        XCTAssertTrue(run.isEnabled, "the message should have come along")

        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([someFile as NSURL])
        app.typeKey("v", modifierFlags: .command)
        XCTAssertTrue(app.buttons["Remove \(someFile.lastPathComponent)"].firstMatch.waitForExistence(timeout: 15), "the file should wait with the prompt")
        run.click()
        let reply = "Hello from the test model."
        let answer = app.sheets.staticTexts.matching(NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", reply, reply)).firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 30), "the answers should appear")
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "Tool team file"
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// Return while an answer is being written keeps the message until it's
    /// done, then sends it.
    @MainActor
    func testAMessageTypedDuringAnAnswerGoesNext() throws {
        guard ProcessInfo.processInfo.environment["LOCALMIND_FAKE_MODEL"] == "1" else {
            throw XCTSkip("Needs scripts/fake-model-server.py running; CI starts it")
        }
        let app = launchApp(settings: [
            "-preferredBackend", "OpenAI Compatible",
            "-openAIServerURL", "http://localhost:1234",
        ])
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        let field = app.textFields["Message LocalMind..."].firstMatch
        let send = app.buttons["Send"].firstMatch
        field.click()
        field.typeText("Take your time")
        expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: send)
        waitForExpectations(timeout: 20)
        field.typeText("\r")
        XCTAssertTrue(app.buttons["Stop"].firstMatch.waitForExistence(timeout: 5), "the answer should be on its way")
        app.typeText("Say hello\r")
        guard app.buttons["Remove waiting message"].firstMatch.waitForExistence(timeout: 5) else {
            print("UI tree without a waiting message:\n\(app.debugDescription)")
            return XCTFail("the message should be shown waiting")
        }
        let reply = "Hello from the test model."
        let answers = app.staticTexts.matching(NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", reply, reply))
        expectation(for: NSPredicate(format: "count >= 2"), evaluatedWith: answers)
        waitForExpectations(timeout: 40)
        XCTAssertFalse(app.buttons["Remove waiting message"].firstMatch.exists)

        // Stopped before its first word, a question can be asked again.
        app.typeText("Think first\r")
        XCTAssertTrue(app.buttons["Stop"].firstMatch.waitForExistence(timeout: 5))
        app.typeKey(.escape, modifierFlags: [])
        let answerNow = app.buttons["Answer Now"].firstMatch
        guard answerNow.waitForExistence(timeout: 5) else {
            print("UI tree without Answer Now:\n\(app.debugDescription)")
            return XCTFail("the unanswered question should offer to be answered")
        }
        answerNow.click()
        expectation(for: NSPredicate(format: "count >= 3"), evaluatedWith: answers)
        waitForExpectations(timeout: 30)
        XCTAssertFalse(answerNow.exists)
    }

    /// A message sent while the chat is scrolled up brings the chat to its
    /// answer. The animated scroll there never settled: the app froze.
    @MainActor
    func testSendingFromFurtherUpTheChatShowsTheReply() throws {
        guard ProcessInfo.processInfo.environment["LOCALMIND_FAKE_MODEL"] == "1" else {
            throw XCTSkip("Needs scripts/fake-model-server.py running; CI starts it")
        }
        let app = launchApp(settings: [
            "-preferredBackend", "OpenAI Compatible",
            "-openAIServerURL", "http://localhost:1234",
        ])
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        let field = app.textFields["Message LocalMind..."].firstMatch
        let send = app.buttons["Send"].firstMatch
        func shows(_ text: String) -> XCUIElement {
            app.staticTexts.matching(NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", text, text)).firstMatch
        }
        func ask(_ question: String) {
            field.click()
            field.typeText(question)
            expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: send)
            waitForExpectations(timeout: 20)
            send.click()
        }

        ask("Give me a long answer")
        XCTAssertTrue(shows("everything").waitForExistence(timeout: 30), "the long reply should appear")

        // Finding words at the start of the long answer shows them, not the
        // middle of the answer.
        app.typeKey("f", modifierFlags: .command)
        app.typeText("Comparing")
        let heading = shows("Comparing options")
        expectation(for: NSPredicate(format: "isHittable == true"), evaluatedWith: heading)
        waitForExpectations(timeout: 10)
        app.typeKey(.escape, modifierFlags: [])

        // Finding the question goes back up to it.
        app.typeKey("f", modifierFlags: .command)
        app.typeText("Give me")
        app.typeKey(.escape, modifierFlags: [])

        ask("Say hello")
        XCTAssertTrue(shows("Hello from the test model.").waitForExistence(timeout: 30), "the reply should come into view")
    }

    /// A tool of an MCP server from being asked for to its answer: allowed,
    /// it asks where to send the parcel, and what it returns is shown. Then
    /// one of the server's prompts from "/".
    @MainActor
    func testAToolAsksAQuestionAndShowsAPicture() throws {
        guard ProcessInfo.processInfo.environment["LOCALMIND_FAKE_MODEL"] == "1" else {
            throw XCTSkip("Needs scripts/fake-model-server.py running; CI starts it")
        }
        let servers = #"[{"name":"Parcel Shop","enabled":true,"transport":{"type":"http","url":"http://127.0.0.1:1234/mcp"}}]"#
        let app = launchApp(settings: [
            "-preferredBackend", "OpenAI Compatible",
            "-openAIServerURL", "http://localhost:1234",
            // Data, the way a property list writes it.
            "-mcpServerConfigs", "<" + servers.utf8.map { String(format: "%02x", $0) }.joined() + ">",
        ])
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        func picture(_ name: String) {
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
        }
        let field = app.textFields["Message LocalMind..."].firstMatch
        let send = app.buttons["Send"].firstMatch
        Thread.sleep(forTimeInterval: 2) // for the server to be connected
        field.click()
        field.typeText("Send a parcel")
        expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: send)
        waitForExpectations(timeout: 20)
        send.click()

        // In the sheet: the Touch Bar has the same buttons.
        let allow = app.sheets.buttons["Allow once"].firstMatch
        XCTAssertTrue(allow.waitForExistence(timeout: 20), "the tool should wait to be allowed")
        picture("Tool approval")
        allow.click()
        let street = app.textFields["Street"].firstMatch
        XCTAssertTrue(street.waitForExistence(timeout: 20), "the tool's question should be asked")
        Thread.sleep(forTimeInterval: 0.5)
        picture("Tool question")
        app.typeText("Main Street 5\r")

        let answer = app.staticTexts.matching(NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", "The shop says: sent to Main Street 5", "The shop says: sent to Main Street 5")).firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 20), "the answer should have what the tool was told")
        XCTAssertFalse(street.exists)
        let label = app.images.matching(NSPredicate(format: "label BEGINSWITH 'Picture from'")).firstMatch
        XCTAssertTrue(label.waitForExistence(timeout: 5), "the tool's picture should be shown")
        picture("Tool picture")

        let next = app.textFields["Message"].firstMatch
        let box = next.exists ? next : field
        box.click()
        app.typeText("/parcel")
        Thread.sleep(forTimeInterval: 0.5)
        picture("Server prompts")
        app.typeText("\r")
        let number = app.textFields["Number"].firstMatch
        XCTAssertTrue(number.waitForExistence(timeout: 10), "the prompt should ask for the number")
        Thread.sleep(forTimeInterval: 0.5)
        app.typeText("42\r")
        let filled = app.textFields.matching(NSPredicate(format: "value == 'Where is parcel 42?'")).firstMatch
        XCTAssertTrue(filled.waitForExistence(timeout: 10), "the prompt should be in the message box")
    }

    /// The light bulb beside the message box, for a model that thinks.
    @MainActor
    func testTheLightBulbStopsAModelThinkingFirst() throws {
        guard ProcessInfo.processInfo.environment["LOCALMIND_FAKE_MODEL"] == "1" else {
            throw XCTSkip("Needs scripts/fake-model-server.py running; CI starts it")
        }
        let app = launchApp(settings: [
            "-preferredBackend", "OpenAI Compatible",
            "-openAIServerURL", "http://localhost:1234",
        ])
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        let field = app.textFields["Message LocalMind..."].firstMatch
        let send = app.buttons["Send"].firstMatch
        let bulb = app.buttons["Think before answering"].firstMatch
        XCTAssertTrue(bulb.waitForExistence(timeout: 20), "a model that thinks should have the switch")
        func ask(expecting answer: String) {
            field.click()
            field.typeText("Did you think?")
            expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: send)
            waitForExpectations(timeout: 20)
            send.click()
            let text = app.staticTexts.matching(NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", answer, answer)).firstMatch
            XCTAssertTrue(text.waitForExistence(timeout: 20), answer)
        }
        ask(expecting: "I thought it over.")
        XCTAssertEqual(bulb.value as? String, "On")
        bulb.click()
        XCTAssertEqual(bulb.value as? String, "Off")
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "Tool bulb"
        shot.lifetime = .keepAlways
        add(shot)
        ask(expecting: "Not this time.")
    }

    /// A page the model wrote runs in a window of its own, offline until
    /// it's allowed to load things.
    @MainActor
    func testAPageTheModelWroteCanBePreviewed() throws {
        guard ProcessInfo.processInfo.environment["LOCALMIND_FAKE_MODEL"] == "1" else {
            throw XCTSkip("Needs scripts/fake-model-server.py running; CI starts it")
        }
        let app = launchApp(settings: [
            "-preferredBackend", "OpenAI Compatible",
            "-openAIServerURL", "http://localhost:1234",
        ])
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        let field = app.textFields["Message LocalMind..."].firstMatch
        let send = app.buttons["Send"].firstMatch
        field.click()
        field.typeText("Make me a page")
        expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: send)
        waitForExpectations(timeout: 20)
        send.click()
        let preview = app.buttons["Preview"].firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 30), "a page should have a Preview button")
        preview.click()

        let window = app.windows["Little Page"]
        XCTAssertTrue(window.waitForExistence(timeout: 10), "the page should open in a window named after it")
        func shows(_ text: String) -> Bool {
            // Whole: a heading's value is its level, a number, and asking a
            // number what it contains throws.
            let found = window.staticTexts.matching(NSPredicate(format: "value == %@ OR label == %@", text, text)).firstMatch
            if found.waitForExistence(timeout: 10) { return true }
            print("UI tree of the preview without “\(text)”:\n\(window.debugDescription)")
            return false
        }
        XCTAssertTrue(shows("Kept offline"))
        XCTAssertTrue(shows("Script ran"), "the script is another block of the answer")
        window.buttons["Press me"].firstMatch.click()
        XCTAssertTrue(shows("Pressed 1"))
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "Tool page"
        shot.lifetime = .keepAlways
        add(shot)
        window.buttons["Load from Internet"].firstMatch.click()
        XCTAssertTrue(shows("Reached the server"))
    }

    /// A scan of `pages` pages, which takes a while to read: each page is a
    /// picture of its words.
    private func scan(pages: Int) throws -> URL {
        let size = NSSize(width: 1240, height: 1754)
        let document = PDFDocument()
        for number in 1...pages {
            let picture = NSImage(size: size, flipped: true) { bounds in
                NSColor.white.setFill()
                bounds.fill()
                let text = "BLUE PARROT\nPage \(number)\n" + String(repeating: "The parrot sat in the tree and said nothing at all. ", count: 40)
                (text as NSString).draw(
                    in: bounds.insetBy(dx: 90, dy: 90),
                    withAttributes: [.font: NSFont.systemFont(ofSize: 32), .foregroundColor: NSColor.black]
                )
                return true
            }
            document.insert(try XCTUnwrap(PDFPage(image: picture)), at: number - 1)
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("scan.pdf")
        XCTAssertTrue(document.write(to: url), "the scan should be saved")
        return url
    }

    /// A question sent while its file is still being read waits for it. It
    /// went without the file.
    @MainActor
    func testAQuestionWaitsForItsFile() throws {
        guard ProcessInfo.processInfo.environment["LOCALMIND_FAKE_MODEL"] == "1" else {
            throw XCTSkip("Needs scripts/fake-model-server.py running; CI starts it")
        }
        let file = try scan(pages: 6)
        defer { try? FileManager.default.removeItem(at: file) }
        let app = launchApp(settings: [
            "-preferredBackend", "OpenAI Compatible",
            "-openAIServerURL", "http://localhost:1234",
        ])
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        let field = app.textFields["Message LocalMind..."].firstMatch
        field.click()
        field.typeText("x")
        expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: app.buttons["Send"].firstMatch)
        waitForExpectations(timeout: 20) // the server is found
        app.typeKey(.delete, modifierFlags: [])

        guard let bundle = appBundle else { return XCTFail("the app should be running") }
        open(file, with: bundle)
        let callOff = app.buttons["Stop reading scan.pdf"].firstMatch
        guard callOff.waitForExistence(timeout: 15) else {
            print("UI tree without the file being read:\n\(app.debugDescription)")
            return XCTFail("the file should be shown being read")
        }
        field.click()
        field.typeText("Who is it?\r")
        let note = app.staticTexts["Your message goes as soon as that’s done."].firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 5), "the message should wait for the file")
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "Tool reading"
        shot.lifetime = .keepAlways
        add(shot)

        let reply = "The scan came along."
        let answer = app.staticTexts.matching(NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", reply, reply)).firstMatch
        guard answer.waitForExistence(timeout: 120) else {
            print("UI tree without the answer:\n\(app.debugDescription)")
            return XCTFail("the question should go with the file once it's read")
        }
        XCTAssertFalse(note.exists)
        XCTAssertFalse(callOff.exists)
    }

    /// The versions button took no click in its middle, between the icon and
    /// the number. And with a second window closed, what was typed next went
    /// nowhere.
    @MainActor
    func testEarlierVersionsOpenAndTypingGoesOnAfterAWindowCloses() throws {
        guard ProcessInfo.processInfo.environment["LOCALMIND_FAKE_MODEL"] == "1" else {
            throw XCTSkip("Needs scripts/fake-model-server.py running; CI starts it")
        }
        let app = launchApp(settings: [
            "-preferredBackend", "OpenAI Compatible",
            "-openAIServerURL", "http://localhost:1234",
        ])
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        let field = app.textFields["Message LocalMind..."].firstMatch
        field.click()
        field.typeText("Where do herons nest")
        let send = app.buttons["Send"].firstMatch
        expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: send)
        waitForExpectations(timeout: 20)
        send.click()
        let question = app.staticTexts["Where do herons nest"].firstMatch
        XCTAssertTrue(question.waitForExistence(timeout: 10))
        let reply = "Hello from the test model."
        let answer = app.staticTexts.matching(NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", reply, reply)).firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 20))
        // While it's still answering, the button is Stop.
        XCTAssertTrue(send.waitForExistence(timeout: 20))

        question.hover()
        let edit = app.buttons["Edit"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        edit.click()
        app.typeText(" now")
        app.typeKey(.return, modifierFlags: .command)

        let versions = app.buttons["Earlier versions"].firstMatch
        XCTAssertTrue(versions.waitForExistence(timeout: 10))
        versions.click()
        XCTAssertTrue(app.staticTexts["Earlier Versions"].firstMatch.waitForExistence(timeout: 5),
                      "a click in the middle of the button should open the versions")
        app.typeKey(.escape, modifierFlags: [])

        let windows = app.windows.count
        app.typeKey("n", modifierFlags: [.command, .shift])
        expectation(for: NSPredicate(format: "count == %d", windows + 1), evaluatedWith: app.windows)
        waitForExpectations(timeout: 10)
        app.typeKey("w", modifierFlags: .command)
        expectation(for: NSPredicate(format: "count == %d", windows), evaluatedWith: app.windows)
        waitForExpectations(timeout: 10)
        Thread.sleep(forTimeInterval: 1)
        app.typeText("and in spring")
        let typed = app.textFields["Message"].firstMatch
        XCTAssertTrue(typed.waitForExistence(timeout: 5), "what's typed should land in the message box")
        XCTAssertEqual(typed.value as? String, "and in spring")
    }

    /// A Mermaid diagram was shown as its code.
    @MainActor
    func testADiagramIsDrawn() throws {
        guard ProcessInfo.processInfo.environment["LOCALMIND_FAKE_MODEL"] == "1" else {
            throw XCTSkip("Needs scripts/fake-model-server.py running; CI starts it")
        }
        let app = launchApp(settings: [
            "-preferredBackend", "OpenAI Compatible",
            "-openAIServerURL", "http://localhost:1234",
        ])
        guard reachWelcome(app) else {
            return XCTFail("app did not reach the welcome screen")
        }
        let field = app.textFields["Message LocalMind..."].firstMatch
        field.click()
        field.typeText("Draw me a diagram")
        let send = app.buttons["Send"].firstMatch
        expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: send)
        waitForExpectations(timeout: 20)
        send.click()
        XCTAssertTrue(app.images["Diagram"].firstMatch.waitForExistence(timeout: 30), "the diagram should be drawn")
        // All three: one drawn while the pointer is on its way to the button
        // moves the button from under it.
        expectation(for: NSPredicate(format: "count == 3"), evaluatedWith: app.images.matching(NSPredicate(format: "label == %@", "Diagram")))
        waitForExpectations(timeout: 30)
        Thread.sleep(forTimeInterval: 1)
        let showCode = app.buttons["Show Code"].firstMatch
        XCTAssertTrue(showCode.waitForExistence(timeout: 5))
        showCode.click()
        XCTAssertTrue(app.buttons["Show Diagram"].firstMatch.waitForExistence(timeout: 5))
    }
}
