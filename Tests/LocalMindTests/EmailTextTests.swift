//
//  EmailTextTests.swift
//  LocalMindTests
//

import XCTest
@testable import LocalMind

final class EmailTextTests: XCTestCase {

    func testHeadersAndAQuotedPrintableBodyAreDecoded() throws {
        let email = """
        From: =?ISO-8859-1?Q?Jos=E9?= <jose@example.com>
        To: ana@example.com
        Subject: =?UTF-8?B?Q2Fmw6kgcGxhbnM=?=
        Date: Mon, 7 Dec 2026 09:30:00 +0100
        Content-Type: text/plain; charset="utf-8"
        Content-Transfer-Encoding: quoted-printable

        Let's meet at the caf=C3=A9 at nine, if that w=
        orks for you.
        """.replacingOccurrences(of: "\n", with: "\r\n")
        XCTAssertEqual(EmailText.text(from: Data(email.utf8)), """
        From: José <jose@example.com>
        To: ana@example.com
        Date: Mon, 7 Dec 2026 09:30:00 +0100
        Subject: Café plans

        Let's meet at the café at nine, if that works for you.
        """)
    }

    func testThePlainVersionIsReadAndAttachmentsAreNamed() {
        let email = """
        From: Ana <ana@example.com>
        Subject: Report
        MIME-Version: 1.0
        Content-Type: multipart/mixed; boundary="----=_Part_1"

        This is a multi-part message in MIME format.
        ------=_Part_1
        Content-Type: multipart/alternative;
         boundary=inner

        --inner
        Content-Type: text/plain; charset=us-ascii

        The numbers are attached.
        --inner
        Content-Type: text/html; charset=us-ascii

        <p>The numbers are <b>attached</b>.</p>
        --inner--
        ------=_Part_1
        Content-Type: application/pdf; name="q3.pdf"
        Content-Disposition: attachment; filename="q3.pdf"
        Content-Transfer-Encoding: base64

        JVBERi0xLjQK
        ------=_Part_1--
        """
        XCTAssertEqual(
            EmailText.text(from: Data(email.utf8)),
            "From: Ana <ana@example.com>\nSubject: Report\nAttachments (not included here): q3.pdf\n\nThe numbers are attached."
        )
    }

    func testAttachmentNamesInOtherAlphabetsAreRead() throws {
        let email = """
        Subject: Files
        Content-Type: multipart/mixed; boundary=b

        --b
        Content-Type: text/plain

        Two files.
        --b
        Content-Type: application/pdf
        Content-Disposition: attachment; filename*=UTF-8''%D0%A4%D0%B0%D0%BA%D1%82%D1%83%D1%80%D0%B0.pdf

        x
        --b
        Content-Type: application/zip; name="=?UTF-8?B?w7xiZXIuemlw?="

        x
        --b--
        """
        let text = try XCTUnwrap(EmailText.text(from: Data(email.utf8)))
        XCTAssertTrue(text.contains("Attachments (not included here): Фактура.pdf, über.zip"), text)
        XCTAssertTrue(text.hasSuffix("Two files."), text)
    }

    /// Mailers cut a long subject by bytes, not letters.
    func testAnEncodedSubjectCutInsideALetterIsWhole() {
        XCTAssertEqual(EmailText.decodedHeader("=?UTF-8?B?0J/RgNC40LLQtdGC0Q==?= =?utf-8?B?gQ==?= ok"), "Приветс ok")
        XCTAssertEqual(EmailText.decodedHeader("=?UTF-8?Q?caf=C3?=\n =?UTF-8?Q?=A9_=3D1?="), "café =1")
    }

    func testKoreanAndJapaneseSubjectsAreRead() {
        XCTAssertEqual(EmailText.decodedHeader("=?ks_c_5601-1987?B?vbrGvMfY?="), "스티해")
        XCTAssertEqual(EmailText.decodedHeader("=?ISO-2022-JP?B?GyRCJUYlOSVIGyhC?="), "テスト")
    }

