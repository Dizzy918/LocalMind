import XCTest
@testable import LocalMind

final class StrayWordsTests: XCTestCase {
    /// As a model really wrote them.
    static let slides = """
    # Книгата, която събуди народ
    Паисий Хилендарски и неговото дело

    ## Зараждането на книгата
    - През 1762 г. Паисий Хилендарски завършва своята история
    - Тя е само 83 страници, но призовава българите да помнят
    Notes: Malkărka kniga, no goлямата smisăl — 83 stranici, koito obema na edin cel narod.

    ## Съдбата на оригинала
    - Оригиналът е изнесен от манастира през 1985 г.
    - Printed издание излиза чак през 1844 г. в Будапеща
    Notes: Голям смисъл неAlways изисква обем, а тази книга го показва най-добре.
    """

    func testLinesThatSlippedAreFound() {
        let lines = Self.slides.components(separatedBy: "\n")
        XCTAssertEqual(StrayWords.lines(in: Self.slides, source: "").map { lines[$0].prefix(9) }, ["Notes: Ma", "- Printed", "Notes: Го"])
    }

    func testWhatBelongsThereIsLeft() {
        let text = """
        - През XIX век ЕС (EU) още не съществува, а НАТО също
        - Филмът излиза на DVD, а после и в Netflix за всички зрители
        - Останалото е написано изцяло на български език и с кирилица
        """
        XCTAssertEqual(StrayWords.lines(in: text, source: "Netflix купи филма"), [])
        XCTAssertEqual(StrayWords.lines(in: "The whole text is in English, with a слово in the middle of it all.", source: ""), [])
        XCTAssertEqual(StrayWords.lines(in: "- Python има list и dict като типове\n- Цикълът for минава през range\n- Функцията print показва резултата", source: ""), [], "the subject is full of them")
    }

    func testOnlyBetterLinesAreTaken() {
        let numbers = StrayWords.lines(in: Self.slides, source: "")
        XCTAssertEqual(numbers.count, 3)
        let answer = "\(numbers[0] + 1)| Малка книга, но с голям смисъл — 83 страници, които обемат цял народ.\n\(numbers[1] + 1)| Printed edition\n99| Нещо друго"
        let fixed = StrayWords.corrected(Self.slides, numbers, with: answer)
        XCTAssertTrue(fixed.contains("Notes: Малка книга, но"), fixed)
        XCTAssertTrue(fixed.contains("- Printed издание"), "that wasn't Bulgarian either")
        XCTAssertFalse(fixed.contains("Нещо друго"))
    }
}
