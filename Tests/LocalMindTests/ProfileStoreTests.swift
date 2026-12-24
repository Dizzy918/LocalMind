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

    func testWhatAMessageAsksToHaveRemembered() {
        XCTAssertEqual(RememberedFact.asked(in: "Remember that I'm vegetarian. What should I cook tonight?"), "I'm vegetarian.")
        XCTAssertEqual(RememberedFact.asked(in: "please remember my sister is called Ana"), "My sister is called Ana")
        XCTAssertEqual(RememberedFact.asked(in: "Can you please remember: I live in Sofia. I have two cats."),
                       "I live in Sofia. I have two cats.")
        XCTAssertEqual(RememberedFact.asked(in: "Don’t forget that I work nights"), "I work nights")
        XCTAssertEqual(RememberedFact.asked(in: "Запомни, че пия кафе без захар."), "Пия кафе без захар.")
        XCTAssertEqual(RememberedFact.asked(in: "Моля, не забравяй, че живея в София."), "Живея в София.")
        XCTAssertEqual(RememberedFact.asked(in: "Запомни, что я живу в Риге."), "Я живу в Риге.")
        XCTAssertEqual(RememberedFact.asked(in: "Pamiętaj, że jestem weganką."), "Jestem weganką.")
        XCTAssertEqual(RememberedFact.asked(in: "N’oublie pas que je suis végétarien."), "Je suis végétarien.")
        for other in ["Do you remember that film?", "Remember that film with the boat?", "Remember to buy milk",
                      "Remember when we met?", "I remember my first day", "What does remember mean", "Remember", ""] {
            XCTAssertNil(RememberedFact.asked(in: other), other)
        }
        XCTAssertNil(RememberedFact.asked(in: "Remember that " + String(repeating: "long ", count: 100)))
        XCTAssertEqual(RememberedFact.whole("i use\nmetric units"), "I use metric units")
    }

    func testAFactIsRememberedOnceAndForgotten() {
        let store = makeStore()
        store.remember("nobody is signed in")
        store.createProfile(displayName: "Ana", email: "", method: .guest)
        store.updateCurrentPersonalContext("I bake bread.\n\nI live in Sofia.\n")
        store.remember("I'm vegetarian.")
        store.remember("I'm vegetarian.")
        XCTAssertEqual(store.currentProfile?.personalContext, "I bake bread.\n\nI live in Sofia.\nI'm vegetarian.")
        XCTAssertTrue(store.remembers("i'm vegetarian."))
        store.forget("I live in Sofia.")
        XCTAssertEqual(store.currentProfile?.personalContext, "I bake bread.\n\nI'm vegetarian.")
        XCTAssertFalse(store.remembers("I live in Sofia."))
    }

    func testPersonalContextIsGivenAsTheUsersWords() {
        let date = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(ProfileStore.background(personalContext: " \n", on: date), ProfileStore.todayLine(for: date))
        XCTAssertEqual(ProfileStore.background(personalContext: "I'm a nurse.\n", on: date),
                       "About the person you're talking with, in their own words:\nI'm a nurse.\n\n" + ProfileStore.todayLine(for: date))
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
