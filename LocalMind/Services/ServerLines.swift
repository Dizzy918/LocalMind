//
//  ServerLines.swift
//  LocalMind
//
//  Streamed responses, a line at a time. `URLSession.AsyncBytes.lines` isn't
//  made for protocols: it leaves out blank lines, which is how server-sent
//  events are told apart, and it also breaks at U+2028, U+2029 and U+0085,
//  which JSON may carry unescaped inside a string.
//

import Foundation

/// Cuts bytes into lines at "\n" only, dropping a "\r" before it. Blank
/// lines are kept.
nonisolated struct ServerLineSplitter: Sendable {
    private var pending: [UInt8] = []

    /// The line `byte` ends, or nil if it's part of one still being read.
    mutating func append(_ byte: UInt8) -> String? {
        guard byte == UInt8(ascii: "\n") else {
            pending.append(byte)
            return nil
        }
        return takeLine()
    }

    /// What's left when the bytes end without a last line break.
    mutating func finish() -> String? {
        pending.isEmpty ? nil : takeLine()
    }

    private mutating func takeLine() -> String {
        if pending.last == UInt8(ascii: "\r") { pending.removeLast() }
        let line = String(decoding: pending, as: UTF8.self)
        pending.removeAll(keepingCapacity: true)
        return line
    }
}

/// The lines of a response as they arrive.
nonisolated struct ServerLines: AsyncSequence {
    typealias Element = String

    let bytes: URLSession.AsyncBytes

    nonisolated struct AsyncIterator: AsyncIteratorProtocol {
        var bytes: URLSession.AsyncBytes.AsyncIterator
        var splitter = ServerLineSplitter()

        mutating func next() async throws -> String? {
            while let byte = try await bytes.next() {
                if let line = splitter.append(byte) { return line }
            }
            return splitter.finish()
        }
    }

    func makeAsyncIterator() -> AsyncIterator {
        AsyncIterator(bytes: bytes.makeAsyncIterator())
    }
}

extension URLSession.AsyncBytes {
    nonisolated var serverLines: ServerLines { ServerLines(bytes: self) }
}

/// Puts the `data:` lines of a server-sent event stream back together, an
/// event at a time.
nonisolated struct ServerSentEventParser: Sendable {
    private var data: [String] = []
    private var newID: String?
    /// The last event that came whole, for asking to go on after it.
    private(set) var lastEventID: String?
    /// How many seconds the server wants us to wait before connecting again.
    private(set) var retry: Double?

    /// The data of the event a blank `line` ends, if it had any.
    mutating func feed(_ line: String) -> String? {
        if line.isEmpty {
            if let newID { lastEventID = newID.isEmpty ? nil : newID }
            newID = nil
            return finish()
        }
        if line.hasPrefix("data:") {
            let value = line.dropFirst("data:".count)
            data.append(String(value.first == " " ? value.dropFirst() : value))
        } else if line.hasPrefix("id:") {
            newID = line.dropFirst("id:".count).trimmingCharacters(in: .whitespaces)
        } else if line.hasPrefix("retry:") {
            if let wait = Double(line.dropFirst("retry:".count).trimmingCharacters(in: .whitespaces)), wait >= 0, wait.isFinite {
                retry = wait / 1000
            }
        }
        return nil
    }

    /// An event the stream closed on before its blank line.
    mutating func finish() -> String? {
        let event = data.joined(separator: "\n")
        data.removeAll()
        return event.isEmpty ? nil : event
    }
}
