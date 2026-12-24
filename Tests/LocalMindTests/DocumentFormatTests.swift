//
//  DocumentFormatTests.swift
//  LocalMindTests
//
//  Text comes out of zip-based office documents, in reading order, and
//  spreadsheets come out as rows.
//

import AppKit
import PDFKit
import XCTest
@testable import LocalMind

final class DocumentFormatTests: XCTestCase {

    private var workDir: URL!

    override func setUpWithError() throws {
        workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalMindFormats-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: workDir)
        super.tearDown()
    }

    /// Zips `entries` (path → contents) into a file named `name`.
    private func archive(named name: String, _ entries: [String: String]) throws -> URL {
        let source = workDir.appendingPathComponent("src-\(UUID().uuidString)")
        for (path, contents) in entries {
            let file = source.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try contents.write(to: file, atomically: true, encoding: .utf8)
        }
        let output = workDir.appendingPathComponent(name)
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.currentDirectoryURL = source
        zip.arguments = ["-q", "-r", output.path, "."]
        zip.standardOutput = FileHandle.nullDevice
        zip.standardError = FileHandle.nullDevice
        try zip.run()
        zip.waitUntilExit()
        XCTAssertEqual(zip.terminationStatus, 0)
        return output
    }

    private func slide(_ text: String) -> String {
        #"<p:sld><p:txBody><a:p><a:r><a:t>\#(text)</a:t></a:r></a:p></p:txBody></p:sld>"#
    }

    /// Zips a folder's contents, which needn't be text.
    private func zip(_ files: [String: Data], into output: URL) throws {
        let source = workDir.appendingPathComponent("src-\(UUID().uuidString)")
        for (path, contents) in files {
            let file = source.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try contents.write(to: file)
        }
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.currentDirectoryURL = source
        zip.arguments = ["-q", "-r", output.path, "."]
        try zip.run()
        zip.waitUntilExit()
        XCTAssertEqual(zip.terminationStatus, 0)
    }

    func testPagesAndKeynoteDocumentsAreRead() throws {
        let letter = workDir.appendingPathComponent("Quote.pages")
        try zip(["Index/Document.iwa": IWorkTextTests.letter, "preview.jpg": Data([0xFF, 0xD8])], into: letter)
        let text = try XCTUnwrap(DocumentImporter.extractText(from: letter, keepingPages: true))
        XCTAssertTrue(text.contains("Dear Ana,"), text)
        XCTAssertTrue(text.contains("Oak table"), text)
        XCTAssertFalse(DocumentImporter.isPasswordProtected(letter))

        // A document that is a folder, with the files in an archive inside.
        let deck = workDir.appendingPathComponent("Year.key")
        try FileManager.default.createDirectory(at: deck, withIntermediateDirectories: true)
        try zip(["Index/Presentation.iwa": IWorkTextTests.deck], into: deck.appendingPathComponent("Index.zip"))
        let slides = try XCTUnwrap(DocumentImporter.extractText(from: deck, keepingPages: true))
        XCTAssertEqual(
            DocumentPages.labelled(slides, name: "Year.key").components(separatedBy: "[Slide ").count, 3, slides
        )
        XCTAssertTrue(slides.contains("Notes: Thank the Sofia team"), slides)
        XCTAssertFalse(DocumentImporter.isFolder(deck))

        let locked = workDir.appendingPathComponent("Secret.numbers")
        try zip([".iwpv2": Data([2, 0]), "Index/Document.iwa": Data([9, 9, 9])], into: locked)
        XCTAssertNil(DocumentImporter.extractText(from: locked))
        XCTAssertTrue(DocumentImporter.isPasswordProtected(locked))
    }

    func testOldOfficeFilesAndOutlookEmailsAreRead() throws {
        func file(_ name: String, _ data: Data) throws -> URL {
            let url = workDir.appendingPathComponent(name)
            try data.write(to: url)
            return url
        }
        let costs = try XCTUnwrap(DocumentImporter.extractText(from: file("Costs.xls", OldExcelTextTests.workbook)))
        XCTAssertTrue(costs.contains("2024-03-14 | 1234.5 | 12.5%"), costs)
        let deck = try file("Plans.ppt", OldPowerPointTextTests.deck)
        let slides = try XCTUnwrap(DocumentImporter.extractText(from: deck, keepingPages: true))
        XCTAssertTrue(DocumentPages.labelled(slides, name: "Plans.ppt").contains("[Slide 2]\nPlans"), slides)
        let email = try XCTUnwrap(DocumentImporter.extractText(from: file("Offer.msg", OutlookTextTests.message)))
        XCTAssertTrue(email.contains("From: Ана <ana@example.com>"), email)
        let page = CompoundFileTests.container([("__substg1.0_1013001F", CompoundFileTests.wide("<html><body><p>Only a <b>page</b></p></body></html>"))])
        XCTAssertEqual(try DocumentImporter.extractText(from: file("Page.msg", page)), "Only a page")
        // Letters from before Unicode, Thai and Japanese among them.
        for (codePage, text) in [(1251, "Цена"), (932, "価格"), (936, "价格"), (949, "가격"), (950, "價格"), (874, "ราคา"), (866, "Цена")] {
            let encoding = try XCTUnwrap(CompoundFile.encodingName(codePage).flatMap(DocumentImporter.encoding(named:)), "\(codePage)")
            XCTAssertEqual(CompoundFile.text(try XCTUnwrap(text.data(using: encoding)), codePage: codePage), text)
        }
    }

    func testAZipArchivesFilesAreReadUnderTheirPaths() throws {
        let bundle = workDir.appendingPathComponent("From Ana.zip")
        try zip([
            "notes/b.txt": Data("Second".utf8), "notes/a.txt": Data("First".utf8), "costs.csv": Data("Item,Sum\nLamp,40".utf8),
            "__MACOSX/notes/a.txt": Data("Noise".utf8), "photo.png": Data([1, 2]), "inner.zip": Data("PK".utf8)
        ], into: bundle)
        XCTAssertEqual(
            DocumentImporter.extractText(from: bundle),
            "── costs.csv ──\n## Table: costs\nItem | Sum\nLamp | 40\n\n── notes/a.txt ──\nFirst\n\n── notes/b.txt ──\nSecond"
        )
        XCTAssertFalse(DocumentImporter.isPasswordProtected(bundle))
        // When it's picked, not for lying in a folder.
        XCTAssertEqual(DocumentImporter.collectSupportedFiles(from: [bundle]), [bundle])
        XCTAssertEqual(DocumentImporter.collectSupportedFiles(from: [workDir]).filter { $0.pathExtension == "zip" }, [])

        // What Google sends of someone's Gmail.
        let gmail = workDir.appendingPathComponent("takeout.zip")
        let mail = "From 1@xxx Tue Jan 06 09:00:00 +0000 2026\nFrom: Ana\nSubject: Lunch\n\nAt noon.\n"
        try zip(["Takeout/Mail/All mail.mbox": Data(mail.utf8)], into: gmail)
        XCTAssertEqual(
            DocumentImporter.extractText(from: gmail),
            "── Takeout/Mail/All mail.mbox ──\n── Email 1 ──\nFrom: Ana\nSubject: Lunch\n\nAt noon."
        )

        // Notion's: a zip in a zip, with IDs in the names, and a database
        // both as shown and whole.
        let id = "0f3c5b1e9a7d4c2f8e6b1a2c3d4e5f60"
        let part = workDir.appendingPathComponent("ExportBlock-Part-1.zip")
        try zip([
            "Trips \(id).md": Data("# Trips\n\n[Rome](Trips%20\(id)/Rome%20\(id).md)".utf8), "Trips \(id)/Rome \(id).md": Data("Colosseum".utf8),
            "Costs \(id).csv": Data("Item,Sum\nLamp,40".utf8), "Costs \(id)_all.csv": Data("Item,Sum\nLamp,40\nBed,90".utf8)
        ], into: part)
        let notion = workDir.appendingPathComponent("Notion.zip")
        try zip(["ExportBlock-Part-1.zip": Data(contentsOf: part)], into: notion)
        XCTAssertEqual(
            DocumentImporter.extractText(from: notion),
            "── Costs.csv ──\n## Table: Costs\nItem | Sum\nLamp | 40\nBed | 90\n\n── Trips.md ──\n# Trips\n\nRome\n\n── Trips/Rome.md ──\nColosseum"
        )

        // A link to a file outside isn't followed.
        let outside = workDir.appendingPathComponent("secret.txt")
        try Data("Private".utf8).write(to: outside)
        let source = workDir.appendingPathComponent("linked")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: source.appendingPathComponent("link.txt"), withDestinationURL: outside)
        let package = source.appendingPathComponent("Mail.mbox")
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: package.appendingPathComponent("mbox"), withDestinationURL: outside)
        let linked = workDir.appendingPathComponent("Linked.zip")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.currentDirectoryURL = source
        process.arguments = ["-q", "-y", "-r", linked.path, "."]
        try process.run()
        process.waitUntilExit()
        XCTAssertNil(DocumentImporter.extractText(from: linked))
    }

    func testAWhatsAppChatIsReadFromItsZip() throws {
        let file = workDir.appendingPathComponent("WhatsApp Chat - Ana.zip")
        let chat = (1...3).map { "[24.03.26, 18:0\($0):10] Ana: Hello \($0)" }.joined(separator: "\n")
        try zip(["_chat.txt": Data(chat.utf8)], into: file)
        XCTAssertEqual(
            DocumentImporter.extractText(from: file),
            "── _chat.txt ──\n## Chat: WhatsApp\n3 messages from Tuesday, 24 March 2026 to Tuesday, 24 March 2026. By sender: Ana 3\n\n"
                + "── Tuesday, 24 March 2026 ──\n18:01 Ana: Hello 1\n18:02 Ana: Hello 2\n18:03 Ana: Hello 3"
        )
    }

    func testABanksFilesAreReadAsATable() throws {
        let file = workDir.appendingPathComponent("march.qif")
        try Data("!Type:Bank\nD3/20'26\nT-20.50\nPLidl\n^\n".utf8).write(to: file)
        XCTAssertTrue(DocumentImporter.supportedExtensions.isSuperset(of: ["ofx", "qfx", "qif"]))
        XCTAssertEqual(
            DocumentImporter.extractText(from: file),
            "## Table: march\nDate | Description | Money out | Money in\n2026-03-20 | Lidl | 20.5"
        )
        let other = workDir.appendingPathComponent("other.xml")
        try Data("<a>1</a>".utf8).write(to: other)
        XCTAssertEqual(DocumentImporter.extractText(from: other), "<a>1</a>")
    }

    func testAFoldersDecksAreFoundAndItsPrivateKeysLeftAlone() throws {
        let folder = workDir.appendingPathComponent("Work")
        let deck = folder.appendingPathComponent("Year.key")
        try FileManager.default.createDirectory(at: deck.appendingPathComponent("Data"), withIntermediateDirectories: true)
        try Data("PK".utf8).write(to: deck.appendingPathComponent("Index.zip"))
        try Data("a caption".utf8).write(to: deck.appendingPathComponent("Data/notes.txt"))
        try Data("PK\u{3}\u{4}".utf8).write(to: folder.appendingPathComponent("Plan.key"))
        try Data("-----BEGIN PRIVATE KEY-----".utf8).write(to: folder.appendingPathComponent("server.key"))
        XCTAssertEqual(
            DocumentImporter.collectSupportedFiles(from: [folder]).map(\.lastPathComponent).sorted(), ["Plan.key", "Year.key"]
        )
        XCTAssertEqual(DocumentImporter.collectSupportedFiles(from: [deck]).map(\.lastPathComponent), ["Year.key"])
    }

    func testPowerPointSlidesComeOutInSlideOrder() throws {
        var entries: [String: String] = [:]
        for number in 1...11 {
            entries["ppt/slides/slide\(number).xml"] = slide("Slide number \(number)")
        }
        // Layouts and relationship files aren't slide text.
        entries["ppt/slideLayouts/slideLayout1.xml"] = slide("Layout placeholder")
        entries["ppt/slides/_rels/slide1.xml.rels"] = "<Relationships/>"
        let url = try archive(named: "deck.pptx", entries)

        let text = try XCTUnwrap(DocumentImporter.extractText(from: url))
        let lines = text.components(separatedBy: .newlines).filter { !$0.isEmpty }
        XCTAssertEqual(lines, (1...11).map { "Slide number \($0)" })
    }

    func testPowerPointFollowsTheDeckOrderAndKeepsSpeakerNotes() throws {
        let presentation = #"<p:presentation xmlns:r="urn:r"><p:sldIdLst><p:sldId id="257" r:id="rId3"/><p:sldId id="256" r:id="rId2"/></p:sldIdLst></p:presentation>"#
        let relationships = #"<Relationships><Relationship Id="rId2" Type="urn:slide" Target="slides/slide1.xml"/><Relationship Id="rId3" Type="urn:slide" Target="slides/slide2.xml"/></Relationships>"#
        let slideRelationships = #"<Relationships><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/notesSlide" Target="../notesSlides/notesSlide1.xml"/></Relationships>"#
        let notes = """
        <p:notes><p:sp><p:txBody><a:p><a:r><a:t>Mention the </a:t></a:r><a:r><a:t>budget</a:t></a:r></a:p></p:txBody></p:sp>\
        <p:sp><p:txBody><a:p><a:fld id="{1}" type="slidenum"><a:t>2</a:t></a:fld></a:p></p:txBody></p:sp></p:notes>
        """
        let url = try archive(named: "talk.pptx", [
            "ppt/presentation.xml": presentation,
            "ppt/_rels/presentation.xml.rels": relationships,
            "ppt/slides/slide1.xml": slide("Moved to the end"),
            "ppt/slides/slide2.xml": slide("Now first"),
            "ppt/slides/_rels/slide1.xml.rels": slideRelationships,
            "ppt/notesSlides/notesSlide1.xml": notes,
        ])

        XCTAssertEqual(DocumentImporter.extractText(from: url), "Now first\n\nMoved to the end\nNotes: Mention the budget")
        XCTAssertEqual(
            DocumentPages.labelled(DocumentImporter.extractText(from: url, keepingPages: true) ?? "", name: "talk.pptx"),
            "[Slide 1]\nNow first\n\n[Slide 2]\nMoved to the end\nNotes: Mention the budget"
        )
    }

    /// A book in print and in Braille has two package files, and older books
    /// name their chapters .xml.
    func testTheContainerSaysWhichVersionOfABookIsRead() {
        let chapters = DocumentImporter.epubChapters([
            ("meta-inf/container.xml", "<rootfiles><rootfile full-path=\"EPUB/package.opf\"/><rootfile full-path=\"EPUB/package-braille.opf\"/></rootfiles>"),
            ("epub/package-braille.opf", "<item id=\"a\" href=\"b.xhtml\"/><itemref idref=\"a\"/>"),
            ("epub/package.opf", "<item id=\"a\" href=\"c.xml\"/><itemref idref=\"a\"/>"),
            ("epub/b.xhtml", "Braille"),
            ("epub/c.xml", "Print"),
        ])
        XCTAssertEqual(chapters, ["Print"])
        XCTAssertEqual(DocumentImporter.epubChapters([("a.xhtml", "One"), ("meta-inf/container.xml", "x"), ("b.svg", "y")]), ["One"])
    }

    func testTextBoxesFootersAndDescriptionsStayApart() {
        XCTAssertEqual(DocumentImporter.openDocumentText("""
        <office:styles><style:style/><style:style/></office:styles><office:body>\
        <presentation:footer-decl presentation:name="f">My footer</presentation:footer-decl>\
        <text:h>Title</text:h><text:p>Around<draw:frame><draw:text-box><text:p>Inside</text:p></draw:text-box></draw:frame></text:p>\
        <text:p>See <draw:frame><svg:title>formula</svg:title></draw:frame>and <text:page-number>4</text:page-number></text:p></office:body>
        """), "Title\nAround\nInside\nSee formula and 4")
    }

    func testOpenDocumentSlidesKeepTheirNumbers() {
        let xml = """
        <office:body><office:presentation><presentation:footer-decl presentation:name="f">Footer</presentation:footer-decl>\
        <draw:page draw:name="page1"><text:p>Welcome</text:p><presentation:notes><draw:page-thumbnail/><text:p>Say hello</text:p></presentation:notes></draw:page>\
        <draw:page draw:name="page2"/><draw:page draw:name="page3"><text:p>Costs</text:p></draw:page></office:presentation></office:body>
        """
        XCTAssertEqual(
            DocumentPages.labelled(DocumentImporter.openDocumentSlides(xml) ?? "", name: "Talk.odp"),
            "[Slide 1]\nWelcome\nSay hello\n\n[Slide 3]\nCosts"
        )
        XCTAssertEqual(DocumentImporter.openDocumentSlides("<office:body><text:p>No slides</text:p></office:body>"), "No slides")
    }

    /// The styles at the top once made this take longer than anyone waits.
    func testAnOpenDocumentFullOfStylesIsReadQuickly() {
        let styles = String(repeating: "<style:style style:name=\"P1\"><style:text-properties/></style:style>", count: 20_000)
        let start = Date()
        XCTAssertEqual(DocumentImporter.openDocumentText("<office:body><text:p>\(styles)Hello</text:p></office:body>"), "Hello")
        XCTAssertLessThan(Date().timeIntervalSince(start), 20)
    }

    func testNotebooksFromBeforeVersionFourAreRead() {
        let old = """
        {"nbformat": 3, "metadata": {}, "worksheets": [{"cells": [
          {"cell_type": "heading", "level": 2, "source": ["Results"]},
          {"cell_type": "code", "language": "python", "input": ["x = 1\\n", "print(x)"], "outputs": []}]}]}
        """
        XCTAssertEqual(DocumentImporter.notebookText(Data(old.utf8)), "## Results\n\n```python\nx = 1\nprint(x)\n```")
    }

    /// What's said can begin with "NOTE", and cues can follow each other, or
    /// the header, without a blank line.
    func testSubtitlesKeepWhatOnlyLooksLikeAComment() {
        XCTAssertEqual(DocumentImporter.subtitleText("""
        WEBVTT
        00:00.000 --> 00:01.000
        First

        NOTE left out

        00:01.000 --> 00:02.000
        NOTE this down
        00:02.000 --> 00:03.000
        STYLE
        3
        00:03.000 --> 00:04.000
        matters
        """), "First\nNOTE this down\nSTYLE\nmatters")
    }

    /// SmartArt keeps its words in a file of its own.
    func testSmartArtIsRead() throws {
        let type = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/diagramData"
        let diagram = """
        <dgm:dataModel><dgm:ptLst><dgm:pt><dgm:t><a:p><a:r><a:t>Plan</a:t></a:r></a:p></dgm:t></dgm:pt>\
        <dgm:pt><dgm:t><a:p><a:r><a:t>Build &amp; test</a:t></a:r></a:p></dgm:t></dgm:pt></dgm:ptLst></dgm:dataModel>
        """
        let deck = try archive(named: "steps.pptx", [
            "ppt/slides/slide1.xml": slide("Our steps"),
            "ppt/slides/_rels/slide1.xml.rels": "<Relationships><Relationship Id=\"rId2\" Type=\"\(type)\" Target=\"../diagrams/data1.xml\"/></Relationships>",
            "ppt/diagrams/data1.xml": diagram,
        ])
        XCTAssertEqual(DocumentImporter.extractText(from: deck), "Our steps\nPlan\nBuild & test")

        let document = """
        <w:document><w:body><w:p><w:r><w:t>Our steps:</w:t></w:r><w:r><w:drawing><a:graphicData>\
        <dgm:relIds r:dm="rId7" r:lo="rId8"/></a:graphicData></w:drawing></w:r></w:p>\
        <w:p><w:r><w:delInstrText> HYPERLINK "x" </w:delInstrText></w:r><w:r><w:t>End</w:t></w:r></w:p></w:body></w:document>
        """
        let word = try archive(named: "steps.docx", [
            "word/document.xml": document,
            "word/_rels/document.xml.rels": "<Relationships><Relationship Id=\"rId7\" Type=\"\(type)\" Target=\"diagrams/data1.xml\"/></Relationships>",
            "word/diagrams/data1.xml": diagram,
        ])
        let lines = try XCTUnwrap(DocumentImporter.extractText(from: word)).components(separatedBy: .newlines)
        XCTAssertEqual(lines, ["Our steps:", "Plan", "Build & test", "End"])
    }

    func testOpenDocumentTextKeepsParagraphs() throws {
        let content = """
        <office:document-content><office:body><office:text>\
        <text:h>Quarterly plan</text:h>\
        <text:p>Ship the importer &amp; tests.</text:p>\
        </office:text></office:body></office:document-content>
        """
        let url = try archive(named: "plan.odt", ["content.xml": content, "styles.xml": "<x>Not content</x>"])

        let text = try XCTUnwrap(DocumentImporter.extractText(from: url))
        XCTAssertEqual(text.components(separatedBy: .newlines), ["Quarterly plan", "Ship the importer & tests."])
    }

    func testWordJoinsSplitRunsAndSkipsDeletionsAndFieldCodes() throws {
        let document = """
        <w:document><w:body>\
        <w:p><w:r><w:t>Hel</w:t></w:r><w:proofErr w:type="spellStart"/><w:r><w:t>lo</w:t></w:r>\
        <w:r><w:t xml:space="preserve"> world</w:t></w:r></w:p>\
        <w:p><w:pPr><w:tabs><w:tab w:val="left" w:pos="720"/></w:tabs></w:pPr>\
        <w:r><w:t>Name</w:t></w:r><w:r><w:tab/></w:r><w:r><w:t>Value</w:t></w:r></w:p>\
        <w:p><w:del w:id="1"><w:r><w:delText>removed </w:delText></w:r></w:del><w:r><w:t>kept</w:t></w:r></w:p>\
        <w:p><w:r><w:fldChar w:fldCharType="begin"/></w:r><w:r><w:instrText xml:space="preserve"> PAGE </w:instrText></w:r>\
        <w:r><w:fldChar w:fldCharType="end"/></w:r><w:r><w:t>3</w:t></w:r></w:p>\
        </w:body></w:document>
        """
        let url = try archive(named: "letter.docx", [
            "word/document.xml": document,
            "word/styles.xml": "<w:styles>Not content</w:styles>",
        ])

        let text = try XCTUnwrap(DocumentImporter.extractText(from: url))
        XCTAssertEqual(text.components(separatedBy: .newlines), ["Hello world", "Name Value", "kept", "3"])
    }

    func testWordFootnotesAndEndnotesAreRead() throws {
        // Named document2.xml, as some files from Word for the web are.
        let document = """
        <w:document><w:body><w:p><w:r><w:t>Rent rises yearly</w:t></w:r><w:r><w:footnoteReference w:id="3"/></w:r>\
        <w:r><w:t>, by law</w:t></w:r><w:r><w:endnoteReference w:id="1"/></w:r></w:p>\
        <w:p><w:r><w:t>Pets</w:t></w:r><w:r><w:footnoteReference w:id="2"/></w:r></w:p></w:body></w:document>
        """
        let footnotes = """
        <w:footnotes><w:footnote w:type="separator" w:id="-1"><w:p><w:r><w:separator/></w:r></w:p></w:footnote>\
        <w:footnote w:id="2"><w:p><w:r><w:footnoteRef/></w:r><w:r><w:t>Cats only.</w:t></w:r></w:p></w:footnote>\
        <w:footnote w:id="3"><w:p><w:r><w:t>At most 3%.</w:t></w:r></w:p></w:footnote></w:footnotes>
        """
        let endnotes = "<w:endnotes><w:endnote w:id=\"1\"><w:p><w:r><w:t>Act 12.</w:t></w:r></w:p></w:endnote></w:endnotes>"
        let url = try archive(named: "lease.docx", [
            "word/document2.xml": document, "word/footnotes.xml": footnotes, "word/endnotes.xml": endnotes
        ])
        let text = try XCTUnwrap(DocumentImporter.extractText(from: url))
        XCTAssertEqual(text.components(separatedBy: .newlines).filter { !$0.isEmpty }, [
            "Rent rises yearly[1], by law[3]", "Pets[2]", "Notes:", "[1] At most 3%.", "[2] Cats only.", "[3] Act 12."
        ])
    }

    func testOpenDocumentNotesAndDeletedText() {
        let xml = """
        <office:text><text:tracked-changes><text:changed-region><text:deletion><text:p>Old opening</text:p></text:deletion>\
        </text:changed-region></text:tracked-changes><text:p>Rent rises<text:note text:id="ftn1" text:note-class="footnote">\
        <text:note-citation>1</text:note-citation><text:note-body><text:p>At most 3%.</text:p></text:note-body></text:note> yearly.</text:p>\
        <text:p>Pets<text:note text:id="ftn2" text:note-class="footnote"><text:note-citation>2</text:note-citation>\
        <text:note-body><text:p>Cats only.</text:p></text:note-body></text:note></text:p></office:text>
        """
        XCTAssertEqual(DocumentImporter.openDocumentText(xml)?.components(separatedBy: "\n").filter { !$0.isEmpty },
                       ["Rent rises[1] yearly.", "Pets[2]", "Notes:", "[1] At most 3%.", "[2] Cats only."])
    }

    func testWordTextBoxesComeOnceWithoutTheirPosition() throws {
        let document = """
        <w:document><w:body><w:p><w:r><mc:AlternateContent><mc:Choice Requires="wps"><w:drawing>\
        <wp:positionH relativeFrom="column"><wp:posOffset>3175</wp:posOffset></wp:positionH>\
        <wp:positionV relativeFrom="page"><wp:align>top</wp:align></wp:positionV>\
        <wps:txbx><w:txbxContent><w:p><w:r><w:t>Boxed note</w:t></w:r></w:p></w:txbxContent></wps:txbx>\
        <wp14:sizeRelH relativeFrom="margin"><wp14:pctWidth>40000</wp14:pctWidth></wp14:sizeRelH>\
        </w:drawing></mc:Choice><mc:Fallback><w:pict><w:txbxContent><w:p><w:r><w:t>Boxed note</w:t></w:r></w:p></w:txbxContent></w:pict></mc:Fallback>\
        </mc:AlternateContent></w:r></w:p><w:p><w:r><w:t>Body</w:t></w:r></w:p></w:body></w:document>
        """
        let url = try archive(named: "box.docx", ["word/document.xml": document])
        let text = try XCTUnwrap(DocumentImporter.extractText(from: url))
        XCTAssertEqual(text.components(separatedBy: .newlines).filter { !$0.isEmpty }, ["Boxed note", "Body"])
    }

    func testPowerPointStyleIdsAndAnimationsAreNotText() throws {
        let animated = """
        <p:sld><a:tbl><a:tblPr firstRow="1"><a:tableStyleId>{5C22544A-7EE6-4342-B048-85BDC9FD1C3A}</a:tableStyleId></a:tblPr>\
        <a:tr h="1"><a:tc><a:txBody><a:p><a:r><a:t>Q1</a:t></a:r></a:p></a:txBody></a:tc></a:tr></a:tbl>\
        <p:timing><p:attrNameLst><p:attrName>style.visibility</p:attrName></p:attrNameLst></p:timing></p:sld>
        """
        let url = try archive(named: "animated.pptx", ["ppt/slides/slide1.xml": animated])
        XCTAssertEqual(DocumentImporter.extractText(from: url), "Q1")
    }

    func testWordTableRowsStayTogether() throws {
        let document = """
        <w:document><w:body><w:p><w:r><w:t>Team</w:t></w:r></w:p><w:tbl><w:tblGrid/>\
        <w:tr><w:trPr/><w:tc><w:tcPr/><w:p><w:r><w:t>Name</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Age</w:t></w:r></w:p></w:tc></w:tr>\
        <w:tr><w:tc><w:p><w:r><w:t>Ann &amp; Bo</w:t></w:r></w:p><w:p><w:r><w:t>(twins)</w:t></w:r></w:p></w:tc>\
        <w:tc><w:p><w:r><w:t>30</w:t></w:r></w:p></w:tc><w:tc><w:p/></w:tc></w:tr>\
        </w:tbl><w:p><w:r><w:t>End</w:t></w:r></w:p></w:body></w:document>
        """
        let url = try archive(named: "team.docx", ["word/document.xml": document])

        let text = try XCTUnwrap(DocumentImporter.extractText(from: url))
        XCTAssertEqual(text.components(separatedBy: .newlines), ["Team", "Name | Age", "Ann & Bo (twins) | 30", "End"])
    }

    func testOpenDocumentAndPowerPointTableRowsStayTogether() throws {
        let content = """
        <office:document-content><office:body><office:text><table:table table:name="T">\
        <table:table-row><table:table-cell><text:p>City</text:p></table:table-cell><table:table-cell><text:p>Sales</text:p></table:table-cell></table:table-row>\
        <table:table-row><table:table-cell><text:p>Oslo</text:p></table:table-cell><table:table-cell><text:p>12</text:p></table:table-cell>\
        <table:table-cell table:number-columns-repeated="3"/></table:table-row>\
        </table:table></office:text></office:body></office:document-content>
        """
        let document = try archive(named: "sales.odt", ["content.xml": content])
        XCTAssertEqual(DocumentImporter.extractText(from: document), "City | Sales\nOslo | 12")

        let tableSlide = """
        <p:sld><a:tbl><a:tr h="1"><a:tc><a:txBody><a:p><a:r><a:t>Q1</a:t></a:r></a:p></a:txBody><a:tcPr/></a:tc>\
        <a:tc><a:txBody><a:p><a:r><a:t>Up</a:t></a:r></a:p></a:txBody></a:tc></a:tr></a:tbl></p:sld>
        """
        let deck = try archive(named: "table.pptx", ["ppt/slides/slide1.xml": tableSlide])
        XCTAssertEqual(DocumentImporter.extractText(from: deck), "Q1 | Up")
    }

    func testOpenDocumentJoinsSpansAndSkipsComments() throws {
        let content = """
        <office:document-content><office:body><office:text>\
        <text:p>Split<text:span text:style-name="T1">word</text:span><text:s/>here\
        <office:annotation><text:p>A reviewer's comment</text:p></office:annotation></text:p>\
        </office:text></office:body></office:document-content>
        """
        let url = try archive(named: "draft.odt", ["content.xml": content])

        XCTAssertEqual(DocumentImporter.extractText(from: url), "Splitword here")
    }

    func testEPUBChaptersFollowTheSpineNotTheFileNames() throws {
        let package = """
        <package><manifest>\
        <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>\
        <item id="intro" href="Text/z%20intro.xhtml" media-type="application/xhtml+xml"/>\
        <item id="end" href="Text/a-end.xhtml" media-type="application/xhtml+xml"/>\
        </manifest><spine><itemref idref="intro"/><itemref idref="end"/></spine></package>
        """
        let url = try archive(named: "book.epub", [
            "OEBPS/content.opf": package,
            "OEBPS/nav.xhtml": "<html><body><p>Contents</p></body></html>",
            "OEBPS/Text/z intro.xhtml": "<html><body><p>Chapter one</p></body></html>",
            "OEBPS/Text/a-end.xhtml": "<html><head><title>Book</title></head><body><h2>The end</h2><p>They lived on H<sub>2</sub>O\nand <i>bread</i>.</p></body></html>",
            "META-INF/container.xml": "<container/>",
        ])

        XCTAssertEqual(DocumentImporter.extractText(from: url), "Chapter one\n\nThe end\nThey lived on H2O and bread.")
    }

    func testFilesThatNeedAPasswordAreRecognised() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("locked-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let image = NSImage(size: NSSize(width: 100, height: 100), flipped: false) { bounds in
            NSColor.white.setFill()
            bounds.fill()
            return true
        }
        let document = PDFDocument()
        document.insert(try XCTUnwrap(PDFPage(image: image)), at: 0)
        let locked = folder.appendingPathComponent("locked.pdf")
        XCTAssertTrue(document.write(to: locked, withOptions: [.userPasswordOption: "secret", .ownerPasswordOption: "secret"]))
        XCTAssertTrue(DocumentImporter.isPasswordProtected(locked))
        XCTAssertNil(DocumentImporter.extractText(from: locked))
        let open = folder.appendingPathComponent("open.pdf")
        XCTAssertTrue(document.write(to: open))
        XCTAssertFalse(DocumentImporter.isPasswordProtected(open))

        // What Word saves with a password isn't a zip any more.
        let word = folder.appendingPathComponent("locked.docx")
        try Data([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1, 0, 0]).write(to: word)
        XCTAssertTrue(DocumentImporter.isPasswordProtected(word))
        let zip = folder.appendingPathComponent("open.docx")
        try Data("PK\u{3}\u{4}rest".utf8).write(to: zip)
        XCTAssertFalse(DocumentImporter.isPasswordProtected(zip))
    }

    func testPackagePathsResolveRelativeParts() {
        XCTAssertEqual(DocumentImporter.resolvedPath("../Text/ch1.xhtml", relativeTo: "OEBPS/content"), "OEBPS/Text/ch1.xhtml")
        XCTAssertEqual(DocumentImporter.resolvedPath("./ch1.xhtml", relativeTo: ""), "ch1.xhtml")
    }

    func testExcelSheetsComeOutInTabOrderWithDatesAsDates() throws {
        let workbook = """
        <workbook xmlns:r="urn:r"><workbookPr/><sheets>\
        <sheet name="Budget &amp; Plan" sheetId="2" r:id="rId2"/>\
        <sheet name="Notes" sheetId="1" r:id="rId1"/>\
        </sheets></workbook>
        """
        let relationships = """
        <Relationships>\
        <Relationship Id="rId1" Type="urn:worksheet" Target="worksheets/sheet1.xml"/>\
        <Relationship Id="rId2" Type="urn:worksheet" Target="/xl/worksheets/sheet2.xml"/>\
        </Relationships>
        """
        let sharedStrings = """
        <sst><si><t>Item</t></si>\
        <si><r><t>Cost</t></r><r><rPr><b/></rPr><t xml:space="preserve"> (EUR)</t></r></si>\
        <si><t>Rent</t></si><si><t>Remember the deposit</t></si></sst>
        """
        // The custom format escapes its spaces, as Excel writes them.
        let styles = """
        <styleSheet><numFmts count="1"><numFmt numFmtId="164" formatCode="d\\ mmm\\ yyyy h:mm"/></numFmts>\
        <cellXfs count="3"><xf numFmtId="0"/><xf numFmtId="14" applyNumberFormat="1"/><xf numFmtId="164"/></cellXfs></styleSheet>
        """
        let budget = """
        <worksheet><sheetData>\
        <row r="1"><c r="A1" t="s"><v>0</v></c><c r="C1" t="s"><v>1</v></c></row>\
        <row r="2"><c r="A2" t="s"><v>2</v></c><c r="B2" s="1"><v>45292</v></c><c r="C2"><v>1200.5</v></c></row>\
        <row r="3"><c r="A3" t="inlineStr"><is><t>Total</t></is></c><c r="B3"/>\
        <c r="C3"><f>SUM(C2)</f><v>0.30000000000000004</v></c><c r="D3" t="b"><v>1</v></c></row>\
        <row r="4"><c r="B4" s="2"><v>45292.75</v></c></row>\
        <row r="5"/>\
        </sheetData></worksheet>
        """
        let notes = #"<worksheet><sheetData><row r="1"><c r="A1" t="s"><v>3</v></c></row></sheetData></worksheet>"#
        let url = try archive(named: "budget.xlsx", [
            "xl/workbook.xml": workbook,
            "xl/_rels/workbook.xml.rels": relationships,
            "xl/sharedStrings.xml": sharedStrings,
            "xl/styles.xml": styles,
            "xl/worksheets/sheet1.xml": notes,
            "xl/worksheets/sheet2.xml": budget,
            "docProps/app.xml": "<Properties>Not content</Properties>",
        ])

        let text = try XCTUnwrap(DocumentImporter.extractText(from: url))
        XCTAssertEqual(text, """
        ## Sheet: Budget & Plan
        Item |  | Cost (EUR)
        Rent | 2024-01-01 | 1200.5
        Total |  | 0.3 | TRUE
         | 2024-01-01 18:00

        ## Sheet: Notes
        Remember the deposit
        """)
    }

    func testOpenDocumentSpreadsheetKeepsRowsAndSkipsPadding() throws {
        let content = """
        <office:document-content><office:body><office:spreadsheet>\
        <table:table table:name="Q1"><table:table-column table:number-columns-repeated="1024"/>\
        <table:table-header-rows><table:table-row>\
        <table:table-cell office:value-type="string"><text:p>Month</text:p></table:table-cell>\
        <table:table-cell office:value-type="string"><text:p>R&amp;D sales</text:p></table:table-cell>\
        </table:table-row></table:table-header-rows>\
        <table:table-row>\
        <table:table-cell office:value-type="date" office:date-value="2024-03-01">\
        <office:annotation><text:p>Check this</text:p></office:annotation><text:p>March 2024</text:p></table:table-cell>\
        <table:table-cell table:number-columns-repeated="2"/>\
        <table:table-cell office:value-type="float" office:value="12"><text:p>12</text:p></table:table-cell>\
        <table:table-cell table:number-columns-repeated="1020"/>\
        </table:table-row>\
        <table:table-row table:number-rows-repeated="1048574"><table:table-cell table:number-columns-repeated="1024"/></table:table-row>\
        </table:table></office:spreadsheet></office:body></office:document-content>
        """
        let url = try archive(named: "sales.ods", ["content.xml": content, "styles.xml": "<x>Not content</x>"])

        let text = try XCTUnwrap(DocumentImporter.extractText(from: url))
        XCTAssertEqual(text, """
        ## Sheet: Q1
        Month | R&D sales
        March 2024 |  |  | 12
        """)
    }

    func testCSVBecomesATableNamedAfterTheFile() throws {
        let url = workDir.appendingPathComponent("expenses.csv")
        try "Item;Cost\nRent;\"1.200,50\"\n".write(to: url, atomically: true, encoding: .utf8)
        XCTAssertEqual(DocumentImporter.extractText(from: url), "## Table: expenses\nItem | Cost\nRent | 1.200,50")
    }

    func testASavedWebPageKeepsItsArticleInItsOwnCharset() throws {
        let url = workDir.appendingPathComponent("Saved Page.html")
        var data = Data(#"<html><head><meta http-equiv="Content-Type" content="text/html; charset=iso-8859-1"><title>T</title></head><body><nav>Home | About</nav><article><H2>Cr"#.utf8)
        data.append(0xE8) // è in Latin-1
        data += Data("me br&ucirc;l&eacute;e</H2><P>Torch the sugar.</P></article><footer>© 2026</footer></body></html>".utf8)
        try data.write(to: url)
        XCTAssertEqual(DocumentImporter.extractText(from: url), "Crème brûlée\nTorch the sugar.")
    }

    func testNamedEntitiesAreDecodedOnceAndUnknownOnesKept() {
        XCTAssertEqual(
            DocumentImporter.decodingNamedEntities("na&iuml;ve &Uuml;ber &euro;5 &amp;eacute; &madeup; &eacute"),
            "naïve Über €5 &amp;eacute; &madeup; &eacute"
        )
    }

    func testMarkupLosesCommentsAndDecodesEveryEntity() {
        let html = "<p>Don&#8217;t write &amp;lt; or stop&hellip;</p><!-- a > b --><p>&#x41;&nbsp;B</p>"
        XCTAssertEqual(
            DocumentImporter.strippingMarkup(html, paragraphBreaks: ["</p>"]),
            "Don’t write &lt; or stop…\nA B"
        )
    }

    func testSubRipKeepsOnlyWhatIsSaid() throws {
        let url = workDir.appendingPathComponent("talk.srt")
        try """
        1\r
        00:00:01,000 --> 00:00:03,500\r
        <i>Hello</i> everyone,\r
        {\\an8}welcome back.\r
        \r
        2\r
        00:00:04,000 --> 00:00:06,000\r
        Today: 3 ideas\r
        """.write(to: url, atomically: true, encoding: .utf8)
        XCTAssertEqual(DocumentImporter.extractText(from: url), "Hello everyone,\nwelcome back.\nToday: 3 ideas")
    }

    func testWebVTTDropsHeaderNotesCueNamesAndRepeats() throws {
        let url = workDir.appendingPathComponent("meeting.vtt")
        try """
        WEBVTT
        Kind: captions
        Language: en

        NOTE This was recorded on Monday
        and spans two lines

        intro
        00:00.000 --> 00:02.000 align:start
        <v Ana>Budget first &amp; then hiring

        00:02.000 --> 00:04.000
        <v Ana>Budget first &amp; then hiring
        <c.yellow>NOTEBOOKS</c> are on the table
        """.write(to: url, atomically: true, encoding: .utf8)
        XCTAssertEqual(
            DocumentImporter.extractText(from: url),
            "Budget first & then hiring\nNOTEBOOKS are on the table"
        )
    }

    func testNotebookCellsComeOutInOrderWithCodeFenced() throws {
        let url = workDir.appendingPathComponent("analysis.ipynb")
        let notebook: [String: Any] = [
            "metadata": ["language_info": ["name": "julia"]],
            "cells": [
                ["cell_type": "markdown", "source": ["# Sales\n", "Quarterly numbers."]],
                ["cell_type": "code", "source": "total = sum(sales)\n", "outputs": [["text": "42"]]],
                ["cell_type": "code", "source": []],
                ["cell_type": "raw", "source": "plain note"]
            ]
        ]
        try JSONSerialization.data(withJSONObject: notebook).write(to: url)
        XCTAssertEqual(
            DocumentImporter.extractText(from: url),
            "# Sales\nQuarterly numbers.\n\n```julia\ntotal = sum(sales)\n```\n\nplain note"
        )
    }

    func testTheNewFormatsAreOfferedForImport() {
        for ext in ["pptx", "odt", "odp", "xlsx", "xlsm", "ods", "srt", "vtt", "ipynb", "rst", "tex", "xhtml", "cs", "lua"] {
            XCTAssertTrue(DocumentImporter.supportedExtensions.contains(ext), ext)
        }
    }
}

