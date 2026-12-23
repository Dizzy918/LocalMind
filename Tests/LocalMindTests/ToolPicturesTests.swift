//
//  ToolPicturesTests.swift
//  LocalMindTests
//

import AppKit
import XCTest
@testable import LocalMind

final class ToolPicturesTests: XCTestCase {
    private func block(_ json: String) throws -> MCPToolContent {
        try JSONDecoder().decode(MCPToolContent.self, from: Data(json.utf8))
    }

    private func picture() throws -> String {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        return try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).base64EncodedString()
    }

    func testAScreenshotIsKeptAndTheModelIsToldWhoSeesIt() async throws {
        let content = [
            try block(#"{"type":"text","text":"Took it."}"#),
            try block(#"{"type":"image","mimeType":"image/png","data":"\#(picture())"}"#)
        ]
        let seen = await ToolPictures.read(content, modelSees: true)
        XCTAssertEqual(seen.pictures.count, 1)
        XCTAssertEqual(ModelImage.mimeType(of: seen.pictures[0]), "image/jpeg")
        XCTAssertEqual(seen.text, "Took it.\n[Picture 1, which you and the user can both see]")

        let blind = await ToolPictures.read(content, modelSees: false)
        XCTAssertEqual(blind.pictures.count, 1, "the user sees it all the same")
        XCTAssertTrue(blind.text.contains("You can't"), blind.text)
    }

    /// Some servers send a chart as a file, not as an image.
    func testAPictureSentAsAFileIsShownToo() async throws {
        let file = try block(#"{"type":"resource","resource":{"uri":"file:///chart.png","mimeType":"image/png","blob":"\#(picture())"}}"#)
        let read = await ToolPictures.read([file], modelSees: true)
        XCTAssertEqual(read.pictures.count, 1)
        let other = try block(#"{"type":"resource","resource":{"uri":"file:///a.zip","mimeType":"application/zip","blob":"UEsDBA=="}}"#)
        let unread = await ToolPictures.read([other], modelSees: true)
        XCTAssertTrue(unread.pictures.isEmpty)
        XCTAssertTrue(unread.text.contains("a.zip"), unread.text)
    }

    func testADocumentSentAsAFileIsRead() async throws {
        func file(_ uri: String, _ type: String, _ data: Data) throws -> MCPToolContent {
            try block(#"{"type":"resource","resource":{"uri":"\#(uri)","mimeType":"\#(type)","blob":"\#(data.base64EncodedString())"}}"#)
        }
        let csv = await ToolPictures.read([try file("mail://1/My%20costs.csv", "application/octet-stream", Data("Train,40".utf8))], modelSees: false)
        XCTAssertTrue(csv.text.hasPrefix("[The text of My costs.csv]"), csv.text)
        XCTAssertTrue(csv.text.contains("40"), csv.text)

        let rtf = await ToolPictures.read([try file("drive://abc123", "application/rtf", Data(#"{\rtf1\ansi Hello from Kyoto}"#.utf8))], modelSees: false)
        XCTAssertTrue(rtf.text.contains("Hello from Kyoto"), rtf.text)

        let broken = await ToolPictures.read([try file("file:///a.pdf", "application/pdf", Data("no".utf8))], modelSees: false)
        XCTAssertTrue(broken.text.contains("isn't text"), broken.text)
    }

    @MainActor
    func testTimeTakenToAnswerAToolIsntTheToolsOwn() {
        let clock = ToolClock()
        XCTAssertNil(clock.seconds)
        clock.start()
        clock.leaveOut(since: Date(timeIntervalSinceNow: -60))
        XCTAssertEqual(clock.seconds ?? -1, 0, accuracy: 0.5)
    }

    func testWhatIsntAPictureIsSaidToHaveComeBack() async throws {
        let broken = await ToolPictures.read([try block(#"{"type":"image","data":"bm90IGEgcGljdHVyZQ=="}"#)], modelSees: true)
        XCTAssertTrue(broken.pictures.isEmpty)
        XCTAssertTrue(broken.text.contains("can't be read"), broken.text)
    }

    func testOnlyTheNewestPicturesStayWithTheModel() {
        func shot(_ count: Int) -> ChatMessage {
            var message = ChatMessage(role: .tool, content: "shot")
            message.images = (0..<count).map { Data([UInt8($0)]) }
            return message
        }
        var asked = ChatMessage(role: .user, content: "look")
        asked.images = [Data([9])]
        let kept = ToolPictures.keepingNewest([asked, shot(2), shot(1), shot(2)])
        XCTAssertEqual(kept.map(\.images.count), [1, 1, 1, 2])
        XCTAssertEqual(kept[1].images, [Data([1])], "the newer of the two")
    }

    func testAnExportHasTheScreenshotUnderTheAnswer() {
        var answer = ChatMessage(role: .assistant, content: "Here it is.")
        answer.toolRuns = [ToolRun(name: "shot", arguments: "{}", result: "ok", pictures: [Data([0xFF, 0xD8, 0xFF])])]
        let html = ConversationExport.htmlBody(messages: [answer])
        XCTAssertTrue(html.contains("data:image/jpeg;base64,/9j/"), html)
    }

    func testARunFromBeforePicturesIsStillRead() throws {
        let old = #"{"id":"5E8F7A1C-0000-4000-8000-000000000001","name":"a","arguments":"{}","result":"r","isError":false}"#
        XCTAssertNil(try JSONDecoder().decode(ToolRun.self, from: Data(old.utf8)).pictures)
    }
}
