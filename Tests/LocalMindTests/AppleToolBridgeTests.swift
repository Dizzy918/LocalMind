//
//  AppleToolBridgeTests.swift
//  LocalMindTests
//
//  How MCP tools are described to Apple Intelligence, and how the arguments
//  it writes come back. Neither needs the model itself.
//

#if canImport(FoundationModels)
import FoundationModels
import XCTest
@testable import LocalMind

@MainActor
final class AppleToolBridgeTests: XCTestCase {

    private func tool(_ schema: [String: Any]) -> AITool {
        AITool(id: "t", name: "notes__create", description: "Creates a note", inputSchema: AnyCodable(schema))
    }

    func testArgumentsComeBackAsJSON() throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Needs macOS 26") }
        let content = try GeneratedContent(json: #"{"title": "Plan", "count": 3, "tags": ["a", "b"]}"#)
        let text = MCPBridgeTool.jsonString(from: content)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        XCTAssertEqual(object["title"] as? String, "Plan")
        XCTAssertEqual(object["count"] as? Int, 3)
        XCTAssertEqual(object["tags"] as? [String], ["a", "b"])
    }

    func testEachUpdateAddsOnlyWhatIsNew() throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Needs macOS 26") }
        let updates = ["Hi", "Hi \u{1F469}", "Hi \u{1F469}\u{200D}\u{1F4BB}", "Hi \u{1F469}\u{200D}\u{1F4BB}", "Hi \u{1F469}\u{200D}\u{1F4BB} e", "Hi \u{1F469}\u{200D}\u{1F4BB} e\u{301}!"]
        var shown = ""
        var sent = 0
        for update in updates {
            guard let addition = AppleFoundationModelService.addition(in: update, after: sent) else { continue }
            shown += addition
            sent = update.unicodeScalars.count
        }
        XCTAssertEqual(shown, updates.last)
        XCTAssertNil(AppleFoundationModelService.addition(in: "Hi", after: 2))
    }

    func testTheTemperatureStaysWithinWhatAppleAllows() throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Needs macOS 26") }
        var parameters = AIParameters()
        parameters.temperature = 1.6
        XCTAssertEqual(AppleFoundationModelService.options(from: parameters).temperature, 1)
        parameters.temperature = 0.3
        XCTAssertEqual(AppleFoundationModelService.options(from: parameters).temperature, 0.3)
        XCTAssertNil(AppleFoundationModelService.options(from: nil).temperature)
    }

    func testAConversationIsWrittenOutUnderItsRoles() throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Needs macOS 26") }
        let question = ChatMessage(role: .user, content: "What's the capital of France?")
        XCTAssertEqual(AppleFoundationModelService.prompt(from: [question]), "What's the capital of France?")

        let prompt = AppleFoundationModelService.prompt(from: [
            question,
            ChatMessage(role: .assistant, content: "Paris."),
            ChatMessage(role: .user, content: "And this?", imageData: Data([1]))
        ])
        XCTAssertTrue(prompt.hasPrefix("[User]\nWhat's the capital of France?\n\n[Assistant]\nParis.\n\n[User]\n"))
        XCTAssertTrue(prompt.contains("You can't see pictures"))
        XCTAssertTrue(prompt.hasSuffix("And this?"))
    }

    func testAppleErrorsSayWhatWouldHelp() throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Needs macOS 26") }
        let context = LanguageModelSession.GenerationError.Context(debugDescription: "internal")
        let language = AppleFoundationModelService.readableError(LanguageModelSession.GenerationError.unsupportedLanguageOrLocale(context))
        XCTAssertTrue(language.localizedDescription.contains("language"), language.localizedDescription)
        let assets = AppleFoundationModelService.readableError(LanguageModelSession.GenerationError.assetsUnavailable(context))
        XCTAssertTrue((assets as? AIServiceError)?.recoverySuggestion?.contains("System Settings") == true)
    }

    func testNestedObjectsAndChoicesCanBeDescribed() throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Needs macOS 26") }
        let place: [String: Any] = ["type": "object", "properties": ["name": ["type": "string"]], "required": ["name"]]
        let schema: [String: Any] = [
            "type": "object",
            "properties": [
                "from": place,
                "to": place,
                "mode": ["type": "string", "enum": ["walk", "drive"]],
                "stops": ["type": "array", "items": place],
                "limit": ["type": ["integer", "null"]],
                "via": ["anyOf": [place, ["type": "null"]]]
            ],
            "required": ["from", "to"]
        ]
        XCTAssertNotNil(MCPBridgeTool(tool: tool(schema)))
    }

    func testAToolWithoutArgumentsIsStillOffered() throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Needs macOS 26") }
        XCTAssertNotNil(MCPBridgeTool(tool: tool(["type": "object"])))
    }
}
#endif
