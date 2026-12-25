import XCTest
@testable import LocalMind

final class MailboxQuestionsTests: XCTestCase {
    /// Tuesday, 31 March 2026.
    private let today = Date(timeIntervalSince1970: 1_774_951_200)

    private let mailbox: String = {
        let emails: [(String, String, String, String, String)] = [
            ("Ana Petrova <ana@example.com>", "me@example.com", "Mon, 2 Mar 2026 10:15:00 +0200", "Lunch", "Shall we have lunch on Friday?"),
            ("Ana Petrova <ana@example.com>", "me@example.com", "Wed, 25 Mar 2026 09:00:00 +0200", "The deposit", "I'll pay the deposit tomorrow."),
            ("Boris <boris@example.com>", "me@example.com, ana@example.com", "Tue, 24 Mar 2026 18:00:00 +0200", "Keys", "The keys are with the neighbour."),
            ("Me <me@example.com>", "Ana Petrova <ana@example.com>", "Thu, 26 Mar 2026 08:00:00 +0200", "Re: The deposit", "Thank you!"),
            ("Ana Dimova <dimova@example.com>", "me@example.com", "Sun, 11 Jan 2026 08:00:00 +0200", "Choir", "We sing at six."),
            ("Bank <no-reply@bank.example>", "me@example.com", "Sun, 1 Feb 2026 08:00:00 +0200", "Your statement", String(repeating: "It is ready to read. ", count: 40))
        ]
        var raw = ""
        for (from, to, date, subject, body) in emails {
            raw += "From x@example.com Mon Mar  2 10:15:00 2026\nFrom: \(from)\nTo: \(to)\nDate: \(date)\nSubject: \(subject)\n\n\(body)\n\n"
        }
        return MailboxText.text(Data(raw.utf8)) ?? ""
    }()

    private func ask(_ question: String, after earlier: [String] = []) -> [String] {
        MailboxQuestions.results(
            for: question, after: earlier, in: [mailbox], today: today, timeZone: TimeZone(identifier: "Europe/Sofia") ?? .gmt, firstWeekday: 2
        )
    }

    func testWhatSomeoneWrote() {
        let found = ask("What did Ana Petrova write last week?")
        XCTAssertEqual(found.first?.hasPrefix("1 email from Ana Petrova from 2026-03-23 to 2026-03-29 (last week): "), true, "\(found)")
        XCTAssertEqual(found.first?.hasSuffix("“The deposit” from Ana Petrova on Wednesday, 25 March 2026, which says: I'll pay the deposit tomorrow."), true, "\(found)")
        XCTAssertEqual(found.count, 2, "And what was sent to Ana: \(found)")
        XCTAssertTrue(ask("What's the latest email from Ana?").first?.contains("3 emails from Ana, newest first: “The deposit”") == true, "\(ask("What's the latest email from Ana?"))")
        XCTAssertTrue(ask("Какво писа Boris през март?").first?.contains("“Keys”") == true)
    }

    /// "No emails from Boris on Monday" was the answer to "since Monday", and
    /// last weekend was looked for in the days to come.
    func testSinceADayAndLastWeekend() {
        XCTAssertEqual(ask("What did Ana write since 20 March?").first?.hasPrefix("1 email from Ana since Friday, 20 March 2026: “The deposit”"), true)
        XCTAssertEqual(ask("What did Ana Petrova write before 20 March?").first?.hasPrefix("1 email from Ana Petrova before Friday, 20 March 2026: “Lunch”"), true)
        XCTAssertEqual(ask("Did Boris write last weekend?").first, "No emails from Boris from 2026-03-28 to 2026-03-29 (last weekend)")
        XCTAssertEqual(ask("Did Boris write over the weekend?").first, "No emails from Boris from 2026-03-28 to 2026-03-29 (the weekend)")
    }

    /// Whose name is in Latin letters in the address.
    func testNamesInCyrillic() {
        XCTAssertEqual(ask("Какво писа Борис миналата седмица?").first?.contains("“Keys” from Boris"), true)
        XCTAssertEqual(TableQuestions.inLatin("илия"), TableQuestions.inLatin("iliya"))
        XCTAssertEqual(TableQuestions.inLatin("чавдар"), "chavdar")
    }

    func testEmailsAreCounted() {
        XCTAssertTrue(ask("How many emails did I get in March?").first?.hasPrefix("4 emails ") == true, "\(ask("How many emails did I get in March?"))")
        XCTAssertTrue(ask("Which emails mention the deposit?").first?.hasPrefix("2 emails with the word “deposit”") == true, "\(ask("Which emails mention the deposit?"))")
        XCTAssertEqual(ask("Did Boris write in January?").first?.hasPrefix("No emails from Boris"), true, "\(ask("Did Boris write in January?"))")
    }

    func testAFollowUp() {
        XCTAssertTrue(ask("And from Boris?", after: ["How many emails did Ana send in March?"]).first?.hasPrefix("1 email from Boris") == true)
        XCTAssertEqual(ask("And from Paris?", after: ["How many emails did Ana send in March?"]), [])
    }

    func testOtherQuestionsAreLeftAlone() {
        for question in [
            "Write an email to Ana about the deposit", "Can you draft a reply to Boris?", "What did Einstein say about time?", "What is the capital of France?",
            "How do I write a message queue?", "Who wrote Hamlet?", "What do I have next week?"
        ] {
            XCTAssertEqual(ask(question), [], question)
        }
    }

    func testALongEmailIsOne() {
        let emails = MailboxQuestions.emails(in: mailbox)
        XCTAssertEqual(emails.map(\.subject), ["Lunch", "The deposit", "Keys", "Re: The deposit", "Choir", "Your statement"])
        XCTAssertEqual(emails.last?.body.contains("From:"), false)
        XCTAssertEqual(emails.last.map { $0.body.components(separatedBy: "It is ready").count }, 41)
    }
}
