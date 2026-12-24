import XCTest
@testable import LocalMind

/// The suite runs inside the app, on the Mac of someone who uses it.
@MainActor
final class AppFolderTests: XCTestCase {
    func testTheAppsOwnStoresAreAwayFromTheRealOnes() {
        let real = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support").path
        XCTAssertFalse(AppFolder.support.path.hasPrefix(real))
        XCTAssertFalse(Backup.applicationSupport.path.hasPrefix(real))
        XCTAssertTrue(AppFolder.keychain("a").hasSuffix(".tests"))
    }

    func testStartingWithoutTheChatsLeavesWhatWasUnsentInThem() {
        let key = DataStore.draftKey(for: UUID())
        UserDefaults.standard.set("half a sentence", forKey: key)
        defer { UserDefaults.standard.removeObject(forKey: key) }
        _ = DataStore()
        XCTAssertEqual(UserDefaults.standard.string(forKey: key), "half a sentence")
    }
}
