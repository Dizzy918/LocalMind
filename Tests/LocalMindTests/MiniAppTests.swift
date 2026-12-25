import XCTest
@testable import LocalMind

final class MiniAppTests: XCTestCase {
    private let page = "<!DOCTYPE html>\n<html><head><title>🧮 Tip &amp; Split</title><meta name=\"emoji\" content=\"💸\"></head><body>Hi</body></html>"

    func testThePageIsFoundInTheReply() throws {
        XCTAssertEqual(try MiniApp.read("Here it is:\n```html\n\(page)\n```\nEnjoy!"), page)
        XCTAssertEqual(try MiniApp.read(page), page)
        XCTAssertEqual(try MiniApp.read("```html\n<!DOCTYPE html><html><body>Hi</body>\n```"), "<!DOCTYPE html><html><body>Hi</body>")
        XCTAssertTrue(try MiniApp.read("```html\n<h1>Hi</h1>\n```").contains("<body>\n<h1>Hi</h1>"))
        XCTAssertThrowsError(try MiniApp.read("<!DOCTYPE html><html><body><script>let a")) { XCTAssertEqual($0 as? MiniApp.Unreadable, .cutOff) }
        XCTAssertThrowsError(try MiniApp.read("I can't do that.")) { XCTAssertEqual($0 as? MiniApp.Unreadable, .nothing) }
    }

    func testOnlyTheLinesThatChange() {
        let code = "<p>One</p>\n  <p>Two</p>\n<p>Same</p>\n<p>Same</p>"
        func edit(_ old: String, _ new: String) -> String { "<<<<<<< SEARCH\n\(old)\n=======\n\(new)\n>>>>>>> REPLACE\n" }
        XCTAssertEqual(MiniApp.applying("Sure:\n" + edit("<p>One</p>", "<p>1</p>") + edit("<p>Two</p>\n<p>Same</p>", "<p>2</p>"), to: code), "<p>1</p>\n<p>2</p>\n<p>Same</p>")
        XCTAssertNil(MiniApp.applying(edit("<p>Same</p>", ""), to: code))
        XCTAssertNil(MiniApp.applying(edit("<p>Three</p>", ""), to: code))
        XCTAssertNil(MiniApp.applying("<<<<<<< SEARCH\n<p>One</p>\n=======\n<p>1", to: code))
        XCTAssertNil(MiniApp.applying("It can't be done.", to: code))
    }

    func testItsNameAndEmoji() {
        XCTAssertEqual(MiniApp.name(in: page), "Tip & Split")
        XCTAssertEqual(MiniApp.emoji(in: page), "💸")
        XCTAssertEqual(MiniApp.emoji(in: "<title>🧮 Sums</title>"), "🧮")
        XCTAssertNil(MiniApp.emoji(in: "<title>Room 101</title>"))
        XCTAssertNil(MiniApp.name(in: "<title>Document</title>"))
        XCTAssertEqual(MiniApp(code: "<p>", wish: "Count down to the days I’m looking forward to").name, "Count down to the days I’m…")
    }

    func testTheReadyMadeOnesAreThere() {
        let ready = MiniApp.readyMade
        XCTAssertEqual(ready.map(\.name), ["Bill Splitter", "Habits", "Rounds", "Countdown", "Packing List", "Say It Better", "Pick for Me", "Scoreboard"])
        XCTAssertTrue(ready.allSatisfy { $0.emoji != nil && !$0.code.contains("http") })
    }

    func testChangesCanBeTakenBack() {
        var app = MiniApp(code: "1", wish: "a")
        app.data = ["kept": "yes"]
        app.change(to: "2", wish: "b")
        app.change(to: "3", wish: "c")
        XCTAssertEqual(app.code, "3")
        XCTAssertFalse(app.canRedo)
        app.shown = 0
        XCTAssertEqual(app.code, "1")
        XCTAssertTrue(app.canRedo)
        app.change(to: "4", wish: "d")
        XCTAssertEqual(app.versions.map(\.code), ["1", "4"])
        XCTAssertEqual(app.data, ["kept": "yes"])
        for number in 0..<40 { app.change(to: "v\(number)", wish: "") }
        XCTAssertEqual(app.versions.count, 30)
        XCTAssertEqual(app.code, "v39")
        XCTAssertTrue(app.copy().data.isEmpty)
    }

    func testAPageInPartsBecomesOneFile() {
        let parts = "<html><head><link rel=\"stylesheet\" href=\"css/style.css\"><script src=\"script.js\"></script></head><body><p>Hi</p></body></html>"
        XCTAssertEqual(
            MiniApp.merged(parts, files: ["style.css": "p { color: red }", "script.js": "go()"]),
            "<html><head><style>\np { color: red }\n</style></head><body><p>Hi</p><script>\ngo()\n</script>\n</body></html>"
        )
    }

    func testThePageIsClosedOffBeforeAnythingInIt() throws {
        for code in [page, "<html><body>Hi</body></html>", "<p>Hi</p>"] {
            let document = MiniApp.document(for: code, accent: "#112233")
            let rule = try XCTUnwrap(document.range(of: "Content-Security-Policy")), word = try XCTUnwrap(document.range(of: "Hi"))
            XCTAssertLessThan(rule.lowerBound, word.lowerBound)
            XCTAssertTrue(document.contains("--accent: #112233"))
        }
        XCTAssertTrue(MiniApp.document(for: page, accent: "red").hasPrefix("<!DOCTYPE html>\n<html><head><meta charset"))
        XCTAssertTrue(MiniApp.bridge(data: ["a": "\u{2028}\"</script>"]).hasPrefix("(seed => {"))
    }
}
