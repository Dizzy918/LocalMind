//
//  LatestTicket.swift
//  LocalMind
//
//  For saves that write a whole store at once: each save takes a ticket,
//  and a queued save whose ticket is no longer the latest can skip its
//  write, because a later one will write everything it would have.
//

import Foundation

nonisolated final class LatestTicket: @unchecked Sendable {
    private let lock = NSLock()
    private var latest = 0

    /// A new ticket, now the latest.
    func issue() -> Int {
        lock.lock()
        defer { lock.unlock() }
        latest += 1
        return latest
    }

    func isLatest(_ ticket: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return ticket == latest
    }
}

/// The same, kept separately for each key: for a store that writes one file
/// per item, where only saves of the same file replace each other.
nonisolated final class KeyedLatestTicket<Key: Hashable>: @unchecked Sendable {
    private let lock = NSLock()
    private var latest: [Key: Int] = [:]

    func issue(for key: Key) -> Int {
        lock.lock()
        defer { lock.unlock() }
        let next = (latest[key] ?? 0) + 1
        latest[key] = next
        return next
    }

    /// Whether `ticket` is still the latest for `key`. The latest one also
    /// clears the key, so the table doesn't grow with every chat ever saved.
    func claimIfLatest(_ ticket: Int, for key: Key) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard latest[key] == ticket else { return false }
        latest[key] = nil
        return true
    }
}
