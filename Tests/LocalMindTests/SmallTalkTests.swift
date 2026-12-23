import XCTest
@testable import LocalMind

final class SmallTalkTests: XCTestCase {
    func testGreetingsAndThanksAreSmallTalk() {
        for message in ["Hi", "hello!", "Thanks!", "Thank you so much", "OK, that’s all for now, thanks", "Good morning",
                        "Perfect 👍", "Благодаря ти много!", "Здравей", "Добро утро, здравей", "Vielen Dank, super", "Olá!"] {
            XCTAssertTrue(SmallTalk.isAll(of: message), message)
        }
    }

    func testAnythingAskedIsNot() {
        for message in ["", "👍", "OK, and why?", "Thanks, now the second one", "Hi, what is the notice period", "Good",
                        "Is that all", "Nice hotels", "Благодаря, а колко струва", "great barrier reef", "Hello world program",
                        "it"] {
            XCTAssertFalse(SmallTalk.isAll(of: message), message)
        }
    }
}
