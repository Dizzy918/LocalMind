//
//  OutlookText.swift
//  LocalMind
//
//  An email saved from Outlook (.msg), read as one saved from Mail is: who
//  from and to, when, the subject, the text, and the files attached. It's a compound file with a stream for each property, described in
//  Microsoft's [MS-OXMSG].
//

import Foundation

nonisolated enum OutlookText {
    /// `page` gives the text of HTML and `richText` that of RTF, for messages
    /// that have no plain version.
    static func text(
        _ data: Data, page: @escaping (String) -> String?, richText: @escaping (Data) -> String?,
        readingFiles: @escaping EmailText.FileReader = { _, _ in nil }
    ) -> String? {
        guard let file = CompoundFile(data) else { return nil }
        return Message(file: file, folder: 0, headerSize: 32)
            .text(Readers(page: page, richText: richText, file: readingFiles), depth: 0)
    }

    private struct Readers {
        let page: (String) -> String?
        let richText: (Data) -> String?
        let file: EmailText.FileReader
    }

    private struct Message {
        let file: CompoundFile
        let folder: Int
        private let streams: [String: Int]
        private let numbers: [Int: UInt64]
        /// Of the message this belongs to, for a recipient or attachment.
        private let outerCodePage: Int?
        private var codePage: Int? { number(0x3FFD) ?? number(0x3FDE) ?? outerCodePage }

        /// `headerSize` is how much comes before the properties of a fixed size.
        init(file: CompoundFile, folder: Int, headerSize: Int, codePage: Int? = nil) {
            self.file = file
            outerCodePage = codePage
            self.folder = folder
            let contents = file.contents(of: folder)
            streams = Dictionary(contents.map { (file.entries[$0].name.lowercased(), $0) }) { first, _ in first }
            var numbers: [Int: UInt64] = [:]
            if let properties = streams["__properties_version1.0"].map(file.stream) {
                for start in stride(from: headerSize, to: properties.count - 15, by: 16) {
                    numbers[properties.uint16(start + 2)] = properties.uint64(start + 8)
                }
            }
            self.numbers = numbers
        }

        private func stream(_ property: Int, type: String) -> [UInt8]? {
            streams["__substg1.0_" + String(format: "%04x", property) + type].map(file.stream)
        }

        private func number(_ property: Int) -> Int? { numbers[property].map { Int($0 & 0xFFFF_FFFF) } }

        private func string(_ property: Int) -> String? {
            let text = stream(property, type: "001f").map(\.utf16Text)
                ?? stream(property, type: "001e").map { CompoundFile.text($0, codePage: codePage) }
            let plain = text?.replacingOccurrences(of: "\0", with: "").replacingOccurrences(of: "\r\n", with: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return plain?.isEmpty == false ? plain : nil
        }

        private func folders(_ prefix: String) -> [Message] {
            streams.filter { $0.key.hasPrefix(prefix) && file.entries[$0.value].isFolder }.sorted { $0.key < $1.key }
                .map { Message(file: file, folder: $0.value, headerSize: 8, codePage: codePage) }
        }

        /// "Ana Petrova <ana@example.com>". In a company's own mail the
        /// address is a path in its directory, which says nothing.
        private static func person(_ name: String?, _ address: String?) -> String? {
            guard let address, address.contains("@") else { return name }
            guard let name, name.trimmingCharacters(in: CharacterSet(charactersIn: "'")).lowercased() != address.lowercased() else { return address }
            return name.contains(address) ? name : "\(name) <\(address)>"
        }

        func text(_ readers: Readers, depth: Int) -> String? {
            guard depth < 8 else { return nil }
            let recipients = folders("__recip_version1.0_")
            func people(_ kind: Int, or shown: Int) -> String? {
                let names = recipients.filter { ($0.number(0x0C15) ?? 1) & 0xF == kind }.compactMap {
                    Self.person($0.string(0x3001), $0.string(0x39FE) ?? $0.string(0x3003))
                }
                return names.isEmpty ? string(shown) : names.joined(separator: ", ")
            }
            var lines: [String] = []
            func add(_ name: String, _ value: String?) {
                if let value { lines.append("\(name): " + value.split(whereSeparator: \.isWhitespace).joined(separator: " ")) }
            }
            add("From", Self.person(string(0x0C1A) ?? string(0x0042), string(0x5D01) ?? string(0x0C1F) ?? string(0x5D02) ?? string(0x0065)))
            add("To", people(1, or: 0x0E04))
            add("Cc", people(2, or: 0x0E03))
            add("Date", sentHeader ?? numbers[0x0039].flatMap(Self.date) ?? numbers[0x0E06].flatMap(Self.date))
            add("Subject", string(0x0037))

            var attached: [(name: String, data: Data?)] = []
            var forwarded: [String] = []
            for attachment in folders("__attach_version1.0_") {
                if let inside = attachment.streams["__substg1.0_3701000d"], file.entries[inside].isFolder, attachment.number(0x3705) == 5 {
                    let message = Message(file: file, folder: inside, headerSize: 24)
                    if let text = message.text(readers, depth: depth + 1) { forwarded.append("Forwarded message:\n" + text) }
                    continue
                }
                // A logo or the like in the page.
                if (attachment.number(0x7FFE) ?? 0) & 1 != 0 { continue }
                if let name = attachment.string(0x3707) ?? attachment.string(0x3704) ?? attachment.string(0x3001) {
                    attached.append((name, attachment.stream(0x3701, type: "0102").map { Data($0) }))
                }
            }
            let files = EmailText.files(attached, readBy: readers.file)
            lines += files.lines

            let parts = [lines.joined(separator: "\n"), body(readers) ?? ""] + files.texts + forwarded
            let text = parts.filter { !$0.isEmpty }.joined(separator: "\n\n")
            return text.isEmpty ? nil : text
        }

        private func body(_ readers: Readers) -> String? {
            if let plain = string(0x1000) {
                // Outlook puts a line with a space between paragraphs, and
                // empty ones around it.
                return plain.replacingOccurrences(of: #"\n([ \t\x{A0}]*\n){2,}"#, with: "\n\n", options: .regularExpression)
            }
            let html = stream(0x1013, type: "0102").map { CompoundFile.text($0, codePage: number(0x3FDE)) } ?? string(0x1013)
            if let text = html.flatMap(readers.page) { return text }
            return stream(0x1009, type: "0102").flatMap(OutlookText.unpackedRichText).flatMap { readers.richText(Data($0)) }
        }

        /// As the sender's own mail program wrote it, time zone and all.
        private var sentHeader: String? {
            string(0x007D)?.split(separator: "\n").first { $0.lowercased().hasPrefix("date:") }.map { $0.dropFirst(5).trimmingCharacters(in: .whitespaces) }
        }

        /// Tenths of microseconds since 1601.
        private static func date(_ ticks: UInt64) -> String? {
            let minutes = Int(ticks / 600_000_000)
            guard minutes > 0, minutes < 5_000_000_000 else { return nil }
            let day = SpreadsheetText.civilDate(daysSince1970: minutes / 1_440 - 134_774)
            return String(format: "%04d-%02d-%02d %02d:%02d UTC", day.year, day.month, day.day, minutes / 60 % 24, minutes % 60)
        }
    }

    /// Outlook squeezes RTF by pointing back at what came before, starting
    /// with a page of what most RTF has in it ([MS-OXRTFCP]).
    static func unpackedRichText(_ packed: [UInt8]) -> [UInt8]? {
        guard packed.count > 16 else { return nil }
        let size = packed.uint32(4)
        if packed.uint32(8) == 0x414C_454D { return Array(packed.dropFirst(16).prefix(size)) }
        guard packed.uint32(8) == 0x7546_5A4C, size <= 1 << 26 else { return nil }
        let start = #"{\rtf1\ansi\mac\deff0\deftab720{\fonttbl;}{\f0\fnil \froman \fswiss \fmodern \fscript \fdecor MS Sans SerifSymbolArialTimes New RomanCourier{\colortbl\red0\green0\blue0"#
            + "\r\n" + #"\par \pard\plain\f0\fs20\b\i\u\tab\tx"#
        var window = Array(start.utf8) + [UInt8](repeating: 0x20, count: 4096 - start.utf8.count)
        var write = start.utf8.count
        var result: [UInt8] = []
        func add(_ byte: UInt8) {
            result.append(byte)
            window[write] = byte
            write = (write + 1) % 4096
        }
        var place = 16
        while place < packed.count, result.count < size {
            let flags = packed[place]
            place += 1
            for bit in 0..<8 where result.count < size {
                guard flags & (1 << bit) != 0 else {
                    guard place < packed.count else { return result }
                    add(packed[place])
                    place += 1
                    continue
                }
                guard place + 1 < packed.count else { return result }
                let pointer = Int(packed[place]) << 8 | Int(packed[place + 1])
                place += 2
                let from = pointer >> 4
                // Pointing at where it's writing means the end.
                if from == write { return result }
                for index in 0..<((pointer & 0xF) + 2) { add(window[(from + index) % 4096]) }
            }
        }
        return result
    }
}
