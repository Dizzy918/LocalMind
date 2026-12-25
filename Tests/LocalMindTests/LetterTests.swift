import XCTest
@testable import LocalMind

final class LetterTests: XCTestCase {
    func testWhatsAskedFor() {
        var letter = Letter(kind: .email, received: "not this", points: "Can't come on Friday", tone: .formal, length: .short)
        XCTAssertTrue(letter.canWrite)
        XCTAssertTrue(letter.prompt().contains("Can't come on Friday"))
        XCTAssertTrue(letter.prompt().contains("Subject:"))
        XCTAssertTrue(letter.prompt().contains("formal and courteous"))
        XCTAssertFalse(letter.prompt().contains("not this"), "only a reply answers something")
        letter.kind = .reply
        letter.received = "When can you come?"
        letter.points = " "
        letter.language = "de"
        XCTAssertTrue(letter.canWrite)
        XCTAssertTrue(letter.prompt().contains("<message>\nWhen can you come?\n</message>"))
        XCTAssertTrue(letter.prompt().contains("in German"))
        XCTAssertFalse(letter.prompt().contains("Subject:"))
        letter.kind = .letter
        XCTAssertFalse(letter.canWrite)
    }

    func testTheSubjectIsApart() {
        func read(_ reply: String) -> Letter.Draft { Letter.read(reply, hasSubject: true) }
        XCTAssertEqual(read("Subject: Friday\n\nDear Ana,\n\nI can't come.\n"), Letter.Draft(subject: "Friday", text: "Dear Ana,\n\nI can't come."))
        XCTAssertEqual(read("Here is your email:\n\n**Betreff:** Freitag\n\nHallo Ana,"), Letter.Draft(subject: "Freitag", text: "Hallo Ana,"))
        XCTAssertEqual(read("<think>Hm</think>Тема: Петък\n\nЗдравей"), Letter.Draft(subject: "Петък", text: "Здравей"))
        XCTAssertEqual(read("Dear Ana,\n\nNote: I can't come."), Letter.Draft(text: "Dear Ana,\n\nNote: I can't come."))
        XCTAssertEqual(read("Subject: Fri").subject, "Fri", "while it's coming in")
        XCTAssertEqual(Letter.read("Subject: x\n\ny", hasSubject: false).subject, "")
    }

    func testItGoesToAMailProgram() throws {
        let mail = try XCTUnwrap(Letter.Draft(subject: "1 + 1 & more", text: "Hi\nBye").mail).absoluteString
        XCTAssertEqual(mail, "mailto:?subject=1%20%2B%201%20%26%20more&body=Hi%0D%0ABye")
        XCTAssertEqual(Letter.Draft(subject: "A", text: "B").whole, "Subject: A\n\nB")
        XCTAssertEqual(Letter.Draft(text: "B").whole, "B")
    }
}
