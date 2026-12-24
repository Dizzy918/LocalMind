import XCTest
@testable import LocalMind

final class PlanTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Sofia")!
        return calendar
    }

    private func day(_ month: Int, _ day: Int, hour: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2027, month: month, day: day, hour: hour))!
    }

    private func days(_ plan: Plan) -> [String] {
        plan.steps.map { step in step.due.map { "\(calendar.component(.month, from: $0))/\(calendar.component(.day, from: $0))" } ?? "-" }
    }

    func testStepsAreRead() {
        let steps = Plan.read("Compare offers | 2\nBook the van | 1 day\n**Pack** the kitchen. | 1-2 days\n4. Paint | 2 weeks")
        XCTAssertEqual(steps.map(\.title), ["Compare offers", "Book the van", "Pack the kitchen", "Paint"])
        XCTAssertEqual(steps.map(\.days), [2, 1, 2, 14])
        XCTAssertEqual(Plan.read("Here is your plan:\n\n| Step | Days |\n|---|---|\n| 1 | Call Ana | 1 |\n| 2 | Pay | 3 |").map(\.title), ["Call Ana", "Pay"])
        XCTAssertEqual(Plan.read("Here you go:\n- Call Ana\n- Pay the bill").map(\.title), ["Call Ana", "Pay the bill"])
        XCTAssertEqual(Plan.read("Call Ana | 1\nPay").count, 1, "half a line waits")
        XCTAssertEqual(Plan.readParts("Sure:\n1. Find the number\n2) Write down questions\n").map(\.title), ["Find the number", "Write down questions"])
    }

    func testDaysFollowOneAnother() {
        var plan = Plan(goal: "Move", steps: [.init(title: "a", days: 1), .init(title: "b", days: 3), .init(title: "c", days: 1)])
        plan.schedule(from: day(3, 26, hour: 15), calendar: calendar)
        XCTAssertEqual(days(plan), ["3/26", "3/29", "3/30"], "over the change to summer time")
        plan.by = day(4, 25)
        plan.schedule(from: day(3, 26), calendar: calendar)
        XCTAssertEqual(days(plan), ["4/1", "4/19", "4/25"])
        XCTAssertFalse(plan.isTight(now: day(3, 26), calendar: calendar))
        plan.by = day(3, 28)
        XCTAssertTrue(plan.isTight(now: day(3, 26), calendar: calendar))
        plan.schedule(from: day(3, 26), calendar: calendar)
        XCTAssertEqual(days(plan).last, "3/28")
    }

    func testCatchingUp() {
        var plan = Plan(goal: "Move", steps: [.init(title: "a", days: 1), .init(title: "b", days: 2)])
        plan.schedule(from: day(3, 1), calendar: calendar)
        XCTAssertFalse(plan.isLate(now: day(3, 1, hour: 23), calendar: calendar))
        XCTAssertTrue(plan.isLate(now: day(3, 2), calendar: calendar))
        plan.setDone(true, step: plan.steps[0].id, now: day(3, 5))
        XCTAssertEqual(plan.next?.title, "b")
        XCTAssertEqual(plan.progress, 0.5)
        plan.schedule(from: day(3, 5), calendar: calendar)
        XCTAssertEqual(days(plan), ["3/1", "3/6"], "what's done keeps its day")
        plan.steps[1].parts = [.init(title: "x", isDone: true), .init(title: "y")]
        XCTAssertEqual(plan.progress, (1 + 1.0 / 3) / 2, accuracy: 0.001)
        XCTAssertEqual(plan.checklist { _ in "Friday" }, "# Move\n\n- [x] a\n- [ ] b (by Friday)\n  - [x] x\n  - [ ] y\n")
        plan.setDone(true, step: plan.steps[1].id)
        XCTAssertEqual(plan.progress, 1)
        XCTAssertNil(plan.next)
    }

    func testWhatsAsked() {
        let prompt = Plan.prompt(goal: "Learn to swim", about: "I'm afraid of deep water", by: day(3, 30), now: day(3, 1), calendar: calendar)
        XCTAssertTrue(prompt.contains("Learn to swim") && prompt.contains("deep water") && prompt.contains("in 30 days"))
    }
}
