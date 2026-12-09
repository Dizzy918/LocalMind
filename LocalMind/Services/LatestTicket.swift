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
