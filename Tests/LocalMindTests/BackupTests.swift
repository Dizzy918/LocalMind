//
//  BackupTests.swift
//  LocalMindTests
//

import XCTest
@testable import LocalMind

@MainActor
final class BackupTests: XCTestCase {
    private var root: URL!
    private var suites: [String] = []

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("BackupTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        for suite in suites { UserDefaults.standard.removePersistentDomain(forName: suite) }
    }

    /// A Mac with one chat, and settings of its own.
    private func mac(_ name: String, chat title: String) throws -> (support: URL, defaults: UserDefaults, domain: String) {
        let support = root.appendingPathComponent(name)
        let domain = "LocalMindTests-\(UUID().uuidString)"
        suites.append(domain)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        let store = DataStore(baseDirectoryOverride: support.appendingPathComponent("LocalMind"), defaults: defaults)
        store.saveConversation(Conversation(title: title, messages: [ChatMessage(role: .user, content: "Hi")]))
        DataStore.waitForPendingSaves()
        defaults.set(title, forKey: "defaultSystemPrompt")
        defaults.set("frame of \(name)", forKey: "mainWindowFrame")
        return (support, defaults, domain)
    }

    private func titles(in support: URL) -> [String] {
        DataStore.loadConversations(in: support.appendingPathComponent("LocalMind/conversations")).map(\.title)
    }

