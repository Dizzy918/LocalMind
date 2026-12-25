import XCTest
@testable import LocalMind

final class DocumentComparisonTests: XCTestCase {
    func testWhatWasAddedRemovedAndReworded() {
        let changes = DocumentComparison(
            earlier: "The rent is 800 euros a month. Pets are allowed.\nThe lease runs for a year.",
            later: "The rent is 900 euros a month.\nThe lease runs for a year. The tenant pays for repairs."
        )
        XCTAssertEqual(changes.paragraphs.count, 2)
        XCTAssertEqual(changes.changes.map(\.kind), [.reworded, .removed, .added])
        XCTAssertEqual(changes.changes[0].pieces, [
            .init(kind: .same, text: "The rent is "), .init(kind: .removed, text: "800 "),
            .init(kind: .added, text: "900 "), .init(kind: .same, text: "euros a month.")
        ])
        XCTAssertTrue(changes.list.hasPrefix("CHANGED FROM: The rent is 800 euros a month.\nTO: The rent is 900 euros a month."))
        XCTAssertTrue(changes.list.contains("REMOVED: Pets are allowed."))
    }

    /// The same words on pages of another width, with other quotes.
    func testLinesBrokenElsewhereAreTheSame() {
        let words = "The tenant shall keep the flat in good order. Any “damage” is to be reported to the owner within ten days of its being noticed, in writing or by email. The owner has it repaired. Keys that are lost are replaced at the tenant's cost, and the lock with them where the owner asks for it."
        func wrapped(_ width: Int) -> String {
            var lines = [""]
            for word in words.split(separator: " ") {
                if lines.last!.count + word.count > width { lines.append("") }
                lines[lines.count - 1] += (lines.last!.isEmpty ? "" : " ") + word
            }
            return lines.joined(separator: "\n")
        }
        let changes = DocumentComparison(earlier: wrapped(60) + "\n\nPage 1 of 2", later: wrapped(74).replacingOccurrences(of: "“damage”", with: "\"damage\"") + "\n1/3")
        XCTAssertEqual(changes.changes, [])
        XCTAssertEqual(changes.paragraphs.count, 1)
    }

    /// A table's figures can each have a line of their own, as page numbers do.
    func testAFigureOnALineOfItsOwnIsCompared() {
        func changes(_ earlier: String, _ later: String) -> [String] {
            DocumentComparison(earlier: earlier, later: later).changes.map { $0.earlier + ">" + $0.later }
        }
        XCTAssertEqual(changes("Rent\n500\nDeposit\n900", "Rent\n650\nDeposit\n900"), ["500>", ">650"])
        XCTAssertEqual(changes("First.\n1\nSecond.\n2\nThird.\n3", "First.\nSecond.\n1\nThird."), [])
    }

    func testListsAndTablesKeepTheirLines() {
        XCTAssertEqual(DocumentComparison.paragraphs(of: "- one\n- two\n\n| a | b |\n| c | d |").count, 4)
        XCTAssertEqual(DocumentComparison.sentences(of: "See Art. 5 of the law. It holds, e.g. here. Done"), ["See Art. 5 of the law.", "It holds, e.g. here.", "Done"])
    }

    func testNothingInCommon() {
        let changes = DocumentComparison(earlier: "Apples are red.", later: "Boats sail far away today.")
        XCTAssertEqual(changes.changes.map(\.kind), [.removed, .added])
        XCTAssertEqual(DocumentComparison(earlier: "", later: "").paragraphs, [])
        XCTAssertEqual(DocumentComparison(earlier: "", later: "One.").changes.map(\.kind), [.added])
    }

