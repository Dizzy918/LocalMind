//
//  DocumentFormatTests.swift
//  LocalMindTests
//
//  Text comes out of zip-based office documents, in reading order.
//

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

    func testTheNewFormatsAreOfferedForImport() {
        for ext in ["pptx", "odt", "odp"] {
            XCTAssertTrue(DocumentImporter.supportedExtensions.contains(ext), ext)
        }
    }
}