    /// Long names, and names in other alphabets, are sent in numbered pieces.
    func testParametersInPiecesArePutTogether() {
        let name = EmailText.parameters(in: "attachment; filename*0*=UTF-8''%D0%9E%D1%82%D1; filename*1*=%87%D1%91%D1%82; filename*2=\" 1.pdf\"")
        XCTAssertEqual(name["filename"], "Отчёт 1.pdf")
        XCTAssertEqual(EmailText.parameters(in: "multipart/mixed; boundary*=us-ascii''a%3Db")["boundary"], "a=b")
        XCTAssertEqual(EmailText.parameters(in: #"attachment; filename="a \"b\".pdf"; size=3"#), ["filename": #"a "b".pdf"#, "size": "3"])
    }

    func testBase64WithAFooterOrNoPaddingIsRead() {
        XCTAssertEqual(EmailText.base64("SGVsbG8=\n\n____\nList footer").map { String(decoding: $0, as: UTF8.self) }, "Hello")
        XCTAssertEqual(EmailText.base64("SGVs\nbG8").map { String(decoding: $0, as: UTF8.self) }, "Hello")
    }

    /// "Forward as attachment", a photo in the text, and a type with no
    /// second half.
    func testMessagesAttachedAndPicturesInTheText() throws {
        let raw = """
        From: a@example.com
        Subject: Two things
        Content-Type: multipart/mixed; boundary=b

        --b
        Content-Type: text

        See below.
        --b
        Content-Type: image/jpeg; name="Beach.jpg"
        Content-Disposition: inline; filename="Beach.jpg"
        Content-Transfer-Encoding: base64

        AAAA
        --b
        Content-Type: message/rfc822; name="Old.eml"
        Content-Disposition: attachment; filename="Old.eml"

        Subject: The old one

        Original words.
        --b--
        """
        let text = try XCTUnwrap(EmailText.text(from: Data(raw.utf8)))
        XCTAssertEqual(text, """
        From: a@example.com
        Subject: Two things
        Attachments (not included here): Beach.jpg

        See below.

        Forwarded message:
        Subject: The old one

        Original words.
        """)
    }

    func testAttachedFilesAreReadWithTheMessage() {
        let email = """
        From: Shop <shop@example.com>
        Subject: Your bill
        Content-Type: multipart/mixed; boundary=b

        --b
        Content-Type: text/plain

        The bill is attached.
        --b
        Content-Type: text/csv; name="bill.csv"
        Content-Disposition: attachment; filename="bill.csv"
        Content-Transfer-Encoding: base64

        \(Data("Item,Sum\nLamp,40".utf8).base64EncodedString())
        --b
        Content-Type: application/zip; name="photos.zip"
        Content-Disposition: attachment; filename="photos.zip"
        Content-Transfer-Encoding: base64

        UEsDBA==
        --b--
        """
        let text = EmailText.text(from: Data(email.utf8)) { name, data in
            name == "bill.csv" ? "Read: " + String(decoding: data, as: UTF8.self) : nil
        }
        XCTAssertEqual(text, """
        From: Shop <shop@example.com>
        Subject: Your bill
        Attachments: bill.csv
        Attachments (not included here): photos.zip

        The bill is attached.

        Attached file bill.csv:
        Read: Item,Sum
        Lamp,40
        """)
    }

    func testAnHTMLOnlyEmailIsReadAsText() {
        let html = "<html><body><h2>News</h2><p>Hello &amp; <b>welcome</b>,\nall</p><p>Second</p></body></html>"
        let email = """
        From: news@example.com
        Subject: Weekly
        Content-Type: text/html; charset=utf-8
        Content-Transfer-Encoding: base64

        \(Data(html.utf8).base64EncodedString(options: .lineLength64Characters))
        """
        XCTAssertEqual(EmailText.text(from: Data(email.utf8)), "From: news@example.com\nSubject: Weekly\n\nNews\nHello & welcome, all\nSecond")
    }

    func testAForwardedMessageIsIncluded() {
        let email = """
        From: ana@example.com
        Subject: Fwd: Lunch
        Content-Type: multipart/mixed; boundary=b

        --b
        Content-Type: text/plain

        See below.
        --b
        Content-Type: message/rfc822

        From: bo@example.com
        Subject: Lunch

        Noon on Friday?
        --b--
        """
        XCTAssertEqual(EmailText.text(from: Data(email.utf8)), """
        From: ana@example.com
        Subject: Fwd: Lunch

        See below.

        Forwarded message:
        From: bo@example.com
        Subject: Lunch

        Noon on Friday?
        """)
    }

    func testSavedEmailsAreImported() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Lunch.eml")
        try "From: bo@example.com\nSubject: Lunch\n\nNoon on Friday?\n".write(to: url, atomically: true, encoding: .utf8)
        XCTAssertTrue(DocumentImporter.supportedExtensions.contains("eml"))
        XCTAssertEqual(DocumentImporter.extractText(from: url), "From: bo@example.com\nSubject: Lunch\n\nNoon on Friday?")

        let bill = folder.appendingPathComponent("Bill.eml")
        try """
        Subject: Bill
        Content-Type: multipart/mixed; boundary=b

        --b
        Content-Type: application/octet-stream; name="../May: costs.csv"
        Content-Disposition: attachment

        Item,Sum
        Lamp,40
        Desk,60
        --b--
        """.write(to: bill, atomically: true, encoding: .utf8)
        let read = try XCTUnwrap(DocumentImporter.extractText(from: bill))
        XCTAssertTrue(read.contains("Attached file ../May: costs.csv:"), read)
        XCTAssertTrue(read.contains("Item | Sum\nLamp | 40\nDesk | 60"), read)
    }
}
