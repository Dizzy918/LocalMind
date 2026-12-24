//
//  ProfileStore.swift
//  LocalMind
//
//  Manages user profiles on this Mac. Profiles are JSON files under
//  ~/Library/Application Support/LocalMind/profiles/, plus a UserDefaults
//  pointer for the active profile so it survives relaunch.
//
//  Each profile has its own Personal Context (the instructions injected into
//  every chat), its own conversations, projects and automations. Agents and
//  the knowledge base are shared by everyone on this Mac.
//

import Foundation
import os
import SwiftUI

@Observable
@MainActor
final class ProfileStore {
    private(set) var profiles: [UserProfile] = []
    private(set) var currentProfileID: UUID?

    /// Fires once, when the user creates their very first profile. The app
    /// wires this to DataStore.claimOrphanConversations so pre-existing
    /// chats get assigned to the first user instead of vanishing.
    var onFirstProfileCreated: ((UUID) -> Void)?

    private let fileManager = FileManager.default
    private let baseDirectory: URL
    private let activeProfileKey = "activeProfileID"

    private let defaults: UserDefaults

    /// Tests pass a folder and defaults of their own, away from the real
    /// profiles.
    init(directoryOverride: URL? = nil, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        baseDirectory = directoryOverride ?? appSupport
            .appendingPathComponent("LocalMind", isDirectory: true)
            .appendingPathComponent("profiles", isDirectory: true)
        try? fileManager.createDirectory(at: baseDirectory, withIntermediateDirectories: true)

        loadAll()

        if let raw = defaults.string(forKey: activeProfileKey),
           let id = UUID(uuidString: raw),
           profiles.contains(where: { $0.id == id }) {
            currentProfileID = id
        }
    }

    // MARK: - Computed

    var currentProfile: UserProfile? {
        guard let id = currentProfileID else { return nil }
        return profiles.first { $0.id == id }
    }

    var isSignedIn: Bool { currentProfile != nil }

    // MARK: - Persistence

    private func profileURL(for id: UUID) -> URL {
        baseDirectory.appendingPathComponent("\(id.uuidString).json")
    }

