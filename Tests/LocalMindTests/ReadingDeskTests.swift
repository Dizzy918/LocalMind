import XCTest
@testable import LocalMind

@MainActor
final class ReadingDeskTests: XCTestCase {
    private var folder = URL(fileURLWithPath: "/")

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("ReadingDesk-\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func added(_ wanted: [ReadingDesk.Wanted], to store: DataStore) async throws -> ReadingDesk {
        let desk = ReadingDesk()
        desk.wanted = wanted
        desk.addWanted(to: store)
        for _ in 0..<500 where desk.isAdding { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(desk.isAdding)
        return desk
    }

    func testOneThatCantBeReadIsStillSaidOnceTheOthersAreIn() async throws {
        let store = DataStore(baseDirectoryOverride: folder)
        let desk = try await added([
            .text(title: "Blank", text: " \n", source: nil),
            .text(title: "Garden", text: "Roses.", source: nil),
            .text(title: "Bees", text: "Honey.", source: nil),
        ], to: store)
        XCTAssertEqual(store.readingBooks.map(\.title), ["Garden", "Bees"])
        XCTAssertEqual(desk.book?.title, "Bees")
        XCTAssertTrue(desk.failure?.contains("Blank") == true)
    }

    func testOpeningTheOpenBookLeavesItAlone() async throws {
        let store = DataStore(baseDirectoryOverride: folder)
        let desk = try await added([.text(title: "Garden", text: "Roses.", source: nil)], to: store)
        let book = try XCTUnwrap(desk.book)
        let jump = desk.jump?.id
        desk.open(book, in: store)
        XCTAssertNotNil(jump)
        XCTAssertEqual(desk.jump?.id, jump)
        desk.close(in: store)
        desk.open(book, in: store)
        XCTAssertEqual(desk.book?.id, book.id)
        XCTAssertNotEqual(desk.jump?.id, jump)
    }

    func testAPageAddedAgainShowsWhatItSaysNow() async throws {
        let store = DataStore(baseDirectoryOverride: folder)
        let first = try await added([.text(title: "Garden", text: "Roses.\nTulips.", source: "https://a.b/c")], to: store)
        let again = try await added([.text(title: "Garden", text: "Lilies.\nRoses.\nTulips.", source: "https://a.b/c")], to: store)
        XCTAssertEqual(store.readingBooks.count, 1)
        XCTAssertEqual(again.book?.id, first.book?.id)
        XCTAssertTrue(again.book.flatMap(store.readingText(of:))?.contains("Lilies.") == true)
    }

    func testThePlaceIsKeptOnQuitting() async throws {
        let store = DataStore(baseDirectoryOverride: folder)
        let desk = try await added([.text(title: "Garden", text: "Roses.\nTulips.", source: nil)], to: store)
        desk.moved(first: 7, last: 15, in: store)
        XCTAssertEqual(store.readingBooks.first?.place, 0, "a second later")
        desk.save(in: store)
        XCTAssertEqual(store.readingBooks.first?.place, 7)
        XCTAssertEqual(store.readingBooks.first?.reached, 15)
    }
}
