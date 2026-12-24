import XCTest
@testable import LocalMind

/// Exported Evernote notebooks, as versions 6 to 10 write them.
final class EvernoteTextTests: XCTestCase {
    private func text(_ notes: String, readingFiles: EmailText.FileReader = { _, _ in nil }) -> String? {
        let whole = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE en-export SYSTEM \"http://xml.evernote.com/pub/evernote-export4.dtd\">\n<en-export>\(notes)</en-export>"
        return EvernoteText.text(Data(whole.utf8), readingFiles: readingFiles)
    }

    private func content(_ body: String) -> String {
        "<content><![CDATA[<?xml version=\"1.0\"?><!DOCTYPE en-note SYSTEM \"http://xml.evernote.com/pub/enml2.dtd\"><en-note>\(body)</en-note>]]></content>"
    }

    func testNotesWithDaysTagsAndChecklists() {
        let first = "<note><title>Trip &amp; packing</title><created>20260302T120000Z</created><updated>20260302T121500Z</updated><tag>travel</tag><tag>2026</tag>"
            + content("<div>Before we go:</div><div><en-todo checked=\"true\"/>Passports</div><div><en-todo/>Charger</div>"
                + "<ul style=\"--en-todo:true;\"><li style=\"--en-checked:false;\"><div>Water plants</div></li></ul>") + "</note>"
        let second = "<note>" + content("<div>The code is <en-crypt hint=\"x\">AAAA</en-crypt></div>") + "<created>20260304T120000Z</created></note>"
        XCTAssertEqual(text(first + "\n" + second), """
        ── Trip & packing ──
        Created: 2026-03-02
        Tags: travel, 2026
        Before we go:
        ☑ Passports
        ☐ Charger
        ☐ Water plants

        ── Untitled note ──
        Created: 2026-03-04
        The code is [encrypted in Evernote]
        """)
    }

    func testTasksComeInsteadOfTheirPlaceholder() {
        let note = "<note><title>To do</title>"
            + content("<div style=\"--en-task-group:true; color:#868686\"><div>Content not supported</div><div><div>This block is a placeholder</div></div></div><div>After</div>")
            + "<task><title>Call Ana</title><taskStatus>open</taskStatus><dueDate>20260528T120000Z</dueDate></task>"
            + "<task><title>Pay rent</title><taskStatus>completed</taskStatus></task></note>"
        XCTAssertEqual(text(note), "── To do ──\nAfter\nTasks:\n☐ Call Ana (due 2026-05-28)\n☑ Pay rent")
    }

    func testAttachedFilesAreRead() throws {
        let file = Data("Total 42".utf8).base64EncodedString()
        func resource(_ type: String, _ name: String) -> String {
            "<resource><data encoding=\"base64\">\n\(file.prefix(4))\n\(file.dropFirst(4))\n</data><mime>\(type)</mime>"
                + (name.isEmpty ? "" : "<resource-attributes><file-name>\(name)</file-name></resource-attributes>") + "</resource>"
        }
        let note = "<note><title>Bills</title>" + content("<div>See the file</div><en-media type=\"application/pdf\" hash=\"a\"/>")
            + resource("application/pdf", "march.pdf") + resource("image/png", "") + resource("image/png", "") + "</note>"
        let result = try XCTUnwrap(text(note) { name, data in name == "march.pdf" ? String(decoding: data, as: UTF8.self) : nil })
        XCTAssertEqual(result, """
        ── Bills ──
        Attachments: march.pdf
        Attachments (not included here): 2 pictures
        See the file
        Attached file march.pdf:
        Total 42
        """)
    }

    func testEveryPassageOfALongNoteSaysWhichItIs() throws {
        let lines = (1...80).map { "<div>Line number \($0) of what was said about the kitchen.</div>" }.joined()
        let result = try XCTUnwrap(text("<note><title>Kitchen</title>" + content(lines) + "</note>"))
        for chunk in EmbeddingService.chunk(result) {
            XCTAssertTrue(chunk.contains("── Kitchen"), chunk)
        }
        XCTAssertTrue(result.contains("Line number 80 of"))
    }

    func testDaysAreTheReadersOwn() {
        XCTAssertEqual(EvernoteText.day("20260302T013000Z", in: TimeZone(identifier: "America/New_York")!), "2026-03-01")
        XCTAssertEqual(EvernoteText.day("20260302T013000Z", in: TimeZone(identifier: "Europe/Sofia")!), "2026-03-02")
        XCTAssertNil(EvernoteText.day("yesterday"))
    }

    func testDamagedFilesDoNotCrash() {
        for raw in ["", "<note>", "</note>", "<note></note>", "<note><content></note>", "<note></content><content></note>", "<resource><note></resource></note>",
                    "<note><title>A</title><resource></resource></note>", "<note><resource><data></resource><title>B</title></note>", "<note><resource></note></resource>"] {
            _ = text(raw)
        }
        XCTAssertNil(text(""))
        XCTAssertEqual(text("<note><title>Only a name</title></note>"), "── Only a name ──")
    }
}
