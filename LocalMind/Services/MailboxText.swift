import Foundation

/// An exported mailbox (.mbox): what Mail's Export Mailbox writes, and what
/// Google hands over with all of someone's Gmail. One file, a message after
/// the other, each after a line that starts with "From ".
nonisolated enum MailboxText {
    /// More than this is left out, the oldest first.
    static let mostMessages = 2_000

    /// Mail exports a folder, with the mailbox in a file inside it.
    static func file(at url: URL) -> URL {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), isFolder.boolValue else { return url }
        return url.appendingPathComponent("mbox")
    }

    /// Attached files are named, not read: a mailbox can have thousands.
    static func text(_ data: Data, most: Int = mostMessages, progress: ((Double) -> Void)? = nil) -> String? {
        var places = messages(in: data)
        guard !places.isEmpty else { return nil }
        let leftOut = max(0, places.count - most)
        if leftOut > 0 {
            // Google writes them in no order, Mail as they came.
            let dated = places.enumerated().map { (index: $0.offset, date: date(of: data[$0.element]) ?? .distantPast) }
            let kept = Set(dated.sorted { ($0.date, $0.index) > ($1.date, $1.index) }.prefix(most).map(\.index))
            places = places.enumerated().filter { kept.contains($0.offset) }.map(\.element)
        }
        var parts: [String] = []
        for (index, place) in places.enumerated() {
            if Task.isCancelled { return nil }
            if let text = EmailText.text(from: unquoted(data[place])) { parts.append("── Email \(parts.count + 1) ──\n\(text)") }
            if index % 50 == 49 { progress?(Double(index + 1) / Double(places.count)) }
        }
        guard !parts.isEmpty else { return nil }
        if leftOut > 0 { parts.append("[… and \(leftOut) older, not included]") }
        return parts.joined(separator: "\n\n")
    }

    /// Where each message is, without its "From " line.
    static func messages(in data: Data) -> [Range<Int>] {
        var result: [Range<Int>] = []
        var start: Int?
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            guard let base = bytes.baseAddress else { return }
            var line = 0
            // The line before is empty, or it's the first.
            var isAfterBlank = true
            while line < bytes.count {
                let next = memchr(base + line, 10, bytes.count - line).map { base.distance(to: UnsafeRawPointer($0)) + 1 } ?? bytes.count
                if isAfterBlank, next - line > 10, memcmp(base + line, "From ", 5) == 0, isSeparator(bytes[line..<next]) {
                    if let start { result.append(start..<line) }
                    start = next
                }
                isAfterBlank = next - line == 1 || (next - line == 2 && bytes[line] == 13)
                line = next
            }
            if let start, start < bytes.count { result.append(start..<bytes.count) }
        }
        return result.map { ($0.lowerBound + data.startIndex)..<($0.upperBound + data.startIndex) }
    }

    /// "From ana@example.com Mon Mar  2 10:15:00 2026", where "From here on
    /// we walk." is a sentence in a message: a time and a year tell.
    private static func isSeparator(_ line: Slice<UnsafeRawBufferPointer>) -> Bool {
        guard line.count < 500 else { return false }
        return String(decoding: line, as: UTF8.self).range(of: #"\d:\d\d.*\b(19|20)\d\d\b|\b(19|20)\d\d\b.*\d:\d\d"#, options: .regularExpression) != nil
    }

    /// A line of a message that starts with "From " is kept as ">From ".
    private static func unquoted(_ message: Data) -> Data {
        guard message.range(of: Data("\n>From ".utf8)) != nil, let text = String(data: message, encoding: .isoLatin1) else { return Data(message) }
        return text.replacingOccurrences(of: #"(?m)^>(>*From )"#, with: "$1", options: .regularExpression).data(using: .isoLatin1) ?? Data(message)
    }

    private static func date(of message: Data) -> Date? {
        let head = String(decoding: message.prefix(16_384), as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n")
        guard let found = head.range(of: #"(?mi)^Date:.*$"#, options: .regularExpression),
              let written = head[found].range(of: #"\d{1,2} [A-Za-z]{3} \d{4} \d\d:\d\d"#, options: .regularExpression) else { return nil }
        // Without the time zone, which only matters within a day.
        return days.date(from: String(head[written]))
    }

    private static let days: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "d MMM yyyy HH:mm"
        return formatter
    }()
}
