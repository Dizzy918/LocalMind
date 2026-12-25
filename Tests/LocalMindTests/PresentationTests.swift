import XCTest
@testable import LocalMind

final class PresentationTests: XCTestCase {
    func testAReplyBecomesSlides() {
        let (title, slides) = SlideWriting.read("""
        <think>Three slides.</think>
        Here is your presentation:

        # **Bees**
        Why they matter

        ## They feed us
        - A third of our **food** needs them
        * Apples, almonds, coffee
        Notes: Start with breakfast.
        Ask who had coffee.

        ---
        ## What to do
        1. Plant flowers
        2) Skip the sprays
        **Speaker notes:** End here.
        """)
        XCTAssertEqual(title, "Bees")
        XCTAssertEqual(slides.map(\.title), ["Bees", "They feed us", "What to do"])
        XCTAssertEqual(slides[0].points, ["Why they matter"])
        XCTAssertEqual(slides[1].points, ["A third of our food needs them", "Apples, almonds, coffee"])
        XCTAssertEqual(slides[1].notes, "Start with breakfast. Ask who had coffee.")
        XCTAssertEqual(slides[2].points, ["Plant flowers", "Skip the sprays"])
        XCTAssertEqual(slides[2].notes, "End here.")
    }

    func testNumberedSlidesLoseTheirNumbers() {
        let slides = SlideWriting.read("**Slide 1: Bees**\n- Small\n\n### Slide 2 – Honey\n- Sweet\n\nSlide 3: The end").slides
        XCTAssertEqual(slides.map(\.title), ["Bees", "Honey", "The end"])
        XCTAssertEqual(slides[1].points, ["Sweet"])
    }

    func testPlainTextIsNotSlides() {
        XCTAssertTrue(SlideWriting.read("I can't do that.").slides.isEmpty)
        XCTAssertTrue(SlideWriting.read("").slides.isEmpty)
    }

    func testMoreTextIsSetSmaller() {
        let short = Presentation.pointSize(for: ["One", "Two"])
        let long = Presentation.pointSize(for: Array(repeating: String(repeating: "word ", count: 30), count: 7))
        XCTAssertEqual(short, 28)
        XCTAssertLessThan(long, 20)
        XCTAssertGreaterThanOrEqual(long, 12)
    }

    func testLayouts() {
        let deck = Presentation(title: "T", slides: [Slide(title: "T", points: ["Sub"]), Slide(title: "A", points: ["1"]), Slide(title: "Only this")])
        XCTAssertEqual(deck.layout(at: 0), .opening)
        XCTAssertEqual(deck.layout(at: 1), .points)
        XCTAssertEqual(deck.layout(at: 2), .statement)
        XCTAssertEqual(deck.layout(at: 9), .points)
    }

    func testThePowerPointHoldsTheWords() throws {
        let deck = Presentation(title: "R&D <2026>", slides: [
            Slide(title: "R&D <2026>", points: ["Пчели и мед"]),
            Slide(title: "Costs", points: ["Rent & heat", "Wages\u{1}"], notes: "Say \"hello\"."),
            Slide(title: "Only this")
        ], look: .ocean)
        let text = String(decoding: PowerPointDocument.data(for: deck), as: UTF8.self)
        for part in ["ppt/slides/slide3.xml", "R&amp;D &lt;2026&gt;", "Пчели и мед", "Rent &amp; heat", "<a:t>Wages</a:t>", "Say &quot;hello&quot;.", "0B3954"] {
            XCTAssertTrue(text.contains(part), part)
        }
        XCTAssertFalse(text.contains("slide4.xml"))
        if let path = ProcessInfo.processInfo.environment["PPTX_OUT"] {
            try PowerPointDocument.data(for: deck).write(to: URL(fileURLWithPath: path))
        }
    }

