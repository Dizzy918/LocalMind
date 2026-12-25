import XCTest
@testable import LocalMind

final class ReadingBookTests: XCTestCase {
    private let filler = String(repeating: "It was a long and quiet afternoon in the garden. ", count: 6).trimmingCharacters(in: .whitespaces)

    private func titles(_ raw: String, title: String = "Book") -> [String] {
        let book = BookText.tidied(raw)
        return BookText.chapters(of: book.text, headings: book.headings, title: title).map(\.title)
    }

    func testMarkedHeadingsMakeChapters() {
        let html = BookText.markingHeadings("<h1 class=\"a\">The Bees</h1><h2>One</h2>")
        XCTAssertEqual(html, "<h1 class=\"a\">@@h1@@ The Bees</h1><h2>@@h2@@ One</h2>")
        let raw = "@@h1@@ The Bees\nby Ana\n\n@@h2@@ One\n\(filler)\n@@h2@@\n@@h2@@ Two\n\(filler)"
        let book = BookText.tidied(raw)
        XCTAssertFalse(book.text.contains("@@"))
        for heading in book.headings {
            XCTAssertTrue(["The Bees", "One", "Two"].contains { (book.text as NSString).substring(from: heading.start).hasPrefix($0 + "\n") })
        }
        let chapters = BookText.chapters(of: book.text, headings: book.headings, title: "x")
        XCTAssertEqual(chapters.map(\.title), ["One", "Two"], "the name of the book goes with the first chapter")
        XCTAssertEqual(chapters.first?.range.location, 0)
        XCTAssertEqual(chapters.last?.end, (book.text as NSString).length)
        XCTAssertEqual(chapters[0].end, chapters[1].range.location)
    }

    func testPlainBooks() {
        let wrapped = """
        The Project Gutenberg eBook
        *** START OF THE PROJECT GUTENBERG EBOOK ***

        CHAPTER I.

        CHAPTER II.

        CHAPTER I.

        Alice was beginning to get very tired of sitting by her sister on the
        bank, and of having nothing to do: once or twice she had peeped into
        the book her sister was reading, but it had no pictures.

        Part of it was lost, she thought, and the rest of the afternoon went by
        slowly, so she got up and walked down to the river and sat there until
        it was dark.

        CHAPTER II.

        \(filler)

        *** END OF THE PROJECT GUTENBERG EBOOK ***
        licence
        """
        let book = BookText.tidied(wrapped)
        XCTAssertTrue(book.text.contains("her sister on the bank, and of having nothing"))
        XCTAssertFalse(book.text.contains("Gutenberg") || book.text.contains("licence"))
        XCTAssertEqual(titles(wrapped), ["CHAPTER I.", "CHAPTER II."])
        XCTAssertEqual(titles("Глава 1\n\(filler)\n\nГлава 2\n\(filler)"), ["Глава 1", "Глава 2"])
        XCTAssertEqual(titles(filler, title: "Garden"), ["Garden"])
        XCTAssertEqual(titles("# Trip\n\(filler)\n## Day 1\n\(filler)\n## Day 2\n\(filler)"), ["Trip", "Day 1", "Day 2"])
        XCTAssertEqual(titles(""), [])
    }

    func testLongChaptersComeInParts() {
        let raw = Array(repeating: filler, count: 500).joined(separator: "\n")
        let book = BookText.tidied(raw)
        let chapters = BookText.chapters(of: book.text, headings: book.headings, title: "Garden")
        XCTAssertGreaterThan(chapters.count, 1)
        XCTAssertEqual(chapters[1].title, "Garden (2)")
        XCTAssertEqual(chapters.reduce(0) { $0 + $1.range.length }, (book.text as NSString).length)
        XCTAssertTrue((book.text as NSString).substring(from: chapters[1].range.location).hasPrefix("It was"))
    }

    func testAHeadingOnTwoLinesIsOne() {
        let html = BookText.markingHeadings("<h2><a id=\"c\"></a><br/>CHAPTER I.<br/>Down the Hole</h2><p>One<br/>two</p>")
        XCTAssertEqual(html, "<h2>@@h2@@ <a id=\"c\"></a> CHAPTER I. Down the Hole</h2><p>One<br/>two</p>")
    }

    func testTheNextDayIsNoChapterInChinese() {
        let text = String(repeating: "花园里很安静。", count: 20)
        XCTAssertEqual(titles("第一章\n\n\(text)\n\n第二天他很早就回家了。\n\n\(text)\n\n第十二章 雨\n\n\(text)"), ["第一章", "第十二章 雨"])
    }

