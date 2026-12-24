import XCTest
@testable import LocalMind

final class ReportTests: XCTestCase {
    func testThePlanIsRead() {
        let plan = ReportWriting.outline(in: """
        Here is the plan:
        # Bees in the city
        ## Why they come: flowers and warm roofs
        ## **What they need**
        - water
        - nesting places
        ## What it comes to: advice
        """, limit: 5)
        XCTAssertEqual(plan.title, "Bees in the city")
        XCTAssertEqual(plan.sections, [
            .init(title: "Why they come", about: "flowers and warm roofs"),
            .init(title: "What they need", about: "water; nesting places"),
            .init(title: "What it comes to", about: "advice")
        ])
    }

    func testANumberedPlanIsRead() {
        let plan = ReportWriting.outline(in: "<think>Hm.</think>Sure!\n1. **Costs** – what was paid\n2. Income: what came in\n3) Result", limit: 2)
        XCTAssertNil(plan.title)
        XCTAssertEqual(plan.sections, [.init(title: "Costs", about: "what was paid"), .init(title: "Income", about: "what came in")])
        XCTAssertEqual(ReportWriting.outline(in: "I can't do that.", limit: 5).sections, [])
    }

    func testASectionComesInLineByLine() {
        var given: [Int: Int] = [:]
        var section = ReportSectionText(title: "Costs") { number in
            guard number <= 3 else { return nil }
            if given[number] == nil { given[number] = given.count + 5 }
            return given[number]
        }
        XCTAssertEqual(section.add("## Costs\n"), "")
        XCTAssertEqual(section.add("\nRent went up [2]"), "")
        XCTAssertEqual(section.add(" and power too[1, 2].\n# More\n"), "Rent went up [5] and power too[6][5].\n### More\n")
        XCTAssertEqual(section.add("Nothing else [9]. See [1"), "Nothing else. See")
        XCTAssertEqual(section.add("](x)."), "")
        XCTAssertEqual(section.finish(), " [1](x).\n")
        XCTAssertEqual(section.finish(), "")
    }

    /// However it's cut up, the same text comes out.
    func testLettersAndWholeGiveTheSame() {
        let reply = "**Costs**\n\nRent rose [2], power [1, 3] and the rest [8].\n\n- one [3]\n- two\n\n## Then\n```\nx[1] = 2\n```\nThe end[1]."
        func given(_ pieces: [String]) -> String {
            var section = ReportSectionText(title: "Costs") { $0 < 5 ? $0 + 10 : nil }
            return pieces.map { section.add($0) }.joined() + section.finish()
        }
        let whole = given([reply])
        XCTAssertEqual(whole, "Rent rose [12], power [11][13] and the rest.\n\n- one [13]\n- two\n\n### Then\n```\nx[1] = 2\n```\nThe end[11].\n")
        XCTAssertEqual(given(reply.map { String($0) }), whole)
    }

    func testCodeAndNumbersStayWithoutPassages() {
        var section = ReportSectionText(title: "A", number: nil)
        XCTAssertEqual(section.add("list[1]\n```\n# note\n```\n"), "list[1]\n```\n# note\n```\n")
    }

    func testTheTopicIsTheQuestionWithoutTheAsking() {
        XCTAssertEqual(ReportWriting.topic(of: ReportWriting.question(about: "our costs")), "our costs")
        XCTAssertEqual(ReportWriting.topic(of: "Bees"), "Bees")
    }

    func testTheEndStartsWithALine() {
        XCTAssertEqual(ReportWriting.ending(of: "one two\nthree four", characters: 13), "three four")
        XCTAssertEqual(ReportWriting.ending(of: "short", characters: 13), "short")
    }
}
