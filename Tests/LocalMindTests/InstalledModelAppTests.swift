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
}