    func testMarkedHeadingsStayOutOfWrappedText() {
        let part = Array(repeating: "It was a long and quiet afternoon in the garden, and warm.", count: 5).joined(separator: "\n")
        XCTAssertEqual(titles("***START OF THE PROJECT\n\n# Trip\n\(part)\n## Day 1\n\(part)\n## Day 2\n\(part)\n***END OF THE PROJECT"), ["Trip", "Day 1", "Day 2"])
    }

    func testATextOnOneLine() {
        for text in [String(repeating: "word ", count: 40_000), String(repeating: "🐝", count: 70_000)] {
            let chapters = BookText.chapters(of: text, headings: [], title: "x")
            XCTAssertGreaterThan(chapters.count, 1)
            XCTAssertLessThanOrEqual(chapters.map(\.range.length).max() ?? 0, BookText.longest * 3 / 2)
            XCTAssertEqual(chapters.map { (text as NSString).substring(with: $0.range) }.joined(), text)
        }
        let bees = String(repeating: "The bees flew over the wall and back again. ", count: 200)
        let found = BookQuestion.excerpts(for: "Who forged the silver key?", in: bees + "The blacksmith Orlin forged a silver key. " + bees, limit: 6_000)
        XCTAssertTrue(found.contains("Orlin"))
        XCTAssertLessThan(found.count, 6_200)
    }

