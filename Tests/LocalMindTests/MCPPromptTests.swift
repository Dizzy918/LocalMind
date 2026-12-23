//
//  MCPPromptTests.swift
//  LocalMindTests
//
//  The prompts MCP servers offer, listed under "/" and asked for.
//

import XCTest
@testable import LocalMind

final class MCPPromptTests: XCTestCase {
    private func prompt(_ name: String, server: String = "GitHub", _ more: [String: Any] = [:]) -> MCPPrompt {
        MCPPrompt(server: server, more.merging(["name": name]) { own, _ in own })!
    }

    func testAPromptIsShownByItsTitleOrAReadableName() {
        XCTAssertEqual(prompt("code_review").title, "Code review")
        XCTAssertEqual(prompt("x", ["title": "Review a pull request"]).title, "Review a pull request")
        XCTAssertNil(MCPPrompt(server: "A", ["title": "No name"]))
        XCTAssertNil(prompt("x").question, "nothing to ask")
    }

    func testWhatItNeedsIsAForm() throws {
        let asking = prompt("review", ["arguments": [
            ["name": "repo_name", "required": true], ["name": "focus", "description": "What to look at"]
        ]])
        guard case .form(let fields) = try XCTUnwrap(asking.question).content else { return XCTFail("no form") }
        XCTAssertEqual(fields.map(\.label), ["Repo name", "Focus"])
        XCTAssertEqual(fields.map(\.isRequired), [true, false])
        XCTAssertEqual(fields[1].details, "What to look at")
    }

    func testItsTextIsWhatItsMessagesSay() {
        let result: [String: Any] = ["messages": [
            ["role": "user", "content": ["type": "text", "text": "Review this:\n"]],
            ["role": "user", "content": ["type": "image", "data": "AA=="]],
            ["role": "user", "content": ["type": "resource", "resource": ["uri": "file:///a", "text": "let a = 1"]]]
        ]]
        XCTAssertEqual(MCPPrompt.text(of: result), "Review this:\n\nlet a = 1")
        XCTAssertNil(MCPPrompt.text(of: ["messages": [Any]()]))
    }

    func testSlashOffersYourOwnFirstAndServersByNameToo() {
        let saved = [PromptSnippet(title: "Review my text", text: "…")]
        let servers = [prompt("code_review"), prompt("release_notes"), prompt("summary", server: "Notion")]
        func offered(_ input: String, limit: Int = 6) -> [String] {
            OfferedPrompt.matching(slashCommand: input, saved: saved, servers: servers, limit: limit).map(\.title)
        }
        XCTAssertEqual(offered("/review"), ["Review my text", "Code review"])
        XCTAssertEqual(offered("/github"), ["Code review", "Release notes"])
        XCTAssertEqual(offered("/", limit: 2), ["Review my text", "Code review"])
        XCTAssertEqual(offered("review"), [])
    }
}
