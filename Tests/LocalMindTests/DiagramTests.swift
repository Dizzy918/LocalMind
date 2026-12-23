//
//  DiagramTests.swift
//  LocalMindTests
//

import XCTest
@testable import LocalMind

final class DiagramTextTests: XCTestCase {
    func testWhichBlocksAreDiagrams() {
        XCTAssertTrue(DiagramText.isDiagram("graph TD\nA --> B", language: "mermaid"))
        XCTAssertTrue(DiagramText.isDiagram("pie\n\"A\" : 1", language: "Mermaid"))
        XCTAssertTrue(DiagramText.isDiagram("flowchart LR\nA --> B", language: ""))
        XCTAssertTrue(DiagramText.isDiagram("\nsequenceDiagram\nA->>B: Hi", language: ""))
        XCTAssertFalse(DiagramText.isDiagram(" \n", language: "mermaid"))
        XCTAssertFalse(DiagramText.isDiagram("graph theory is fun", language: ""))
        XCTAssertFalse(DiagramText.isDiagram("graph TD\nA --> B", language: "python"))
    }

    func testSlipsInFlowchartsArePutRight() {
        func repaired(_ line: String) -> String? {
            DiagramText.repaired("graph TD\n" + line).map { String($0.dropFirst("graph TD\n".count)) }
        }
        XCTAssertEqual(repaired("A[User (browser)] --> B[API (nginx)]"), "A[\"User (browser)\"] --> B[\"API (nginx)\"]")
        XCTAssertEqual(repaired("B{Is x (or y) set?} -->|Yes (often)| C"), "B{\"Is x (or y) set?\"} -->|\"Yes (often)\"| C")
        XCTAssertEqual(repaired("A(Cache (Redis)) --> B[list[0]]"), "A(\"Cache (Redis)\") --> B[\"list[0]\"]")
        XCTAssertEqual(repaired("A[Say \"hi\"] --> B[]"), "A[\"Say #quot;hi#quot;\"] --> B[\" \"]")
        XCTAssertEqual(repaired("A[Client] -> B[Server]"), "A[Client] --> B[Server]")
        XCTAssertEqual(repaired("A[Client] → B"), "A[Client] --> B")
        XCTAssertEqual(repaired("A --> B: goes on"), "A -->|\"goes on\"| B")
        XCTAssertEqual(repaired("A --> B # a note"), "A --> B")
        XCTAssertEqual(repaired("// a note\nA --> B"), "A --> B")
        XCTAssertEqual(repaired("A --> end"), "A --> End")
        XCTAssertEqual(repaired("A --> end[Done]"), "A --> End[Done]")
        XCTAssertEqual(repaired("subgraph Servers (EU)\nA --> B\nend"), "subgraph \"Servers (EU)\"\nA --> B\nend")
        // Shapes of their own, and what is right already.
        XCTAssertNil(repaired("A[(Database)] --> B((Circle)) --> C([Stadium]) --> D{{Six}} --> E[[Box]] --> F[/Slanted/]"))
        XCTAssertNil(repaired("A[\"User (browser)\"] -.-> B[Plain] ==> C <--> D"))
        XCTAssertNil(repaired("subgraph one\nA --> B\n  end\nstyle A fill:#f9f"))
    }

    func testSlipsInOtherDiagramsArePutRight() {
        XCTAssertEqual(DiagramText.repaired("pie title Pets\nDogs : 45%\n\"Cats\" : 55"), "pie title Pets\n\"Dogs\" : 45\n\"Cats\" : 55")
        XCTAssertEqual(DiagramText.repaired("sequenceDiagram\nA->>B: do x; then y"), "sequenceDiagram\nA->>B: do x#59; then y")
        XCTAssertEqual(DiagramText.repaired("mermaid\nerDiagram\nA ||--o{ B : has"), "erDiagram\nA ||--o{ B : has")
        XCTAssertNil(DiagramText.repaired("sequenceDiagram\nA->>B: call(x)"))
        XCTAssertNil(DiagramText.repaired("classDiagram\nA <|-- B"))
    }

    func testAnExportHasThePictureInPlaceOfTheCode() throws {
        let text = "Look:\n\n```mermaid\ngraph TD\nA --> B\n```\n\nand\n\n~~~swift\nlet a = 1\n~~~\n\nDone"
        XCTAssertEqual(DiagramText.diagrams(in: text), ["graph TD\nA --> B"])
        // 100 dots wide, 144 of them to an inch.
        var png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13])
        png += Data("IHDR".utf8) + Data([0, 0, 0, 100, 0, 0, 0, 50, 8, 6, 0, 0, 0, 1, 2, 3, 4, 0, 0, 0, 9])
        png += Data("pHYs".utf8) + Data([0, 0, 0x16, 0x25, 0, 0, 0x16, 0x25, 1, 1, 2, 3, 4])
        XCTAssertEqual(DiagramText.dotsPerPoint(png: png), 2, accuracy: 0.01)
        XCTAssertEqual(DiagramText.dotsPerPoint(png: Data("no picture".utf8)), 1)

        let replaced = DiagramText.replacing(["graph TD\nA --> B": png], in: text)
        XCTAssertFalse(replaced.contains("mermaid"))
        let html = MarkdownHTML.html(from: replaced)
        XCTAssertTrue(html.contains("<img src=\"data:image/png;base64,"), html)
        XCTAssertTrue(html.contains("alt=\"Diagram\" width=\"50\""), html)
        XCTAssertTrue(html.contains("Done"))
        XCTAssertEqual(DiagramText.replacing([:], in: "a\n```js\nx\n```\nb"), "a\n```js\nx\n```\nb")
    }
}

@MainActor
final class DiagramRendererTests: XCTestCase {
    func testDrawsADiagramAndKeepsIt() async throws {
        let code = "graph TD\nA[User (browser)] --> B[Server]"
        XCTAssertNil(DiagramRenderer.shared.drawn(code, dark: false))
        let drawn = await DiagramRenderer.shared.diagram(of: code, dark: false)
        let diagram = try XCTUnwrap(drawn)
        XCTAssertGreaterThan(diagram.image.size.width, 80)
        XCTAssertGreaterThan(diagram.image.size.height, 100)
        XCTAssertNotNil(DiagramRenderer.shared.drawn(code, dark: false))

        XCTAssertEqual(DiagramText.dotsPerPoint(png: diagram.png), 2, accuracy: 0.1)

        // Something is on it, and it's sharp.
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: diagram.png))
        XCTAssertGreaterThanOrEqual(CGFloat(bitmap.pixelsWide), diagram.image.size.width * 1.9)
        var shades: Set<Int> = []
        for x in stride(from: 0, to: bitmap.pixelsWide, by: 4) {
            for y in stride(from: 0, to: bitmap.pixelsHigh, by: 4) {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                shades.insert(Int(color.brightnessComponent * 20))
            }
        }
        XCTAssertGreaterThan(shades.count, 2, "a blank picture has one shade")
    }

    func testWhatIsNoDiagramIsLeftAsCodeAndTheNextIsDrawn() async {
        let nonsense = await DiagramRenderer.shared.diagram(of: "graph TD\nA[[[ -->", dark: false)
        XCTAssertNil(nonsense)
        async let light = DiagramRenderer.shared.diagram(of: "sequenceDiagram\nA->>B: Hi", dark: false)
        async let dark = DiagramRenderer.shared.diagram(of: "sequenceDiagram\nA->>B: Hi", dark: true)
        let both = await (light, dark)
        XCTAssertNotNil(both.0)
        XCTAssertNotNil(both.1)
        XCTAssertNotEqual(both.0?.png, both.1?.png)
    }
}
