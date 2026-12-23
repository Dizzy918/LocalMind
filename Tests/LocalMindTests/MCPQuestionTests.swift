//
//  MCPQuestionTests.swift
//  LocalMindTests
//
//  What an MCP server asks, read from its schema, checked and answered.
//

import XCTest
@testable import LocalMind

final class MCPQuestionTests: XCTestCase {
    private func question(_ json: String) throws -> MCPQuestion? {
        let params = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        return MCPQuestion(server: "Shop", params: params, raw: json)
    }

    private func fields(_ properties: String, required: String = "[]") throws -> [MCPQuestion.Field] {
        let asked = try question(#"{"message":"?","requestedSchema":{"type":"object","properties":\#(properties),"required":\#(required)}}"#)
        guard case .form(let fields) = asked?.content else { return [] }
        return fields
    }

    func testFieldsKeepTheServersOrderAndGetReadableNames() throws {
        let all = try fields(
            #"{"street":{"type":"string"},"cityName":{"type":"string"},"zip_code":{"type":"string","title":"ZIP"},"API_key_id":{"type":"string"}}"#,
            required: #"["zip_code"]"#
        )
        XCTAssertEqual(all.map(\.name), ["street", "cityName", "zip_code", "API_key_id"])
        XCTAssertEqual(all.map(\.label), ["Street", "City name", "ZIP", "API key id"])
        XCTAssertEqual(all.map(\.isRequired), [false, false, true, false])
        XCTAssertEqual(MCPQuestion.inOrder(["b", "a", "c"], required: ["c"], raw: ""), ["c", "a", "b"])
    }

    func testEveryKindOfFieldIsRead() throws {
        let all = try fields(#"""
        {"size":{"type":"string","enum":["s","l"],"enumNames":["Small","Large"],"default":"l"},
         "color":{"type":"string","oneOf":[{"const":"#f00","title":"Red"}]},
         "extras":{"type":"array","minItems":1,"items":{"anyOf":[{"const":"g","title":"Gift wrap"},{"const":"n","title":"Note"}]},"default":["n"]},
         "count":{"type":"integer","minimum":1,"maximum":9,"default":2},
         "express":{"type":"boolean","default":true},
         "due":{"type":"string","format":"date","default":"2026-03-04"},
         "note":{"anyOf":[{"type":"string"},{"type":"null"}],"default":null}}
        """#)
        XCTAssertEqual(all.map(\.name), ["size", "color", "extras", "count", "express", "due", "note"])
        XCTAssertEqual(all[0].kind, .oneOf([.init(value: "s", title: "Small"), .init(value: "l", title: "Large")]))
        XCTAssertEqual(all[0].start, .text("l"))
        XCTAssertEqual(all[1].kind, .oneOf([.init(value: "#f00", title: "Red")]))
        XCTAssertEqual(all[2].start, .picked(["n"]))
        XCTAssertEqual(all[3].kind, .number(whole: true, range: 1...9))
        XCTAssertEqual(all[3].start, .text("2"))
        XCTAssertEqual(all[4].start, .flag(true))
        XCTAssertEqual(all[6].kind, .text(nil, length: 0...Int.max))
    }

    func testWhatCantBeShownIsntAskedInPart() throws {
        XCTAssertNil(try question(#"{"message":"?","requestedSchema":{"properties":{"a":{"type":"object"}},"required":["a"]}}"#))
        XCTAssertNil(try question(#"{"message":"?","mode":"url","url":"file:///etc/passwd"}"#))
        XCTAssertNil(try question(#"{"message":"?","mode":"hologram"}"#))
        XCTAssertEqual(try fields(#"{"a":{"type":"object"},"b":{"type":"string"}}"#).map(\.name), ["b"], "an optional one is left out")
        XCTAssertEqual(try question(#"{"message":" Go? "}"#)?.content, .form([]), "a yes or no")
        XCTAssertEqual(try question(#"{"message":"?","mode":"url","url":"https://a.example/x"}"#)?.content,
                       .page(URL(string: "https://a.example/x")!))
    }

    func testProblemsAreNamed() throws {
        let all = try fields(
            #"{"mail":{"type":"string","format":"email"},"n":{"type":"integer","minimum":1,"maximum":9},"t":{"type":"string","minLength":3},"x":{"type":"array","maxItems":1,"items":{"enum":["a","b"]}}}"#,
            required: #"["n"]"#
        )
        func problem(_ index: Int, _ value: MCPQuestion.Value) -> String? { MCPQuestion.problem(with: value, in: all[index]) }
        XCTAssertNil(problem(0, .text("")), "optional")
        XCTAssertNotNil(problem(0, .text("mona")))
        XCTAssertNil(problem(0, .text("mona@example.com")))
        XCTAssertEqual(problem(1, .text("")), "Needed")
        XCTAssertEqual(problem(1, .text("two")), "Not a number")
        XCTAssertEqual(problem(1, .text("2.5")), "A whole number")
        XCTAssertEqual(problem(1, .text("12")), "At most 9")
        XCTAssertNil(problem(1, .text("9")))
        XCTAssertEqual(problem(2, .text("ab")), "At least 3 characters")
        XCTAssertEqual(problem(3, .picked(["a", "b"])), "Pick at most 1")
        XCTAssertNil(problem(3, .picked([])))
        XCTAssertEqual(MCPQuestion.number(typed: "2,5", locale: Locale(identifier: "de_DE")), 2.5)
    }

    func testTheAnswerHasTheTypesAskedFor() throws {
        let asked = try XCTUnwrap(question(#"""
        {"message":"?","requestedSchema":{"properties":{"n":{"type":"integer"},"p":{"type":"number"},"ok":{"type":"boolean"},
         "x":{"type":"array","items":{"enum":["a","b","c"]}},"due":{"type":"string","format":"date","default":"2026-03-04"},
         "empty":{"type":"string"},"mode":{"type":"string","enum":["fast"],"default":"fast"}}}}
        """#))
        let result = asked.result(.accept(["n": .text("3"), "p": .text("1.5"), "x": .picked(["c", "a"])]))
        XCTAssertEqual(result["action"] as? String, "accept")
        let content = try XCTUnwrap(result["content"] as? [String: Any])
        XCTAssertEqual(content["n"] as? Int, 3)
        XCTAssertEqual(content["p"] as? Double, 1.5)
        XCTAssertEqual(content["ok"] as? Bool, false)
        XCTAssertEqual(content["x"] as? [String], ["a", "c"])
        XCTAssertEqual(content["due"] as? String, "2026-03-04")
        XCTAssertEqual(content["mode"] as? String, "fast")
        XCTAssertNil(content["empty"])
        XCTAssertEqual(asked.result(.decline).count, 1)
        XCTAssertEqual(asked.result(.cancel)["action"] as? String, "cancel")
    }
}

@MainActor
final class MCPQuestionDeskTests: XCTestCase {
    private let one = MCPQuestion(server: "A", params: ["message": "One?"])!
    private let two = MCPQuestion(server: "B", params: ["message": "Two?"])!

    private func waitFor(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    func testQuestionsComeOneAtATimeAndAStoppedOneGoesAway() async {
        let desk = MCPQuestionDesk()
        desk.showsWindow = false
        let first = Task { await desk.ask(one) }
        await waitFor { desk.current != nil }
        let second = Task { await desk.ask(two) }
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(desk.current?.question.message, "One?")

        desk.finish(desk.current!.id, with: .accept([:]))
        let answer = await first.value
        XCTAssertEqual(answer, .accept([:]))
        XCTAssertEqual(desk.current?.question.message, "Two?")

        second.cancel()
        let stopped = await second.value
        XCTAssertEqual(stopped, .cancel)
        XCTAssertNil(desk.current)
    }
}