    func testASavedPageHasItsChapters() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Page-\(UUID().uuidString).html")
        defer { try? FileManager.default.removeItem(at: file) }
        let page = "<html><head><title>Trip</title></head><body><h2>Day 1</h2><p>\(filler)</p><h2>Day 2</h2><p>\(filler)</p></body></html>"
        try Data(page.utf8).write(to: file)
        let read = try XCTUnwrap(DocumentImporter.bookText(from: file))
        XCTAssertEqual(read.title, "Trip")
        XCTAssertEqual(titles(read.text), ["Day 1", "Day 2"])
    }

    func testAFictionBookHasItsChapters() throws {
        let book = """
        <?xml version="1.0"?><FictionBook><description><title-info><genre>prose</genre><author><first-name>Иван</first-name><last-name>Вазов</last-name></author>
        <book-title>Под игото</book-title></title-info><document-info><author><nickname>scan</nickname></author></document-info></description>
        <body><title><p>Иван Вазов</p><p>Под игото</p></title>
        <section><title><p>Част първа</p></title><section><title><p>I.</p><empty-line/><p>Гост</p></title><p>\(filler)</p>
        <poem><title><p>Песен</p></title><stanza><v>Ред</v></stanza></poem></section>
        <section><title><p>II. Бурята</p></title><p>\(filler)</p></section></section></body><binary id="a">AAAA</binary></FictionBook>
        """
        let read = try XCTUnwrap(DocumentImporter.fictionBook(book))
        XCTAssertEqual(read.title, "Под игото")
        XCTAssertEqual(read.author, "Иван Вазов")
        XCTAssertFalse(read.text.contains("AAAA"))
        XCTAssertFalse(read.text.contains("scan"))
        let tidied = BookText.tidied(read.text)
        let text = tidied.text as NSString
        let headings = tidied.headings.map { heading in
            "\(heading.level) " + text.substring(with: text.lineRange(for: NSRange(location: heading.start, length: 0))).trimmingCharacters(in: .newlines)
        }
        XCTAssertEqual(headings, ["1 Иван Вазов Под игото", "2 Част първа", "3 I. Гост", "3 II. Бурята"])
        XCTAssertTrue(tidied.text.contains("Песен"))
    }

    func testASavedWebArchiveHasItsChapters() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Page-\(UUID().uuidString).mhtml")
        defer { try? FileManager.default.removeItem(at: file) }
        let page = "<html><head><title>Trip</title></head><body><h2>Day 1</h2><p>\(filler)</p><h2>Day 2</h2><p>\(filler)</p></body></html>"
        let archive = "MIME-Version: 1.0\r\nContent-Type: multipart/related; boundary=\"b\"\r\n\r\n--b\r\nContent-Type: text/html; charset=utf-8\r\n\r\n\(page)\r\n--b--\r\n"
        try Data(archive.utf8).write(to: file)
        let read = try XCTUnwrap(DocumentImporter.bookText(from: file))
        XCTAssertEqual(read.title, "Trip")
        XCTAssertEqual(titles(read.text), ["Day 1", "Day 2"])
    }

    func testAPoemFromAPageKeepsItsLines() {
        let verse = Array(repeating: "Of all the bees that ever flew, the smallest flew to you.", count: 8).joined(separator: "\n")
        let book = BookText.tidied("@@h2@@ One\n\(verse)\n\n@@h2@@ Two\n\(verse)")
        XCTAssertEqual(book.text.split(separator: "\n").count, 18)
    }

    func testProgress() {
        var book = ReadingBook(title: "Garden", length: 1000, words: 23_000)
        XCTAssertEqual(book.minutesLeft, 100)
        XCTAssertEqual(ReadingBook.duration(100), "1 h 40 min")
        book.reached = 1000
        XCTAssertEqual(book.progress, 1)
        XCTAssertEqual(ReadingBook.duration(book.minutesLeft), "1 min")
        XCTAssertEqual(BookText.wordCount("Two words\nand 三个字"), 6)
        book.marks = [
            .init(kind: .asked, start: 9, length: 2, quote: "a bee\nflew", question: "Why?", answer: "To eat."),
            .init(kind: .highlight, start: 2, length: 2, quote: "It rained."),
        ]
        XCTAssertEqual(book.marksAsPage(), "# Garden\n\n> It rained.\n\n> a bee\n>\n> flew\n\n**Why?**\n\nTo eat.")
    }

    func testAChangedTextKeepsThePlaceAndTheMarks() {
        let days = (1...40).map { "Day \($0). We walked to village number \($0) and ate \($0 % 3 == 0 ? "bread" : "soup") there. The bees flew." }
        let old = days.joined(separator: "\n")
        let changed = ["A new first page, longer than most of the others in this book of days.", "And one more."]
            + days.filter { !$0.hasPrefix("Day 12.") }
        let new = changed.joined(separator: "\n")
        func place(_ words: String, in text: String) -> Int { (text as NSString).range(of: words).location }
        var book = ReadingBook(title: "Walk", length: old.utf16.count, words: 9)
        book.place = place("Day 20.", in: old)
        book.reached = place("Day 21.", in: old)
        // The same words on every day: the one that was marked is meant.
        let bees = place("The bees flew.\nDay 31.", in: old)
        book.marks = [
            .init(kind: .highlight, start: bees, length: 14, quote: "The bees flew."),
            .init(kind: .highlight, start: place("village number 12", in: old), length: 17, quote: "village number 12"),
        ]
        book.recaps = [0: "They set off.", place("Day 30.", in: old): "They were tired."]

        let updated = book.updated(from: old, to: new, words: 10, headings: [])
        XCTAssertEqual(updated.id, book.id)
        XCTAssertEqual(updated.length, new.utf16.count)
        XCTAssertEqual(updated.place, place("Day 20.", in: new))
        XCTAssertEqual(updated.reached, place("Day 21.", in: new))
        XCTAssertEqual(updated.marks[0].start, place("The bees flew.\nDay 31.", in: new))
        XCTAssertEqual(updated.marks[0].length, 14)
        XCTAssertEqual(updated.marks[1].length, 0, "its words are gone")
        XCTAssertEqual(updated.marks[1].quote, "village number 12")
        XCTAssertEqual(updated.recaps[place("Day 30.", in: new)], "They were tired.")

        let shorter = book.updated(from: old, to: "Gone.", words: 1, headings: [])
        XCTAssertLessThanOrEqual(shorter.place, 5)
        XCTAssertEqual(shorter.recaps, [:])
        XCTAssertEqual(book.updated(from: "", to: old, words: 9, headings: []).marks, book.marks)
    }

    func testExcerptsAreWhatTheQuestionIsAboutAndTheLastOfIt() {
        let text = (0..<200).map { $0 == 20 ? "The blacksmith Orlin forged a silver key for the miller. \(filler)" : "\($0). \(filler)" }.joined(separator: "\n")
        let found = BookQuestion.excerpts(for: "Who forged the silver key?", in: text, limit: 6_000)
        XCTAssertLessThan(found.count, 6_200)
        XCTAssertTrue(found.contains("Orlin"))
        XCTAssertTrue(found.hasSuffix(filler))
        XCTAssertEqual(BookQuestion.excerpts(for: "x", in: "short", limit: 100), "short")
        XCTAssertTrue(BookQuestion.ask("Who?", about: "T", excerpts: "e", passage: "", isSoFar: true).contains("don't tell me what happens later"))
        XCTAssertFalse(BookQuestion.ask("Who?", about: "T", excerpts: "e", passage: "", isSoFar: false).contains("happens later"))
    }
}