    func testSlidesInOtherShapes() {
        func shown(_ reply: String) -> [String] {
            SlideWriting.read(reply).slides.map { "\($0.title): \($0.points.joined(separator: ", "))" + ($0.notes.isEmpty ? "" : " / \($0.notes)") }
        }
        let expected = ["Bees: Why", "Work: a, b / Say it", "Home: c"]
        for reply in [
            "Slide 1\nTitle: Bees\nSubtitle: Why\n\nSlide 2\nTitle: Work\n- a\n- b\nNotes: Say it\n\nSlide 3\nTitle: Home\n- c",
            "# Bees\nWhy\n\n## Slide 1\n**Work**\n- a\n- b\n(Notes: Say it)\n## Slide 2\n**Home**\n- c",
            "# Title: Bees\nWhy\n## Work\n### Key points\n- a\n- b\n### Speaker notes\nSay it\n## Home\n- c",
            "# Bees\nWhy\n\n**Work**\n- a\n- b\n*Notes: Say it*\n\n**Home**\n- c",
            "# Bees\nWhy\n\n---\n\n## Work\n- *a*\n- b\n> Notes: Say it\n\n---\n\n## Home\n- c\n\n---\nLet me know if you'd like changes!"
        ] {
            XCTAssertEqual(shown(reply), expected, reply)
            XCTAssertEqual(SlideWriting.read(reply).title, "Bees", reply)
        }
    }

    func testOneSlideIsChanged() {
        let slide = Slide(title: "Work", points: ["They fly far", "They carry a lot"], notes: "Say it slowly.")
        let deck = Presentation(title: "Bees", slides: [Slide(title: "Bees"), slide])
        XCTAssertTrue(SlideWriting.prompt(.shorter, slide: slide, in: deck).contains("## Work\n- They fly far\n- They carry a lot\nNotes: Say it slowly."))

        let new = SlideWriting.changed(slide, .shorter, by: "Here it is:\n\n## Hard work\n- Far flights\nNotes: Say it.")
        XCTAssertEqual(new?.title, "Hard work")
        XCTAssertEqual(new?.points, ["Far flights"])
        XCTAssertEqual(new?.id, slide.id)

        // Only the notes were asked for.
        let noted = SlideWriting.changed(slide, .notes, by: "## Other\n- Else\nNotes: Tell of the garden.")
        XCTAssertEqual(noted?.title, "Work")
        XCTAssertEqual(noted?.points, slide.points)
        XCTAssertEqual(noted?.notes, "Tell of the garden.")
        XCTAssertEqual(SlideWriting.changed(slide, .notes, by: "Tell of the garden.\nAnd the hive.")?.notes, "Tell of the garden. And the hive.")
        XCTAssertEqual(SlideWriting.changed(slide, .notes, by: "Notes: Tell of it.")?.notes, "Tell of it.")

        XCTAssertNil(SlideWriting.changed(slide, .fuller, by: "I can't do that."))
        XCTAssertNil(SlideWriting.changed(slide, .notes, by: " "))
    }

    func testANewSlideIsWrittenFromItsTitle() {
        let new = Slide(title: "Wax", points: [""])
        let deck = Presentation(title: "Bees", slides: [Slide(title: "Honey", points: ["Sweet"]), new])
        XCTAssertTrue(SlideWriting.prompt(.write, slide: new, in: deck).contains("one of them, number 2:\n\n## Wax"))
        let reply = "## All about wax\n- Bees sweat it\n- It builds the comb\nNotes: Pass a candle round."
        let written = SlideWriting.changed(new, .write, by: reply)
        XCTAssertEqual(written?.title, "Wax", "the title is what it was to be about")
        XCTAssertEqual(written?.points, ["Bees sweat it", "It builds the comb"])
        XCTAssertEqual(written?.notes, "Pass a candle round.")
        XCTAssertEqual(SlideWriting.changed(Slide(title: "", points: [""]), .write, by: reply)?.title, "All about wax")
        XCTAssertNil(SlideWriting.changed(Slide(title: "Wax", points: []), .write, by: "## Wax"))
    }

    func testWhatWasWrittenBeforeItBrokeOffIsKept() {
        let reply = "# Bees\n\n## One\n- A\n\n## Two\n- B\n\n## Three\n- C and th"
        XCTAssertEqual(SlideWriting.whole(in: reply).slides.map(\.title).suffix(2), ["One", "Two"])
        XCTAssertTrue(SlideWriting.whole(in: "I'll").slides.isEmpty)
        let cards = StudyCards.whole(in: "Q: What do bees make?\nA: Honey\n\nQ: Who leads?\nA: The queen\n\nQ: What is wax for?\nA: Buil")
        XCTAssertEqual(cards.map(\.back), ["Honey", "The queen"])
    }
}
