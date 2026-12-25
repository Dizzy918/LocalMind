import XCTest
@testable import LocalMind

@MainActor
final class ToolChoiceTests: XCTestCase {
    private func tools(_ count: Int, servers: Int = 3) -> [AITool] {
        (0..<count).map { index in
            AITool(
                id: "\(index)", name: "s\(index % servers)__tool_\(index)", description: String(repeating: "Does something useful with a file. ", count: 8),
                inputSchema: AnyCodable(["type": "object", "properties": ["path": ["type": "string"]]] as [String: Any])
            )
        }
    }

    func testWhatFitsIsOfferedWhole() {
        let few = ToolChoice(tools(10), window: 32_768)
        XCTAssertEqual(few.offered.count, 10)
        XCTAssertTrue(few.others.isEmpty)
        XCTAssertEqual(ToolChoice(tools(200), window: nil).offered.count, 200, "nobody knows what fits")
    }

    func testSomeOfEachServerAreDescribedAndTheRestNamed() throws {
        let all = tools(120)
        let choice = ToolChoice(all, window: 8_192, first: ["s1__tool_100"])
        XCTAssertLessThanOrEqual(ToolResultFitting.cost(of: choice.offered), 8_192 * 45 / 100)
        XCTAssertTrue(choice.offered.contains { $0.name == "s1__tool_100" })
        for server in ["s0__", "s1__", "s2__"] { XCTAssertTrue(choice.offered.contains { $0.name.hasPrefix(server) }, server) }
        let ask = try XCTUnwrap(choice.offered.last)
        XCTAssertEqual(ask.name, ToolChoice.askName)
        XCTAssertEqual(choice.offered.count - 1 + choice.others.count, 120)
        XCTAssertTrue(ask.description.contains(try XCTUnwrap(all.first { choice.others[$0.name] != nil }).name))
        XCTAssertEqual(choice.wanted(by: #"{"names":["s2__tool_119","nonsense"]}"#), choice.others["s2__tool_119"] == nil ? [] : ["s2__tool_119"])
        XCTAssertEqual(ToolChoice(all, window: 8_192).offered.map(\.name), ToolChoice(all, window: 8_192).offered.map(\.name), "the same each time")
    }
}