    private func loadAll() {
        guard let files = try? fileManager.contentsOfDirectory(at: baseDirectory, includingPropertiesForKeys: nil) else {
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var loaded: [UserProfile] = []
        for file in files where file.pathExtension == "json" {
            if let data = try? Data(contentsOf: file),
               let profile = try? decoder.decode(UserProfile.self, from: data) {
                loaded.append(profile)
            }
        }
        profiles = loaded.sorted { $0.createdAt < $1.createdAt }
    }

    private func save(_ profile: UserProfile) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try encoder.encode(profile).write(to: profileURL(for: profile.id), options: .atomic)
        } catch {
            Self.logger.error("Profile not saved: \(error.localizedDescription, privacy: .public)")
            SaveFailureReporter.report(error)
        }
    }

    nonisolated private static let logger = Logger(subsystem: "com.localmind.app", category: "Profiles")

    // MARK: - Mutations

    /// Creates a new profile, persists it, and sets it as active.
    @discardableResult
    func createProfile(displayName: String, email: String, method: SignInMethod, appleUserID: String? = nil) -> UserProfile {
        // If an Apple profile already exists for this Apple user ID, reuse it.
        if method == .apple, let appleID = appleUserID,
           let existing = profiles.first(where: { $0.appleUserID == appleID }) {
            selectProfile(existing.id)
            return existing
        }
        // For email/google, dedupe by email (case-insensitive) so re-signing in
        // returns the same profile instead of stacking duplicates. Guests skip
        // dedup — every "Continue as Guest" creates a fresh profile — and so
        // do profiles without an email, which aren't all the same person.
        if method != .apple && method != .guest, !email.isEmpty,
           let existing = profiles.first(where: { $0.email.caseInsensitiveCompare(email) == .orderedSame && $0.signInMethod == method }) {
            selectProfile(existing.id)
            return existing
        }

        let isFirstProfile = profiles.isEmpty
        let profile = UserProfile(
            displayName: displayName,
            email: email,
            signInMethod: method,
            appleUserID: appleUserID
        )
        profiles.append(profile)
        save(profile)
        selectProfile(profile.id)
        if isFirstProfile {
            onFirstProfileCreated?(profile.id)
        }
        return profile
    }

    func selectProfile(_ id: UUID) {
        let previous = currentProfileID
        currentProfileID = id
        defaults.set(id.uuidString, forKey: activeProfileKey)
        announceLeaving(previous)
    }

    func updateCurrentPersonalContext(_ text: String) {
        guard let id = currentProfileID,
              let idx = profiles.firstIndex(where: { $0.id == id }) else { return }
        profiles[idx].personalContext = text
        save(profiles[idx])
    }

    /// Whether every chat knows `fact`, through the Personal Context.
    func remembers(_ fact: String) -> Bool {
        RememberedFact.isIn(currentProfile?.personalContext ?? "", fact)
    }

    func remember(_ fact: String) {
        guard let profile = currentProfile else { return }
        updateCurrentPersonalContext(RememberedFact.adding(fact, to: profile.personalContext))
    }

    func forget(_ fact: String) {
        guard let profile = currentProfile else { return }
        updateCurrentPersonalContext(RememberedFact.removing(fact, from: profile.personalContext))
    }

    func updateCurrentDisplayName(_ name: String) {
        guard let id = currentProfileID,
              let idx = profiles.firstIndex(where: { $0.id == id }) else { return }
        profiles[idx].displayName = name
        save(profiles[idx])
    }

    /// Sets (or clears, via nil) the active profile's avatar image data.
    /// Persists immediately. The caller is responsible for resizing /
    /// compressing the image before passing it in — see
    /// `ProfileSettingsView.optimizeAvatar(_:)`.
    func updateCurrentAvatarImageData(_ data: Data?) {
        guard let id = currentProfileID,
              let idx = profiles.firstIndex(where: { $0.id == id }) else { return }
        profiles[idx].avatarImageData = data
        save(profiles[idx])
    }

    func signOut() {
        let previous = currentProfileID
        currentProfileID = nil
        defaults.removeObject(forKey: activeProfileKey)
        announceLeaving(previous)
    }

    /// Tells the app a profile is no longer the signed-in one, so its
    /// answers still being written stop rather than carry on — and ask for
    /// tool approvals — in front of whoever signs in next.
    private func announceLeaving(_ previous: UUID?) {
        guard let previous, previous != currentProfileID else { return }
        NotificationCenter.default.post(name: .profileSignedOut, object: previous)
    }

    func deleteProfile(_ id: UUID) {
        profiles.removeAll { $0.id == id }
        try? fileManager.removeItem(at: profileURL(for: id))
        MeetingRecorder.shared.forget(id)
        if currentProfileID == id { signOut() }
        NotificationCenter.default.post(name: .profileDeleted, object: id)
    }

    // MARK: - Static accessor for non-View code paths
    //
    // ChatView (and friends) build the system prompt on a non-main task and
    // we don't want to thread ProfileStore through every call site. This
    // helper reads the active profile's Personal Context directly from disk.
    // Cheap: one small JSON read per chat send.

    static func currentPersonalContext() -> String {
        let key = "activeProfileID"
        guard let raw = UserDefaults.standard.string(forKey: key),
              let uuid = UUID(uuidString: raw) else { return "" }
        let appSupport = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let url = appSupport
            .appendingPathComponent("LocalMind/profiles/\(uuid.uuidString).json")
        guard let data = try? Data(contentsOf: url) else { return "" }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let profile = try? decoder.decode(UserProfile.self, from: data) else {
            return ""
        }
        return profile.personalContext
    }

    /// What every answer is written knowing: who asks, and what day it is.
    /// Models guess a date from their training otherwise, a year or two ago:
    /// "what's today's date" and "is it overdue" came out wrong.
    static func currentBackground(on date: Date = Date()) -> String {
        background(personalContext: currentPersonalContext(), on: date)
    }

    /// With whose words they are: "I'm a nurse" in the instructions read as
    /// what the model is.
    nonisolated static func background(personalContext: String, on date: Date) -> String {
        let context = personalContext.trimmingCharacters(in: .whitespacesAndNewlines)
        let about = context.isEmpty ? "" : "About the person you're talking with, in their own words:\n" + context
        return [about, todayLine(for: date)].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// The day and no time: what a server has read of a chat can be used
    /// again only while its beginning stays the same.
    nonisolated static func todayLine(for date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "EEEE, d MMMM yyyy"
        return "Today is \(formatter.string(from: date))."
    }
}
