//
//  ChatHistoryImportTests.swift
//  LocalMindTests
//

import XCTest
@testable import LocalMind

final class ChatHistoryImportTests: XCTestCase {

    private let chatGPT = #"""
    [{"title":"Trip to Rome","create_time":1700000000.5,"update_time":1700000900,"current_node":"a3",
      "conversation_id":"6555f2c0-1111-4222-8333-444455556666","default_model_slug":"auto","mapping":{
      "root":{"id":"root","message":null,"parent":null,"children":["s"]},
      "s":{"id":"s","message":{"id":"s","author":{"role":"system"},"content":{"content_type":"text","parts":[""]},"weight":0},"parent":"root","children":["u1"]},
      "u1":{"id":"u1","message":{"id":"u1","author":{"role":"user"},"create_time":1700000001,"content":{"content_type":"multimodal_text","parts":[{"content_type":"image_asset_pointer","asset_pointer":"file-service://file-1"},"What is this?"]},"metadata":{"attachments":[{"name":"photo.png"}]}},"parent":"s","children":["old","t1"]},
      "old":{"id":"old","message":{"id":"old","author":{"role":"assistant"},"content":{"content_type":"text","parts":["A discarded answer"]}},"parent":"u1","children":[]},
      "t1":{"id":"t1","message":{"id":"t1","author":{"role":"assistant"},"content":{"content_type":"thoughts","thoughts":[{"summary":"Looking","content":"It looks Roman."}]}},"parent":"u1","children":["c1"]},
      "c1":{"id":"c1","message":{"id":"c1","author":{"role":"assistant"},"recipient":"web","content":{"content_type":"code","text":"search(\"colosseum\")"}},"parent":"t1","children":["r1"]},
      "r1":{"id":"r1","message":{"id":"r1","author":{"role":"tool"},"content":{"content_type":"execution_output","text":"results"}},"parent":"c1","children":["a3"]},
      "a3":{"id":"a3","message":{"id":"a3","author":{"role":"assistant"},"recipient":"all","create_time":1700000005,"content":{"content_type":"text","parts":["The Colosseum \ue200cite\ue202turn0search0\ue201 in \ue200entity\ue202[\"city\",\"Rome\",\"Italy\"]\ue201."]},"metadata":{"model_slug":"gpt-4o"}},"parent":"r1","children":[]}}},
     {"title":"Empty","mapping":{}},
     7]
    """#

    private let claude = #"""
    [{"uuid":"0d9c7a52-7f9d-4a7e-9a37-0d5d0a1f0b01","name":"","created_at":"2026-08-25T07:02:28.200392Z","updated_at":"2026-08-25T07:05:00Z","chat_messages":[
      {"uuid":"m1","sender":"human","text":"Sum this up","content":[{"type":"text","text":"Sum this up"}],"created_at":"2026-08-25T07:02:29.5+00:00",
       "attachments":[{"file_name":"notes.txt","extracted_content":"Milk and eggs"}],"files":[{"file_name":"scan.jpg"}]},
      {"uuid":"m2","sender":"assistant","text":"x","content":[{"type":"thinking","thinking":"A shopping list."},{"type":"tool_use","name":"web","input":{}},{"type":"tool_result","content":[]},{"type":"text","text":"Buy milk and eggs."}],"created_at":"2026-08-25T07:02:40Z"},
      {"uuid":"m3","sender":"human","text":"Thanks","created_at":"2026-08-25T07:03:00Z"}]}]
    """#

    func testAChatGPTChatIsTheBranchOnScreen() throws {
        let result = try XCTUnwrap(ChatHistoryImport.chats(in: Data(chatGPT.utf8)))
        XCTAssertEqual(result.unreadable, 1)
        XCTAssertEqual(result.chats.count, 1, "one with nothing in it isn't brought along")
        let chat = result.chats[0]
        XCTAssertEqual(chat.title, "Trip to Rome")
        XCTAssertEqual(chat.id, UUID(uuidString: "6555f2c0-1111-4222-8333-444455556666"))
        XCTAssertEqual(chat.updatedAt.timeIntervalSince1970, 1_700_000_900)
        XCTAssertEqual(chat.messages.map(\.role), [.user, .assistant])
        XCTAssertEqual(chat.messages[0].content, "What is this?\n\n*[Not in the export: photo.png]*")
        XCTAssertEqual(chat.messages[1].content, "The Colosseum  in Rome.")
        XCTAssertEqual(chat.messages[1].reasoning, "It looks Roman.")
        XCTAssertEqual(chat.messages[1].modelUsed, "gpt-4o")
    }

    func testAClaudeChatKeepsItsFilesAndThinking() throws {
        let chat = try XCTUnwrap(ChatHistoryImport.chats(in: Data(claude.utf8))?.chats.first)
        XCTAssertEqual(chat.title, "Sum this up", "one without a name takes the first words")
        XCTAssertEqual(chat.createdAt.timeIntervalSince1970, 1_787_641_348.200392, accuracy: 0.001)
        XCTAssertEqual(chat.messages.map(\.role), [.user, .assistant, .user])
        let question = ComposerAttachment.split(chat.messages[0].content)
        XCTAssertEqual(question.attachments.map(\.name), ["notes.txt"])
        XCTAssertTrue(chat.messages[0].content.contains("Milk and eggs"))
        XCTAssertTrue(chat.messages[0].content.contains("scan.jpg"))
        XCTAssertEqual(chat.messages[1].content, "Buy milk and eggs.")
        XCTAssertEqual(chat.messages[1].reasoning, "A shopping list.")
        XCTAssertEqual(chat.messages[2].content, "Thanks")
    }

    /// Importing a newer export has to find the chats of the last one.
    func testIDsAreTheSameEveryTime() throws {
        func ids() throws -> [UUID] {
            try XCTUnwrap(ChatHistoryImport.chats(in: Data(claude.utf8))).chats.flatMap { [$0.id] + $0.messages.map(\.id) }
        }
        XCTAssertEqual(try ids(), try ids())
        XCTAssertEqual(Set(try ids()).count, 4)
    }

    func testOtherFilesAreNotTaken() throws {
        XCTAssertNil(ChatHistoryImport.chats(in: Data("nonsense".utf8)))
        XCTAssertNil(ChatHistoryImport.chats(in: Data(#"[{"name":"a project"}]"#.utf8)))
        XCTAssertNil(ChatHistoryImport.chats(in: try JSONEncoder().encode([Conversation(title: "Ours")])))
        XCTAssertTrue(ChatHistoryImport.holdsChats(fileName: "conversations-001.json"))
        XCTAssertFalse(ChatHistoryImport.holdsChats(fileName: "shared_conversations.json"))
        // A tree whose parents go round in a circle ends.
        let loop = #"{"mapping":{"a":{"parent":"b","children":["b"],"message":{"author":{"role":"user"},"content":{"parts":["Hi"]}}},"b":{"parent":"a","children":["a"]}},"current_node":"a"}"#
        XCTAssertEqual(ChatHistoryImport.chats(in: Data(loop.utf8))?.chats.first?.messages.map(\.content), ["Hi"])
    }

    func testMarkersThatEndNowhereKeepTheWords() {
        XCTAssertEqual(ChatHistoryImport.withoutMarkers("a \u{E200}b"), "a b")
        XCTAssertEqual(ChatHistoryImport.withoutMarkers("See \u{E200}url\u{E202}docs\u{E202}https://a.b\u{E201}【4†source】."), "See [docs](https://a.b).")
    }

    /// Picked as it comes: the zip, or the folder Safari makes of it.
    func testAZipAndAFolderAreBothRead() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("import-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let export = folder.appendingPathComponent("export/history")
        try FileManager.default.createDirectory(at: export, withIntermediateDirectories: true)
        try Data(chatGPT.utf8).write(to: export.appendingPathComponent("conversations-000.json"))
        try Data(claude.utf8).write(to: export.appendingPathComponent("conversations-001.json"))
        try Data("[]".utf8).write(to: export.appendingPathComponent("user.json"))

        let unpacked = ChatHistoryImport.read([folder.appendingPathComponent("export")])
        XCTAssertNil(unpacked.failure)
        XCTAssertEqual(Set(unpacked.chats.map(\.title)), ["Trip to Rome", "Sum this up"])

        #if os(macOS)
        let zip = folder.appendingPathComponent("export.zip")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.arguments = ["-qr", zip.path, "export"]
        process.currentDirectoryURL = folder
        try process.run()
        process.waitUntilExit()
        let zipped = ChatHistoryImport.read([zip])
        XCTAssertNil(zipped.failure)
        XCTAssertEqual(Set(zipped.chats.map(\.id)), Set(unpacked.chats.map(\.id)))
        #endif

        XCTAssertNotNil(ChatHistoryImport.read([export.appendingPathComponent("gone.json")]).failure)
        let ours = folder.appendingPathComponent("ours.json")
        try JSONEncoder().encode([Conversation(title: "Ours")]).write(to: ours)
        XCTAssertEqual(ChatHistoryImport.read([ours]).chats.map(\.title), ["Ours"])
    }
}
