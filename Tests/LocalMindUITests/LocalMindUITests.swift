//
//  LocalMindUITests.swift
//  LocalMindUITests
//
//  UI smoke tests: launch the real app and click through the primary
//  chrome. These deliberately avoid sending messages (no backend in CI) —
//  they exist to catch broken launch paths, missing views, and dead
//  buttons, the class of bug unit tests can't see.
//

import XCTest

final class LocalMindUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// Launches signed in (creating a guest profile on fresh machines), past
    /// the first-run wizard: on a fresh machine (CI) its sheet covers the
    /// window. Passed as launch arguments, the setting lasts for this launch
    /// only and doesn't touch the machine's saved preferences.
    private func launchApp() -> XCUIApplication {
        let app = XCUIApplication()
        // The setting first: arguments read as settings come in "-key value"
        // pairs, and the flag in front would have been taken for a key.
        app.launchArguments = ["-hasCompletedOnboarding", "YES", "--uitest-autosignin"]
        app.launch()
        return app
    }

    /// Waits for the welcome screen. If it doesn't come, records what was on
    /// screen instead — the element tree in the log and a screenshot in the
    /// result bundle — since nobody can look at a CI machine's screen.
    @MainActor
    private func reachWelcome(_ app: XCUIApplication, timeout: TimeInterval = 15) -> Bool {
        let welcome = app.staticTexts["What can I help you with?"]

        // Launched by the test runner on a hosted CI Mac, the app comes up
        // with its menus but no window, where an ordinary launch on the same
        // machine opens one (the workflow's launch check covers that). So
        // when no window comes, one is opened the way a user would.
        if !app.windows.firstMatch.waitForExistence(timeout: 5) {
            app.menuBars.menuBarItems["File"].click()
            app.menuBars.menuBarItems["File"].menuItems["New Window"].click()
        }
        if welcome.waitForExistence(timeout: timeout) { return true }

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
    }
}