final class KnowledgeBaseFilterTests: XCTestCase {
    private func document(_ name: String, collection: String? = nil) -> KnowledgeDocument {
        KnowledgeDocument(id: UUID(), name: name, addedAt: Date(), chunkCount: 1, collection: collection)
    }

    func testEveryWordMatchesInAnyOrderIgnoringCaseAndAccents() {
        let report = document("Q3 Report.pdf", collection: "Finance")
        XCTAssertTrue(KnowledgeBaseView.document(report, matches: "report q3"))
        XCTAssertTrue(KnowledgeBaseView.document(report, matches: "finance q3"))
        XCTAssertFalse(KnowledgeBaseView.document(report, matches: "q4 report"))
        XCTAssertTrue(KnowledgeBaseView.document(document("Résumé.docx"), matches: "resume"))
        XCTAssertTrue(KnowledgeBaseView.document(report, matches: "  "))
    }
}

final class OversizedTextFileTests: XCTestCase {
    func testTextFileOverTheCapIsNotRead() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalMindTests-huge-\(UUID().uuidString).log")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("start".utf8).write(to: url)
        // Sparse: takes no real space on disk.
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(DocumentImporter.maxTextFileBytes) + 1)
        try handle.close()

        XCTAssertNil(DocumentImporter.readText(at: url))
        XCTAssertNil(DocumentImporter.extractText(from: url))
        XCTAssertTrue(DocumentImporter.isTooLargeToRead(url))
    }

    func testTextFileUnderTheCapIsRead() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalMindTests-small-\(UUID().uuidString).log")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("hello".utf8).write(to: url)
        XCTAssertEqual(DocumentImporter.readText(at: url), "hello")
        XCTAssertFalse(DocumentImporter.isTooLargeToRead(url))
    }

    func testCalendarsAndContactsAreReadFromFiles() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let event = folder.appendingPathComponent("Dentist.ics")
        try "BEGIN:VCALENDAR\nBEGIN:VEVENT\nDTSTART;VALUE=DATE:20270114\nSUMMARY:Dentist\nEND:VEVENT\nEND:VCALENDAR".write(to: event, atomically: true, encoding: .utf8)
        let person = folder.appendingPathComponent("Ana.vcf")
        try "BEGIN:VCARD\nFN:Ana\nTEL;TYPE=HOME:123\nEND:VCARD".write(to: person, atomically: true, encoding: .utf8)
        XCTAssertEqual(DocumentImporter.collectSupportedFiles(from: [folder]).count, 2)
        let read = try XCTUnwrap(DocumentImporter.extractText(from: event))
        XCTAssertTrue(read.hasPrefix("# Calendar:\n\n"), read)
        XCTAssertTrue(read.hasSuffix("\n\nThursday, 14 January 2027 (all day): Dentist"), read)
        XCTAssertEqual(DocumentImporter.extractText(from: person), "Ana\nPhone (home): 123")
    }

    /// The other encodings are in `TextEncodingGuessTests`.
    func testOldJapaneseAndRussianTextsAreReadInTheirEncoding() throws {
        let text = "すべての人間は、生まれながらにして自由であり、かつ、尊厳と権利とについて平等である。"
        XCTAssertEqual(DocumentImporter.decodeText(try XCTUnwrap(text.data(using: .japaneseEUC))), text)
        let russian = "Все люди рождаются свободными и равными в своем достоинстве и правах."
        let dos = try XCTUnwrap(DocumentImporter.encoding(named: "cp866"))
        XCTAssertEqual(DocumentImporter.decodeText(try XCTUnwrap(russian.data(using: dos))), russian)
    }
}