    /// Both versions can be read back from the comparison, whatever changed.
    func testBothVersionsAreWhole() {
        var seed: UInt64 = 7
        func random(_ limit: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int(seed >> 33) % limit
        }
        for _ in 0..<60 {
            let old = (0..<(1 + random(40))).map { _ in "Word\(random(9)) is \(random(5)) of them, and so on." }
            var new = old
            for _ in 0..<random(12) where !new.isEmpty {
                let place = random(new.count)
                switch random(3) {
                case 0: new.remove(at: place)
                case 1: new.insert("Another \(random(9)) here.", at: place)
                default: new[place] = "Word\(random(9)) was \(random(5)) of them, and so on."
                }
            }
            let sentences = DocumentComparison(earlier: old.joined(separator: "\n"), later: new.joined(separator: "\n")).paragraphs.flatMap(\.sentences)
            XCTAssertEqual(sentences.map(\.earlier).filter { !$0.isEmpty }, old)
            XCTAssertEqual(sentences.map(\.later).filter { !$0.isEmpty }, new)
        }
    }

    func testABookIsComparedQuickly() {
        let old = (0..<20_000).map { "Sentence number \($0) says \($0 % 7) things." }
        var new = old
        for place in stride(from: 100, to: 19_000, by: 900) { new[place] = "Something else entirely \(place)." }
        let start = Date()
        XCTAssertEqual(DocumentComparison(earlier: old.joined(separator: "\n"), later: new.joined(separator: "\n")).changes.count, 42)
        XCTAssertLessThan(Date().timeIntervalSince(start), 20)
    }

    func testWhatMovedIsntAddedAndRemoved() {
        let pets = "Pets are allowed in the flat.", rent = "The rent is 800 euros a month.", keys = "Lost keys are replaced by the tenant."
        let changes = DocumentComparison(earlier: [pets, rent, keys].joined(separator: "\n"), later: [rent, keys, pets].joined(separator: "\n"))
        XCTAssertEqual(changes.changes.map(\.kind), [.removed, .added])
        XCTAssertTrue(changes.changes.allSatisfy(\.isMoved))
        XCTAssertEqual(changes.list, "MOVED, WORDS UNCHANGED: \(pets)")
        XCTAssertFalse(DocumentComparison(earlier: "Yes.\n\(rent)", later: "\(rent)\nYes.").changes.contains(where: \.isMoved))
    }

    func testClausesNumberedAnewAreOneLine() {
        let changes = DocumentComparison(
            earlier: "1. The rent is 800 euros.\n2. Pets are allowed in the flat.\n3. The lease runs for a year.",
            later: "1. The rent is 800 euros.\n2. The owner has a key.\n3. Pets are allowed in the flat.\n4. The lease runs for a year."
        )
        XCTAssertEqual(changes.changes.filter(\.isRenumbered).count, 2)
        XCTAssertEqual(changes.list, "ADDED: 2. The owner has a key.\n\nONLY RENUMBERED: 2. is now 3., 3. is now 4.")
        // An amount isn't a clause's number.
        XCTAssertFalse(DocumentComparison(earlier: "It costs 5 euros a day.", later: "It costs 6 euros a day.").changes[0].isRenumbered)
    }

    func testNamesOnEveryPageAreLeftOut() {
        let words = (1...120).map { "Clause \($0) binds the tenant and the owner of the flat alike." }
        func pages(_ size: Int) -> String {
            stride(from: 0, to: words.count, by: size).enumerated().map { page, start in
                "Lease of 12 May\n" + words[start..<min(start + size, words.count)].joined(separator: "\n") + "\nHome Ltd., page \(page + 1) of 9"
            }.joined(separator: DocumentPages.mark)
        }
        XCTAssertEqual(DocumentComparison(earlier: pages(20), later: pages(15)).changes, [])
        // What pages end with isn't left out for being worded alike.
        XCTAssertTrue(DocumentComparison.withoutRunningHeads(pages(20)).contains("Clause 40 "))
        // Three slides that start alike keep their words.
        let short = "Costs\nRent" + DocumentPages.mark + "Costs\nFood" + DocumentPages.mark + "Costs\nHeat"
        XCTAssertEqual(DocumentComparison.withoutRunningHeads(short), short)
    }
}
