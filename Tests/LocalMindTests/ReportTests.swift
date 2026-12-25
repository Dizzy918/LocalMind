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

    func testPlansInOtherShapes() {
        let expected: [ReportWriting.Section] = [.init(title: "Why", about: "flowers"), .init(title: "What", about: "water"), .init(title: "End", about: "advice")]
        for reply in [
            "Title: Bees\n\n1. Why: flowers\n2. What: water\n3. End: advice",
            "**Title: Bees**\n\n**Section 1: Why**\nflowers\n\n**Section 2: What**\nwater\n\n**Section 3: End**\nadvice",
            "# Bees\n| Section | Covers |\n|---|---|\n| Why | flowers |\n| What | water |\n| End | advice |",
            "# Bees\n# Why: flowers\n# What: water\n# End: advice",
            "# Bees\nI. Why: flowers\nII. What: water\nIII. End: advice",
            "# Bees\n1. **Why**\n   - flowers\n2. **What**\n   - water\n3. **End**\n   - advice",
            "**Bees**\n\n**Why**: flowers\n**What**: water\n**End**: advice",
            "## Bees\n## Why: flowers\n## What: water\n## End: advice",
            "# Bees\n### Why: flowers\n### What: water\n### End: advice\n\nLet me know if you'd like changes.",
            "# Bees\n## 第一部分：Why：flowers\n## 第二部分：What：water\n## 第三部分：End：advice",
            "```json\n{\"title\": \"Bees\", \"sections\": [{\"title\": \"Why\", \"about\": \"flowers\"}, {\"title\": \"What\", \"about\": \"water\"}, {\"title\": \"End\", \"about\": \"advice\"}]}\n```"
        ] {
            let plan = ReportWriting.outline(in: reply, limit: 5)
            XCTAssertEqual(plan.title, "Bees", reply)
            XCTAssertEqual(plan.sections, expected, reply)
        }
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

        var numbered = ReportSectionText(title: "Costs", number: nil)
        XCTAssertEqual(numbered.add("**Section 1: Costs**\n\nRent went up.\n"), "Rent went up.\n")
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
