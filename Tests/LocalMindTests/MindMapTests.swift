import XCTest
#if canImport(FoundationXML)
import FoundationXML
#endif
@testable import LocalMind

final class MindMapTests: XCTestCase {
    private let reply = """
    Here is the mind map:

    # Bees
    - **What they make**
      - Honey
        - Two million flowers a jar
      - Wax
    - How they talk:
      - The [waggle dance](https://example.com)
    """

    func testAReplyIsReadAsBranches() throws {
        let root = try XCTUnwrap(MindMapWriting.read(reply, title: "bees please"))
        XCTAssertEqual(root.id, 0)
        XCTAssertEqual(root.text, "Bees")
        XCTAssertEqual(root.children.map(\.text), ["What they make", "How they talk"])
        XCTAssertEqual(root.children[0].children.map(\.text), ["Honey", "Wax"])
        XCTAssertEqual(root.children[0].children[0].children.map(\.text), ["Two million flowers a jar"])
        XCTAssertEqual(root.children[1].children.map(\.text), ["The waggle dance"])
        XCTAssertEqual(root.count, 6)
    }

    func testOtherWaysModelsWriteOne() throws {
        let numbered = "1. Work\n   - Pay\n   - Hours\n2. Rest\n\t- Sleep\n\nLet me know if you want more!"
        let root = try XCTUnwrap(MindMapWriting.read(numbered, title: "Life"))
        XCTAssertEqual(root.text, "Life")
        XCTAssertEqual(root.children.map(\.text), ["Work", "Rest"])
        XCTAssertEqual(root.children.map(\.children.count), [2, 1])

        let headings = "# Tides\n## Causes\n- The moon\n## Kinds\n- Spring\n- Neap"
        let tides = try XCTUnwrap(MindMapWriting.read(headings, title: "x"))
        XCTAssertEqual(tides.children.map(\.text), ["Causes", "Kinds"])
        XCTAssertEqual(tides.children[1].children.map(\.text), ["Spring", "Neap"])

        let bold = "**Causes**\n- The moon\n\n**Kinds**\n- Spring"
        XCTAssertEqual(MindMapWriting.read(bold, title: "Tides")?.children.map(\.text), ["Causes", "Kinds"])
        XCTAssertNil(MindMapWriting.read("I can't do that.", title: "x"))
    }

    func testWhatsWrittenKeepsItsPlaceAsMoreComes() throws {
        let part = String(reply.prefix(while: { $0 != "W" })) + "What they make**\n  - Honey"
        let early = try XCTUnwrap(MindMapWriting.read(part, title: "bees"))
        let whole = try XCTUnwrap(MindMapWriting.read(reply, title: "bees"))
        XCTAssertEqual(early.children[0].id, whole.children[0].id)
        XCTAssertEqual(early.children[0].children[0].id, whole.children[0].children[0].id)
    }

    func testAThoughtIsMovedWithAllThatHangsFromIt() throws {
        var map = MindMap(root: try XCTUnwrap(MindMapWriting.read(reply, title: "")))
        let make = map.root.children[0].id, talk = map.root.children[1].id
        let honey = map.root.children[0].children[0].id, flowers = map.root.children[0].children[0].children[0].id
        XCTAssertFalse(map.move(honey, under: flowers), "not from what hangs from it")
        XCTAssertFalse(map.move(honey, under: make), "it's there already")
        XCTAssertFalse(map.move(0, under: make), "the subject stays in the middle")
        XCTAssertTrue(map.move(honey, under: talk))
        XCTAssertEqual(map.root.children[1].children.map(\.text), ["The waggle dance", "Honey"])
        XCTAssertEqual(map.root.find(honey)?.children.map(\.id), [flowers])
        XCTAssertTrue(map.move(honey, by: -1))
        XCTAssertFalse(map.move(honey, by: -1), "it's the first")
        let new = try XCTUnwrap(map.add(MindMap.Node(id: 0, text: "Pollen"), beside: honey))
        XCTAssertEqual(map.root.children[1].children.map(\.text), ["Honey", "Pollen", "The waggle dance"])
        XCTAssertEqual(map.root.find(new)?.text, "Pollen")
        XCTAssertNil(map.add(MindMap.Node(id: 0, text: "x"), beside: 0))
        XCTAssertEqual(map.root.count, 7)
    }

    func testOtherAppsCanOpenIt() throws {
        let map = MindMap(root: MindMap.Node(id: 0, text: "Q&A <\"x\">", children: [MindMap.Node(id: 1, text: "One", children: [MindMap.Node(id: 2, text: "Two")])]))
        XCTAssertTrue(map.opml.contains("<outline text=\"Q&amp;A &lt;&quot;x&quot;&gt;\">"))
        XCTAssertTrue(map.opml.contains("<outline text=\"Two\"/>\n      </outline>\n    </outline>"))
        XCTAssertEqual(XMLParser(data: Data(map.opml.utf8)).parse(), true)
    }

