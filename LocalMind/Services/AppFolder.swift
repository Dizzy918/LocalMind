//
//  AppFolder.swift
//  LocalMind
//
//  Where the app keeps its data. XCTest runs the suite inside the app
//  itself, which then opened the real chats, documents and Keychain of
//  whoever ran it: started with another home folder, it found none of their
//  chats and cleared what they had left unsent in them.
//

import Foundation

nonisolated enum AppFolder {
    static let isUnderTest = NSClassFromString("XCTestCase") != nil

    /// Application Support, or a folder of this run's own under test.
    static let support: URL = {
        guard isUnderTest else {
            return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalMindTestHost-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()

    /// The name a Keychain item goes by.
    static func keychain(_ name: String) -> String { isUnderTest ? name + ".tests" : name }
}
