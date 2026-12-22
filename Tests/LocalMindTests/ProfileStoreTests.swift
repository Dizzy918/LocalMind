//
//  ProfileStoreTests.swift
//  LocalMindTests
//
//  Creating, switching and deleting profiles, in a folder of the tests' own.
//

import XCTest
@testable import LocalMind

/// Filled by an observer that runs as the notification is posted.
private final class Departures: @unchecked Sendable {
    var ids: [UUID] = []
}

@MainActor
final class ProfileStoreTests: XCTestCase {

    private var folder: URL!
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalMindProfiles-\(UUID().uuidString)")
        suiteName = "LocalMindProfiles-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: folder)
        super.tearDown()
    }

    private func makeStore() -> ProfileStore {
        ProfileStore(directoryOverride: folder, defaults: defaults)
    }

    func testAProfileAndItsSignInSurviveARelaunch() {
        let store = makeStore()
        XCTAssertFalse(store.isSignedIn)
        let ana = store.createProfile(displayName: "Ana", email: "ana@example.com", method: .email)
        store.updateCurrentPersonalContext("I bake bread.")
        store.updateCurrentAvatarImageData(Data([1, 2, 3]))
        store.updateCurrentDisplayName("Ana B")

        let relaunched = makeStore()
        XCTAssertEqual(relaunched.currentProfile?.id, ana.id)
        XCTAssertEqual(relaunched.currentProfile?.displayName, "Ana B")
        XCTAssertEqual(relaunched.currentProfile?.personalContext, "I bake bread.")
        XCTAssertEqual(relaunched.currentProfile?.avatarImageData, Data([1, 2, 3]))
        XCTAssertEqual(relaunched.currentProfile?.initials, "A")
    }

    func testOnlyTheFirstProfileClaimsEarlierChats() {
        let store = makeStore()
        var claimed: [UUID] = []
        store.onFirstProfileCreated = { claimed.append($0) }
        let first = store.createProfile(displayName: "Ana", email: "", method: .guest)
        _ = store.createProfile(displayName: "Ben", email: "", method: .guest)
        XCTAssertEqual(claimed, [first.id])
    }

    func testProfilesWithoutAnEmailStayApart() {
        let store = makeStore()
        let ana = store.createProfile(displayName: "Ana", email: "", method: .email)
        let ben = store.createProfile(displayName: "Ben", email: "", method: .email)
        XCTAssertNotEqual(ana.id, ben.id)
        XCTAssertEqual(store.profiles.count, 2)
    }

    func testSigningInAgainFindsTheSameProfile() {
        let store = makeStore()
        let ana = store.createProfile(displayName: "Ana", email: "ana@example.com", method: .email)
        let apple = store.createProfile(displayName: "Ana", email: "", method: .apple, appleUserID: "001")
        XCTAssertEqual(store.createProfile(displayName: "Ana", email: "ANA@example.com", method: .email).id, ana.id)
        XCTAssertEqual(store.currentProfileID, ana.id)
        // Apple gives the name and email only the first time.
        XCTAssertEqual(store.createProfile(displayName: "Apple User", email: "", method: .apple, appleUserID: "001").id, apple.id)
        XCTAssertEqual(store.currentProfile?.displayName, "Ana")
        // Guests are always new.
        XCTAssertNotEqual(store.createProfile(displayName: "Guest", email: "", method: .guest).id,
                          store.createProfile(displayName: "Guest 2", email: "", method: .guest).id)
        XCTAssertEqual(store.profiles.count, 4)
    }

    func testSwitchingAndSigningOutSayWhoLeft() {
        let store = makeStore()
        let ana = store.createProfile(displayName: "Ana", email: "", method: .guest)
        let ben = store.createProfile(displayName: "Ben", email: "", method: .guest)
        let left = Departures()
        let observer = NotificationCenter.default.addObserver(forName: .profileSignedOut, object: nil, queue: nil) { note in
            if let id = note.object as? UUID { left.ids.append(id) }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        store.selectProfile(ben.id) // already signed in: nobody leaves
        store.selectProfile(ana.id)
        store.signOut()
        XCTAssertEqual(left.ids, [ben.id, ana.id])
        XCTAssertFalse(makeStore().isSignedIn)
    }

    func testDeletingTheSignedInProfileSignsOut() {
        let store = makeStore()
        let ana = store.createProfile(displayName: "Ana", email: "", method: .guest)
        let ben = store.createProfile(displayName: "Ben", email: "", method: .guest)
        store.deleteProfile(ana.id)
        XCTAssertEqual(store.currentProfileID, ben.id, "someone else's profile going changes nothing")
        store.deleteProfile(ben.id)
        XCTAssertNil(store.currentProfile)
        XCTAssertTrue(makeStore().profiles.isEmpty)
    }
}
