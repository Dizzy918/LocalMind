import XCTest
@testable import LocalMind

final class MailboxTextTests: XCTestCase {
    private let mailbox = """
    From ana@example.com Mon Mar  2 10:15:00 2026
    From: Ana <ana@example.com>
    Date: Mon, 2 Mar 2026 10:15:00 +0200
    Subject: Lunch

    Shall we have lunch?

    From here on we walk.
    >From the station it's near.

    From 1849@xxx Tue Jan 06 09:00:00 +0000 2026
    From: Boris <boris@example.com>
    Date: Tue, 6 Jan 2026 09:00:00 +0000
    Subject: =?UTF-8?B?0J7QsdGP0LQ=?=
    Content-Type: text/plain; charset=utf-8
    Content-Transfer-Encoding: base64

    0JTQsC4=

    """

    func testEachMessageIsRead() {
        let expected = """
        ── Email 1 ──
        From: Ana <ana@example.com>
        Date: Mon, 2 Mar 2026 10:15:00 +0200
        Subject: Lunch

        Shall we have lunch?

        From here on we walk.
        From the station it's near.

        ── Email 2 ──
        From: Boris <boris@example.com>
        Date: Tue, 6 Jan 2026 09:00:00 +0000
        Subject: Обяд

        Да.
        """
        XCTAssertEqual(MailboxText.text(Data(mailbox.utf8)), expected)
        XCTAssertEqual(MailboxText.text(Data(mailbox.replacingOccurrences(of: "\n", with: "\r\n").utf8)), expected)
        XCTAssertNil(MailboxText.text(Data()))
        XCTAssertNil(MailboxText.text(Data("From what I know, nothing.\n".utf8)))
    }

    func testWhatAnAnswerQuotesIsThereOnce() throws {
        let answer = """
        \(mailbox)
        From boris@example.com Tue Mar  3 08:00:00 2026
        From: Boris <boris@example.com>
        Subject: Re: Lunch

        Gladly.

        > Shall we have lunch?
        >
        > From here on we walk.
        > Something from an email that isn't here.

        """
        let text = try XCTUnwrap(MailboxText.text(Data(answer.utf8)))
        XCTAssertTrue(text.hasSuffix("Gladly.\n\n> Something from an email that isn't here."), text)
    }

    func testEveryPassageSaysWhoseItIs() throws {
        let long = (1...40).map { "Point \($0) is that the house needs a little more work before we move in." + ($0 % 3 == 0 ? "\n" : "") }.joined(separator: "\n")
        let mail = "From ana@example.com Mon Mar  2 10:15:00 2026\nFrom: Ana <ana@example.com>\nSubject: The house\n\n\(long)\n"
        let text = try XCTUnwrap(MailboxText.text(Data((mail + "\n" + mailbox).utf8)))
        for passage in EmbeddingService.chunk(text, overlapChars: 0) {
            XCTAssertTrue(passage.hasPrefix("── Email "), passage)
            XCTAssertTrue(passage.contains("From: "), passage)
        }
        for number in 1...40 { XCTAssertTrue(text.contains("Point \(number) is"), "\(number)") }
    }

    func testTheNewestAreKept() throws {
        let text = try XCTUnwrap(MailboxText.text(Data(mailbox.utf8), most: 1))
        XCTAssertTrue(text.contains("Lunch"), text)
        XCTAssertFalse(text.contains("Boris"), text)
        XCTAssertTrue(text.hasSuffix("[… and 1 older, not included]"), text)
    }

    func testAFolderAsMailExportsIt() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let exported = folder.appendingPathComponent("Family.mbox")
        try FileManager.default.createDirectory(at: exported, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data(mailbox.utf8).write(to: exported.appendingPathComponent("mbox"))
        XCTAssertEqual(MailboxText.file(at: exported).lastPathComponent, "mbox")
        let single = folder.appendingPathComponent("All mail.mbox")
        try Data(mailbox.utf8).write(to: single)
        XCTAssertEqual(MailboxText.file(at: single), single)
        for url in [exported, single] {
            XCTAssertEqual(DocumentImporter.collectSupportedFiles(from: [url]), [url])
            XCTAssertTrue(try XCTUnwrap(DocumentImporter.extractText(from: url)).contains("Subject: Обяд"))
        }
        // Years of email that happen to be in a folder were not asked for.
        XCTAssertTrue(DocumentImporter.collectSupportedFiles(from: [folder]).isEmpty)
    }
}
