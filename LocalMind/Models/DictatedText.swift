//
//  DictatedText.swift
//  LocalMind
//
//  Puts dictation together across pauses. On-device recognition can start
//  its transcript over after a pause, without saying so: the next result
//  holds only what was said since, and everything before it vanished from
//  the message box, and from what Voice Mode sent.
//

import Foundation

nonisolated struct DictatedText: Equatable, Sendable {
    /// What was said before the recognizer last started over.
    private var kept = ""
    private var current = ""
    private var lastChange: Date?

    /// A start-over only follows silence; sooner than this a shorter result
    /// is the recognizer changing its mind ("I scream" to "Ice").
    static let shortestPause: TimeInterval = 0.8

    var text: String {
        if kept.isEmpty { return current }
        return current.isEmpty ? kept : kept + " " + current
    }

    /// Takes in the recognizer's latest transcript.
    mutating func update(_ transcript: String, at date: Date) {
        let new = Self.letters(of: transcript)
        // The last result after stopping can be blank.
        guard !new.isEmpty else { return }
        let old = Self.letters(of: current)

        let before = Self.letters(of: kept)
        if !before.isEmpty, new.hasPrefix(before) {
            // It has the whole of it again after all.
            kept = ""
        } else if let lastChange, date.timeIntervalSince(lastChange) >= Self.shortestPause,
                  Self.startsOver(from: old, to: new) {
            kept = text
        }
        if transcript != current { lastChange = date }
        current = transcript
    }

    private static func startsOver(from old: String, to new: String) -> Bool {
        guard new.count < old.count else { return false }
        return new.count * 2 <= old.count || new.prefix(4) != old.prefix(4)
    }

    /// Without punctuation and capitals, which change as it listens.
    private static func letters(of text: String) -> String {
        String(text.lowercased().filter { $0.isLetter || $0.isNumber })
    }
}