    func testABackupMovesEverythingToAnotherMac() throws {
        let old = try mac("old", chat: "Old chat"), new = try mac("new", chat: "New chat")
        old.defaults.set(["client_secret": "s"], forKey: "mcpOAuthClient.linear")
        new.defaults.set("only here", forKey: "openAIServerURL")
        let zip = root.appendingPathComponent("backup.zip")
        // Over one already there, as the save panel allows.
        try Data("earlier".utf8).write(to: zip)
        try Backup.write(to: zip, from: old.support, settings: Backup.settings(in: old.defaults, domain: old.domain))

        let opened = try Backup.open(zip, in: new.support)
        XCTAssertEqual(opened.info.chats, 1)
        XCTAssertEqual(titles(in: new.support), ["New chat"], "nothing changes before it's agreed to")
        try Backup.agree(to: opened, in: new.support)

        let bin = root.appendingPathComponent("bin")
        try Backup.restorePending(in: new.support, defaults: new.defaults, domain: new.domain) {
            try? FileManager.default.moveItem(at: $0, to: bin)
        }
        XCTAssertEqual(titles(in: new.support), ["Old chat"])
        XCTAssertEqual(new.defaults.string(forKey: "defaultSystemPrompt"), "Old chat")
        XCTAssertNil(new.defaults.string(forKey: "openAIServerURL"))
        XCTAssertEqual(new.defaults.string(forKey: "mainWindowFrame"), "frame of new")
        XCTAssertNil(new.defaults.object(forKey: "mcpOAuthClient.linear"), "sign-ins stay where they are")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: new.support.path), ["LocalMind"])

        // What it replaced is a backup too.
        try Backup.agree(to: Backup.open(bin, in: new.support), in: new.support)
        try Backup.restorePending(in: new.support, defaults: new.defaults, domain: new.domain) {
            try? FileManager.default.removeItem(at: $0)
        }
        XCTAssertEqual(titles(in: new.support), ["New chat"])
        XCTAssertEqual(new.defaults.string(forKey: "openAIServerURL"), "only here")
    }

    /// Cut short after the old data was set aside, or after the new was in.
    func testARestoreCutShortIsFinished() throws {
        for dataIsIn in [false, true] {
            let old = try mac("old-\(dataIsIn)", chat: "Old chat"), new = try mac("new-\(dataIsIn)", chat: "New chat")
            let zip = root.appendingPathComponent("\(dataIsIn).zip")
            try Backup.write(to: zip, from: old.support, settings: Backup.settings(in: old.defaults, domain: old.domain))
            try Backup.agree(to: Backup.open(zip, in: new.support), in: new.support)
            let files = FileManager.default, live = new.support.appendingPathComponent("LocalMind")
            let aside = new.support.appendingPathComponent("LocalMind before restoring")
            try files.createDirectory(at: aside, withIntermediateDirectories: true)
            try files.moveItem(at: live, to: aside.appendingPathComponent("Data"))
            if dataIsIn { try files.moveItem(at: new.support.appendingPathComponent("LocalMind Restore/Data"), to: live) }

            var binned: [String] = []
            try Backup.restorePending(in: new.support, defaults: new.defaults, domain: new.domain) {
                binned.append($0.lastPathComponent)
            }
            XCTAssertEqual(titles(in: new.support), ["Old chat"])
            XCTAssertEqual(new.defaults.string(forKey: "defaultSystemPrompt"), "Old chat")
            XCTAssertEqual(binned, ["LocalMind before restoring"])
        }
    }

    func testOtherFilesAreRefusedAndLeaveNothingBehind() throws {
        let here = try mac("here", chat: "Chat")
        let text = root.appendingPathComponent("notes.zip")
        try Data("not a zip".utf8).write(to: text)
        XCTAssertThrowsError(try Backup.open(text, in: here.support)) {
            XCTAssertEqual($0.localizedDescription, Backup.Failure.notABackup.localizedDescription)
        }
        XCTAssertThrowsError(try Backup.open(root, in: here.support))

        let newer = root.appendingPathComponent("newer")
        try FileManager.default.createDirectory(at: newer.appendingPathComponent("Data"), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: [:] as [String: Any], format: .xml, options: 0)
            .write(to: newer.appendingPathComponent("Settings.plist"))
        try JSONEncoder().encode(Backup.Info(format: Backup.format + 1, date: Date(), chats: 0))
            .write(to: newer.appendingPathComponent(Backup.infoName))
        XCTAssertThrowsError(try Backup.open(newer, in: here.support)) {
            XCTAssertEqual($0.localizedDescription, Backup.Failure.tooNew.localizedDescription)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: here.support.path), ["LocalMind"])
        // Nothing agreed to, nothing done.
        try Backup.restorePending(in: here.support, defaults: here.defaults, domain: here.domain)
        XCTAssertEqual(titles(in: here.support), ["Chat"])
    }

    func testBackupsAreMadeByThemselvesAndTheOldestGo() async throws {
        let here = try mac("here", chat: "Chat")
        let folder = root.appendingPathComponent("Backups")
        let auto = AutoBackup(defaults: here.defaults, support: here.support, domain: here.domain)
        let start = Date(timeIntervalSince1970: 1_780_000_000)
        await auto.backUpIfDue(now: start)
        XCTAssertNil(auto.lastDate, "off until a folder is chosen")

        auto.use(folder.path)
        await auto.backUpIfDue(now: start)
        XCTAssertNotNil(auto.problem, "a folder that isn't there isn't made")
        XCTAssertNil(auto.lastDate)

        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let byHand = folder.appendingPathComponent(Backup.fileName(on: start))
        try Data("by hand".utf8).write(to: byHand)
        for day in 0..<7 { await auto.backUpIfDue(now: start.addingTimeInterval(Double(day) * 86_400)) }
        XCTAssertNil(auto.problem)
        let made = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        XCTAssertEqual(made.count, AutoBackup.kept + 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: byHand.path))
        XCTAssertFalse(made.contains(AutoBackup.fileName(on: start)))

        let latest = folder.appendingPathComponent(AutoBackup.fileName(on: start.addingTimeInterval(6 * 86_400)))
        let opened = try Backup.open(latest, in: here.support)
        XCTAssertEqual(opened.info.chats, 1)
        Backup.discard(opened)
        XCTAssertEqual(AutoBackup(defaults: here.defaults, support: here.support, domain: here.domain).folder, folder.path)
    }

    func testWhenABackupIsDue() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Sofia")!
        let last = calendar.date(from: DateComponents(year: 2026, month: 3, day: 14, hour: 21))!
        func due(_ days: Int, after hours: Double) -> Bool {
            AutoBackup.isDue(last: last, everyDays: days, now: last.addingTimeInterval(hours * 3600), calendar: calendar)
        }
        XCTAssertFalse(due(1, after: 2))
        XCTAssertTrue(due(1, after: 11))
        XCTAssertFalse(due(7, after: 6 * 24))
        XCTAssertTrue(due(7, after: 7 * 24))
        XCTAssertTrue(AutoBackup.isDue(last: nil, everyDays: 7, now: last))
        XCTAssertTrue(due(7, after: -5), "a clock set back doesn't stop them")
    }

    func testImportingABackupSaysWhereItGoes() throws {
        let here = try mac("here", chat: "Chat")
        let zip = root.appendingPathComponent("backup.zip")
        try Backup.write(to: zip, from: here.support, settings: [:])
        XCTAssertEqual(ChatHistoryImport.read([zip]).failure, ChatHistoryImport.isABackup)
    }
}
