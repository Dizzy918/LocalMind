import Foundation

/// A chat exported from WhatsApp (a .txt, alone or in a zip) or Telegram (a
/// .json). Each country's WhatsApp writes the day another way, and a passage
/// from the middle of a day of short messages said nothing of when. It's
/// written out here by day, with who wrote how much at the top.
nonisolated enum ChatLogText {
    struct Message {
        var day: Day?
        /// "18:05"
        var time: String
        var sender: String
        var text: String
    }

    /// What every one of them starts with.
    static let opening = "## Chat: "

    /// nil when it's something else.
    static func text(_ raw: String, named name: String) -> String? {
        if let messages = whatsApp(raw) { return written([(name, messages)]) }
        return telegram(raw).flatMap(written)
    }

    // MARK: - WhatsApp

    /// "[24.03.26, 18:05:10] Ana: Hi", "3/24/26, 6:05 PM - Ana: Hi",
    /// "24/03/2026 à 18:05 - Ana: Hi", "24.03.26 г., 18:05 ч. - Ana: Hi".
    private static let start = try? NSRegularExpression(
        pattern: #"^\[?(\d{1,4}[./-]\s?\d{1,2}[./-]\s?\d{1,4})\.?(?:\s?г\.?)?(,|\s(?:à|at|um|a las|alle|às|om|o|в|в))?\s(\d{1,2})[:.](\d\d)(?:[:.]\d\d)?\s?([ap]\.?\s?m\.?)?(?:\s?ч\.?)?(\]| -)\s(.*)$"#,
        options: [.caseInsensitive]
    )

    private static func whatsApp(_ raw: String) -> [Message]? {
        guard raw.prefix(2_000).contains(where: { $0 == "[" || $0 == "-" }) else { return nil }
        let marks = CharacterSet(charactersIn: "\u{200E}\u{200F}\u{202A}\u{202C}\u{FEFF}")
        func lines(of raw: String) -> [String] { raw.components(separatedBy: .newlines).map { line in
            String(String.UnicodeScalarView(line.unicodeScalars.filter { !marks.contains($0) }))
                .replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{A0}", with: " ")
        } }
        // Another kind of file is told from its beginning.
        guard lines(of: String(raw.prefix(20_000))).prefix(60).filter({ line in
            line.count < 5_000 && line.first.map { $0 == "[" || $0.isNumber } == true && parts(of: line) != nil
        }).count >= 3 else { return nil }

        var messages: [Message] = []
        var days: [String] = []
        var hasHalves = false
        for line in lines(of: raw) {
            guard let first = line.first, first == "[" || first.isNumber, let found = parts(of: line) else {
                // The next line of the message before. A notice has none.
                if !messages.isEmpty, !line.isEmpty { messages[messages.count - 1].text += "\n" + line }
                continue
            }
            hasHalves = hasHalves || found.isHalved
            days.append(found.day)
            messages.append(Message(day: nil, time: found.time, sender: found.sender, text: found.text))
        }
        for (index, day) in read(days, isMonthFirst: hasHalves).enumerated() { messages[index].day = day }
        // "Ana added Boris" and "Messages are encrypted" are from nobody.
        messages.removeAll { $0.sender.isEmpty || isLeftOut($0.text) }
        let senders = Set(messages.map(\.sender))
        // "[2026-03-02, 10:15:00] ERROR: No space left" is a program's.
        guard messages.count >= 3, messages.contains(where: { $0.day != nil }), senders.isDisjoint(with: levels) else { return nil }
        return messages
    }

    private static let levels: Set<String> = ["ERROR", "WARN", "WARNING", "INFO", "DEBUG", "TRACE", "FATAL", "NOTICE", "error", "warning", "info", "debug"]

    private static func parts(of line: String) -> (day: String, time: String, isHalved: Bool, sender: String, text: String)? {
        let source = line as NSString
        guard let match = start?.firstMatch(in: line, range: NSRange(location: 0, length: source.length)),
              var hour = Int(source.substring(with: match.range(at: 3))), hour < 25 else { return nil }
        // Without a comma or a dash it's a program's log.
        guard match.range(at: 2).length > 0 || source.substring(with: match.range(at: 6)) == " -" else { return nil }
        let half = match.range(at: 5).location == NSNotFound ? "" : source.substring(with: match.range(at: 5)).lowercased()
        if half.hasPrefix("p"), hour < 12 { hour += 12 }
        if half.hasPrefix("a"), hour == 12 { hour = 0 }
        let time = String(format: "%02d:", hour) + source.substring(with: match.range(at: 4))
        let rest = source.substring(with: match.range(at: 7))
        let day = source.substring(with: match.range(at: 1)).replacingOccurrences(of: " ", with: "")
        guard let colon = rest.range(of: ": ") ?? (rest.hasSuffix(":") ? rest.index(before: rest.endIndex)..<rest.endIndex : nil),
              rest.distance(from: rest.startIndex, to: colon.lowerBound) <= 60 else { return (day, time, !half.isEmpty, "", rest) }
        return (day, time, !half.isEmpty, String(rest[..<colon.lowerBound]), String(rest[colon.upperBound...]))
    }

    /// 3/4/26 is in March or in April: a number over 12 tells, or that the
    /// days follow each other, or the clock of who wrote it.
    private static func read(_ written: [String], isMonthFirst: Bool) -> [Day?] {
        let numbers = written.map { $0.split { "./-".contains($0) }.compactMap { Int($0) } }
        func days(monthFirst: Bool) -> [Day?] {
            numbers.map { parts in
                guard parts.count == 3 else { return nil }
                if parts[0] > 31 { return Day("\(parts[0])-\(parts[1])-\(parts[2])") }
                let month = monthFirst ? parts[0] : parts[1]
                let day = monthFirst ? parts[1] : parts[0]
                guard (1...12).contains(month), (1...31).contains(day) else { return nil }
                return Day(parts[2] < 100 ? 2000 + parts[2] : parts[2], month, day)
            }
        }
        func faults(_ days: [Day?]) -> Int {
            let known = days.compactMap { $0 }
            return (days.count - known.count) + zip(known, known.dropFirst()).filter { $0 > $1 }.count
        }
        let first = days(monthFirst: isMonthFirst)
        let second = days(monthFirst: !isMonthFirst)
        return faults(second) < faults(first) ? second : first
    }

    /// What stands for a picture in an export without them.
    private static func isLeftOut(_ text: String) -> Bool {
        text.isEmpty || text.range(
            of: #"^(?:<[^<>\n]{3,60}>|(?:image|video|audio|sticker|GIF|document|Contact card) omitted|null)$"#, options: .regularExpression
        ) != nil
    }

    // MARK: - Telegram

    private static func telegram(_ raw: String) -> [(name: String, messages: [Message])]? {
        guard raw.contains("\"messages\""), raw.contains("\"date\""), raw.contains("\"from\""),
              let all = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any] else { return nil }
        let chats = (all["chats"] as? [String: Any])?["list"] as? [[String: Any]] ?? [all]
        let found = chats.compactMap { chat -> (name: String, messages: [Message])? in
            guard let entries = chat["messages"] as? [[String: Any]] else { return nil }
            let messages = entries.compactMap { entry -> Message? in
                guard entry["type"] as? String == "message", let date = entry["date"] as? String, date.count >= 16, let day = Day(String(date.prefix(10))) else { return nil }
                let pieces = entry["text"] as? [Any] ?? [entry["text"] ?? ""]
                let text = pieces.map { $0 as? String ?? ($0 as? [String: Any])?["text"] as? String ?? "" }.joined()
                guard !text.isEmpty else { return nil }
                return Message(day: day, time: String(date.dropFirst(11).prefix(5)), sender: entry["from"] as? String ?? "Deleted account", text: text)
            }
            return messages.isEmpty ? nil : (chat["name"] as? String ?? "Telegram", messages)
        }
        return found.isEmpty ? nil : found
    }

    // MARK: - Written out

    /// With its heading, less than `EmbeddingService.chunk` cuts at.
    private static let pieceLength = 550

    private static func written(_ chats: [(name: String, messages: [Message])]) -> String? {
        let parts = chats.map { name, messages -> String in
            var counts: [String: Int] = [:]
            for message in messages { counts[message.sender, default: 0] += 1 }
            let most = counts.sorted { ($1.value, $0.key) < ($0.value, $1.key) }
            let days = messages.compactMap(\.day)
            var top = opening + name + "\n\(messages.count) messages"
            if let first = days.min(), let last = days.max() { top += " from \(first.said) to \(last.said)" }
            top += ". By sender: " + most.prefix(30).map { "\($0.key) \($0.value)" }.joined(separator: ", ")
            if most.count > 30 { top += " and \(most.count - 30) others" }

            var pieces = [top]
            var day: Day?
            var room = 0
            for message in messages {
                let words = message.text.replacingOccurrences(of: #"\n{2,}"#, with: "\n", options: .regularExpression)
                for (index, part) in (words.count > pieceLength ? EmbeddingService.hardSplit(words, maxChars: pieceLength - 80) : [words]).enumerated() {
                    // One line break: at a blank line it could be cut off.
                    let line = "\(message.time) \(message.sender): \(index > 0 ? "… " : "")\(part)"
                    if message.day != day || line.count > room {
                        pieces.append("── \(message.day?.said ?? "Undated") ──")
                        day = message.day
                        room = pieceLength
                    }
                    pieces[pieces.count - 1] += "\n" + line
                    room -= line.count + 1
                }
            }
            return pieces.joined(separator: "\n\n")
        }
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }

    /// The messages as they were written out, read back.
    static func messages(in text: String) -> [Message] {
        var result: [Message] = []
        var isInChat = false
        var day: Day?
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            if line.hasPrefix(opening) {
                isInChat = true
                day = nil
            } else if line.hasPrefix("── "), line.hasSuffix(" ──") {
                let said = line.dropFirst(3).dropLast(3).split(separator: ", ", maxSplits: 1).last.map(String.init) ?? ""
                day = Day(written: said)
                // Another file of a zip archive ends it.
                if day == nil, said != "Undated" { isInChat = false }
            } else if isInChat, line.count > 6, line.dropFirst(2).first == ":", line.dropFirst(5).first == " ", line.prefix(2).allSatisfy(\.isNumber),
                      let colon = line.range(of: ": ") {
                let sender = String(line[line.index(line.startIndex, offsetBy: 6)..<colon.lowerBound])
                let words = String(line[colon.upperBound...])
                if words.hasPrefix("… "), result.last?.sender == sender {
                    result[result.count - 1].text += " " + words.dropFirst(2)
                } else {
                    result.append(Message(day: day, time: String(line.prefix(5)), sender: sender, text: words))
                }
            } else if isInChat, day != nil, !result.isEmpty {
                result[result.count - 1].text += "\n" + line
            }
        }
        return result
    }
}