    func testAMapIsAddedToAndCutBack() throws {
        var map = MindMap(root: try XCTUnwrap(MindMapWriting.read(reply, title: "")))
        let wax = map.root.children[0].children[1].id
        map.root.change(wax) { $0.isFolded = true }
        let first = try XCTUnwrap(map.add(MindMapWriting.entries(in: "- Candles\n- Polish"), under: wax))
        XCTAssertEqual(map.root.find(first)?.text, "Candles")
        XCTAssertEqual(map.root.find(wax)?.isFolded, false)
        var ids: [Int] = []
        func collect(_ node: MindMap.Node) { ids.append(node.id); node.children.forEach(collect) }
        collect(map.root)
        XCTAssertEqual(Set(ids).count, ids.count)
        XCTAssertEqual(map.question(about: first), "Explain “Candles” to me. It’s part of “Bees”, under “What they make” and “Wax”.")
        XCTAssertTrue(map.outline.contains("- What they make\n  - Honey\n    - Two million flowers a jar\n  - Wax\n    - Candles"))
        XCTAssertEqual(MindMapWriting.read(map.outline, title: "")?.count, map.root.count)
        map.root.remove(wax)
        XCTAssertNil(map.root.find(first))
        XCTAssertTrue(try XCTUnwrap(MindMapWriting.deeper(0, in: map)).contains("more points"))
    }

    func testNothingLiesOverAnything() throws {
        let words = (1...6).map { "- Branch \($0)\n" + (1...4).map { "  - Point \($0)\n    - Detail\n    - Another\n" }.joined() }.joined()
        var root = try XCTUnwrap(MindMapWriting.read(words, title: "All"))
        let measure: (String, Int) -> CGSize = { text, depth in CGSize(width: CGFloat(text.count * 7 + 20), height: depth == 0 ? 50 : 26) }
        let layout = MindMapLayout(root, measure: measure)
        XCTAssertEqual(layout.places.count, root.count + 1)
        XCTAssertEqual(layout.lines.count, root.count)
        for (index, place) in layout.places.enumerated() {
            XCTAssertTrue(CGRect(origin: .zero, size: layout.size).contains(place.frame))
            for other in layout.places[(index + 1)...] { XCTAssertFalse(place.frame.intersects(other.frame), "\(place.text) \(other.text)") }
        }
        XCTAssertEqual(layout.places.filter { $0.depth == 1 && $0.isLeft }.count, 3)
        XCTAssertEqual(Set(layout.places.filter { $0.depth == 1 }.map(\.branch)), Set(0..<6))

        // Folding one leaves the others on their sides.
        root.children[0].isFolded = true
        let folded = MindMapLayout(root, measure: measure)
        XCTAssertEqual(folded.places.filter { $0.depth == 1 && $0.isLeft }.count, 3)
        XCTAssertEqual(folded.places.first { $0.id == root.children[0].id }?.hidden, 12)
        XCTAssertEqual(folded.places.count, layout.places.count - 12)
        let first = root.children[0].id, second = root.children[1].id
        XCTAssertEqual(folded.next(from: first, .down), second)
        XCTAssertEqual(folded.next(from: second, .up), first)
        XCTAssertEqual(folded.next(from: 0, .right), second)
        XCTAssertEqual(folded.next(from: second, .left), 0)
        XCTAssertNil(folded.next(from: first, .right))
        XCTAssertNotNil(folded.next(from: 0, .left))
        XCTAssertTrue(MindMapWriting.folded(root).children[1].children.allSatisfy(\.isFolded))
    }

    func testBranchesInOtherShapes() throws {
        func shown(_ node: MindMap.Node) -> String { node.text + (node.children.isEmpty ? "" : "(\(node.children.map(shown).joined(separator: " ")))") }
        for reply in [
            "1. **Work**\n- a\n- b\n2. **Home**\n- c",
            "- **Work**\n- a\n- b\n- **Home**\n- c",
            "Bees\n├── Work\n│   ├── a\n│   └── b\n└── Home\n    └── c",
            "```mermaid\nmindmap\n  root((Bees))\n    Work\n      a\n      b\n    Home\n      c\n```",
            "# Bees\n- Main branch: Work\n  - Point: a\n  - Point: b\n- Main branch: Home\n  - Point: c"
        ] { XCTAssertEqual(shown(try XCTUnwrap(MindMapWriting.read(reply, title: "Bees"))), "Bees(Work(a b) Home(c))", reply) }
    }

    func testWhatsThereAlreadyIsntHungAgain() throws {
        let map = MindMap(root: try XCTUnwrap(MindMapWriting.read(reply, title: "")))
        let found = MindMapWriting.entries(in: "- honey\n  - In June\n- Candles\n- **Wax**\n- Candles")
        XCTAssertEqual(MindMapWriting.new(found, for: map).map(\.text), ["In June", "Candles"])
    }
}
