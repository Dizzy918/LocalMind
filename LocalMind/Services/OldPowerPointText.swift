//
//  OldPowerPointText.swift
//  LocalMind
//
//  PowerPoint's format from before .pptx: records in records in a compound
//  file, described in Microsoft's [MS-PPT]. Each save adds the slides that
//  changed at the end, so the ones to read are found through the last save's
//  directory, not in the order they come.
//

import Foundation

nonisolated enum OldPowerPointText {
    /// The deck's slides in order, each with its speaker notes. `between`
    /// goes between the slides.
    static func text(_ data: Data, between: String = "\n\n") -> String? {
        guard let file = CompoundFile(data), let bytes = file.stream("PowerPoint Document"), !isLocked(file) else { return nil }
        let deck = Deck(bytes, lastSave: (file.stream("Current User") ?? []).uint32(16))
        let slides = deck.slides()
        let text = slides.joined(separator: between)
        return slides.contains { !$0.isEmpty } ? text : nil
    }

    static func isPasswordProtected(_ data: Data) -> Bool {
        CompoundFile(data).map(isLocked) ?? false
    }

    private static func isLocked(_ file: CompoundFile) -> Bool {
        (file.stream("Current User") ?? []).uint32(12) == 0xF3D1_C4DF
    }

    private struct Record {
        let type: Int
        /// Which of several lists this is, say.
        let instance: Int
        let isContainer: Bool
        let content: Range<Int>
    }

    private struct Deck {
        let bytes: [UInt8]
        /// Where each part of the deck is, by its number in the directory.
        private var places: [Int: Int] = [:]
        private var document: Record?

        init(_ bytes: [UInt8], lastSave: Int) {
            self.bytes = bytes
            var save = lastSave
            var saves = 0
            while save > 0 || saves == 0, saves < 10_000, let edit = Self.record(in: bytes, at: save), edit.type == 0x0FF5 {
                saves += 1
                let start = edit.content.lowerBound
                if let directory = Self.record(in: bytes, at: bytes.uint32(start + 12)), directory.type == 0x1772 {
                    var place = directory.content.lowerBound
                    while place + 4 <= directory.content.upperBound {
                        // The first number in the low 20 bits, how many in the rest.
                        let head = bytes.uint32(place)
                        place += 4
                        for index in 0..<(head >> 20) where place + 4 <= directory.content.upperBound {
                            // The latest save counts.
                            let number = (head & 0xFFFFF) + index
                            if places[number] == nil { places[number] = bytes.uint32(place) }
                            place += 4
                        }
                    }
                }
                if saves == 1 { document = part(bytes.uint32(start + 16), type: 0x03E8) }
                let before = bytes.uint32(start + 8)
                guard before < save else { break }
                save = before
            }
            // Without a directory that leads anywhere, the last one there is.
            if document == nil {
                document = Self.records(in: bytes, 0..<bytes.count).last { $0.type == 0x03E8 }
            }
        }

        private static func record(in bytes: [UInt8], at place: Int) -> Record? {
            guard place >= 0, place + 8 <= bytes.count else { return nil }
            let head = bytes.uint16(place)
            let end = place + 8 + bytes.uint32(place + 4)
            guard end <= bytes.count else { return nil }
            return Record(type: bytes.uint16(place + 2), instance: head >> 4, isContainer: head & 0xF == 0xF, content: (place + 8)..<end)
        }

        private static func records(in bytes: [UInt8], _ range: Range<Int>) -> [Record] {
            var found: [Record] = []
            var place = range.lowerBound
            while let record = record(in: bytes, at: place), record.content.upperBound <= range.upperBound {
                found.append(record)
                place = record.content.upperBound
            }
            return found
        }

        private func records(in record: Record) -> [Record] { Self.records(in: bytes, record.content) }

        private func part(_ number: Int, type: Int) -> Record? {
            places[number].flatMap { Self.record(in: bytes, at: $0) }.flatMap { $0.type == type ? $0 : nil }
        }

        /// A slide or page of notes as the document lists it.
        private struct Listed {
            let part: Int
            let id: Int
            /// The title and text that are in the list, not on the slide.
            var texts: [String] = []
        }

        private func list(_ instance: Int) -> [Listed] {
            guard let document, let list = records(in: document).first(where: { $0.type == 0x0FF0 && $0.instance == instance }) else { return [] }
            var result: [Listed] = []
            for record in records(in: list) {
                if record.type == 0x03F3 {
                    result.append(Listed(part: bytes.uint32(record.content.lowerBound), id: bytes.uint32(record.content.lowerBound + 12)))
                } else if !result.isEmpty {
                    if record.type == 0x0F9F { result[result.count - 1].texts.append("") }
                    if let text = letters(record) {
                        if result[result.count - 1].texts.isEmpty { result[result.count - 1].texts.append("") }
                        result[result.count - 1].texts[result[result.count - 1].texts.count - 1] = text
                    }
                }
            }
            return result
        }

        func slides() -> [String] {
            let notes = Dictionary(list(2).map { ($0.id, $0.part) }) { first, _ in first }
            return list(0).map { listed in
                guard let slide = part(listed.part, type: 0x03EE) else { return joined(listed.texts) }
                var used: Set<Int> = []
                var shown = texts(in: slide, listed: listed.texts, used: &used)
                // Any in the list that no shape on the slide asked for.
                shown = listed.texts.enumerated().filter { !used.contains($0.offset) }.map(\.element) + shown
                if let atom = records(in: slide).first(where: { $0.type == 0x03EF }),
                   let page = notes[bytes.uint32(atom.content.lowerBound + 16)].flatMap({ part($0, type: 0x03F0) }) {
                    var none: Set<Int> = []
                    let said = joined(texts(in: page, listed: [], used: &none, onlyNotes: true))
                    if !said.isEmpty { shown.append("Notes: " + said) }
                }
                return joined(shown)
            }
        }

        /// The texts of a slide's shapes, tables' cells and groups' included.
        private func texts(in record: Record, listed: [String], used: inout Set<Int>, onlyNotes: Bool = false, depth: Int = 0) -> [String] {
            guard depth < 30 else { return [] }
            var result: [String] = []
            var kind = -1
            for inner in records(in: record) {
                switch inner.type {
                case 0x0F9F: kind = bytes.uint32(inner.content.lowerBound)
                case 0x0F9E:
                    let index = bytes.uint32(inner.content.lowerBound)
                    if listed.indices.contains(index), used.insert(index).inserted { result.append(listed[index]) }
                case 0x0FA0, 0x0FA8:
                    // On a page of notes, the slide's number and the date too.
                    if let text = letters(inner), !onlyNotes || kind == 2 { result.append(text) }
                // Text boxes of shapes have the version of a container or not.
                case 0xF00D: result += texts(in: inner, listed: listed, used: &used, onlyNotes: onlyNotes, depth: depth + 1)
                case 0x0FD9: break // what a footer would say
                default:
                    if inner.isContainer { result += texts(in: inner, listed: listed, used: &used, onlyNotes: onlyNotes, depth: depth + 1) }
                }
            }
            return result
        }

        private func letters(_ record: Record) -> String? {
            let content = bytes[record.content]
            let text: String
            switch record.type {
            case 0x0FA0: text = content.utf16Text
            case 0x0FA8: text = String(String.UnicodeScalarView(content.map { Unicode.Scalar($0) }))
            default: return nil
            }
            let plain = text.replacingOccurrences(of: "[\r\u{0B}\u{2028}]", with: "\n", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            // A star stands for the slide's number or the date.
            return plain == "*" ? "" : plain
        }

        private func joined(_ parts: [String]) -> String {
            parts.filter { !$0.isEmpty }.joined(separator: "\n\n")
        }
    }
}
