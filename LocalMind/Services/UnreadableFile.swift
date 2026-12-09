//
//  UnreadableFile.swift
//  LocalMind
//
//  A store saved in one file (memory, automations, the knowledge base) starts
//  empty when that file can't be decoded, and its next save would replace
//  the file. Moving the file aside first keeps the data, so it can still be
//  recovered by hand.
//

import Foundation
import os

nonisolated enum UnreadableFile {
    private static let logger = Logger(subsystem: "com.localmind.app", category: "Persistence")

    /// The name the file is moved to: its own name plus ".unreadable-" and
    /// the time, so a second failure doesn't replace the first copy.
    static func asideURL(for url: URL, at date: Date = Date()) -> URL {
        let stamp = Int(date.timeIntervalSince1970)
        return url.deletingLastPathComponent()
            .appendingPathComponent("\(url.lastPathComponent).unreadable-\(stamp)")
    }

    /// Moves `url` aside after a failed decode. Returns where it went, or
    /// nil if it couldn't be moved.
    @discardableResult
    static func setAside(_ url: URL, error: Error, at date: Date = Date()) -> URL? {
        var destination = asideURL(for: url, at: date)
        var attempt = 1
        while FileManager.default.fileExists(atPath: destination.path) {
            attempt += 1
            destination = URL(fileURLWithPath: asideURL(for: url, at: date).path + "-\(attempt)")
        }
        do {
            try FileManager.default.moveItem(at: url, to: destination)
            logger.error("Couldn't read \(url.lastPathComponent, privacy: .public) (\(String(describing: error))); moved it to \(destination.lastPathComponent, privacy: .public)")
            return destination
        } catch let moveError {
            logger.error("Couldn't read or move \(url.lastPathComponent, privacy: .public): \(moveError.localizedDescription, privacy: .public)")
            return nil
        }
    }
}
