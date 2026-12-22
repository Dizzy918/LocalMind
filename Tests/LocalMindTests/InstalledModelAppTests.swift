//
//  InstalledModelAppTests.swift
//  LocalMindTests
//

import XCTest
@testable import LocalMind

final class InstalledModelAppTests: XCTestCase {

    func testAppsAreFoundByIdOrByNameInAFolder() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let studio = folder.appendingPathComponent("LM Studio.app", isDirectory: true)
        try FileManager.default.createDirectory(at: studio, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        XCTAssertEqual(InstalledModelApp.find(withBundleID: { _ in nil }, in: [folder]).map(\.name), ["LM Studio"])

        let elsewhere = URL(fileURLWithPath: "/Volumes/Tools/Ollama.app")
        let both = InstalledModelApp.find(withBundleID: { $0 == "com.electron.ollama" ? elsewhere : nil }, in: [folder])
        XCTAssertEqual(both.map(\.name), ["Ollama", "LM Studio"])
        XCTAssertEqual(both.first?.url, elsewhere)

        XCTAssertTrue(InstalledModelApp.find(withBundleID: { _ in nil }, in: []).isEmpty)
    }

    /// Opening LM Studio leaves its server off; its own command turns it on.
    func testLMStudiosServerIsStartedWithItsCommand() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let bin = home.appendingPathComponent(".lmstudio/bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let studio = InstalledModelApp(name: "LM Studio", url: home)
        XCTAssertNil(studio.serverTool(home: home))

        let tool = bin.appendingPathComponent("lms")
        try Data("#!/bin/sh\n".utf8).write(to: tool)
        XCTAssertNil(studio.serverTool(home: home), "not something that can run")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        XCTAssertEqual(studio.serverTool(home: home)?.path, tool.path)
        XCTAssertNil(InstalledModelApp(name: "Ollama", url: home).serverTool(home: home))
    }
}
