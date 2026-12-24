//
//  IWorkText.swift
//  LocalMind
//
//  The text of Pages, Numbers and Keynote documents. A Mac has these before
//  it has Word, and LocalMind could read a colleague's .docx and not one's
//  own .pages. Since 2013 they are zip archives of ".iwa" files: Snappy
//  blocks of Protocol Buffers messages, each an object with a number that
//  others refer to it by. Apple doesn't document it; which field holds what
//  is known from the work of the numbers-parser, keynote-parser and
//  iWorkFileFormat projects.
//

import Foundation

nonisolated enum IWorkText {
    /// `files` are the archive's .iwa files, unpacked. For a deck, `between`
    /// goes between its slides.
    static func text(of files: [Data], between slides: String = "\n\n") -> String? {
        var document = Document()
        for file in files { document.add([UInt8](file)) }
        guard let root = document.objects.values.first(where: { [1, 10000].contains($0.type) && document.isRoot($0) }) else { return nil }
        let text: String
        if root.type == 10000 {
            text = document.pages(root.message)
        } else if let show = root.message.reference(2).flatMap({ document.objects[$0] }), show.type == 2 {
            text = document.deck(show.message, between: slides)
        } else {
            text = document.sheets(root.message)
        }
        return text.contains(where: { !$0.isWhitespace }) ? text : nil
    }

    // MARK: - What a document has in it

    struct Document {
        struct Object {
            let type: Int
            let message: Message
        }

        private(set) var objects: [UInt64: Object] = [:]

        /// Damaged or made to, a document can have things in themselves.
        private final class Visits {
            private var left = 100_000
            func more() -> Bool {
                left -= 1
                return left > 0
            }
        }
        private let visits = Visits()

        mutating func add(_ file: [UInt8]) {
            let bytes = IWorkText.unpacked(file)
            var reader = Reader(bytes[...])
            while !reader.isAtEnd {
                // The object's number, and the messages it's made of.
                guard let length = reader.varint(), let header = reader.bytes(Int(clamping: length)) else { return }
                let info = Message(header)
                for (index, part) in info.messages(2).enumerated() {
                    guard let payload = reader.bytes(part.int(3) ?? 0) else { return }
                    if index == 0, let id = info.varint(1) { objects[id] = Object(type: part.int(1) ?? 0, message: Message(payload)) }
                }
            }
        }

        /// Type 1 is the whole of a deck or a spreadsheet.
        func isRoot(_ object: Object) -> Bool {
            object.type == 10000 || object.message.reference(2).flatMap { objects[$0] }?.type == 2
                || object.message.references(1).contains { [2, 3].contains(objects[$0]?.type) }
        }

        // MARK: Numbers

        func sheets(_ root: Message) -> String {
            var parts: [String] = []
            for sheet in root.references(1).compactMap({ objects[$0] }) {
                // A form's sheet has the usual one inside.
                let message = sheet.type == 3 ? sheet.message.message(1) ?? sheet.message : sheet.message
                let name = message.string(1) ?? ""
                parts += message.references(2).map { drawable($0, sheet: name) }
            }
            return IWorkText.joined(parts)
        }

        // MARK: Pages

        func pages(_ root: Message) -> String {
            var parts: [String] = []
            if let body = root.reference(4) { parts.append(storage(body)) }
            // Text boxes on the pages. A poster has nothing else.
            if let floating = root.reference(3).flatMap({ objects[$0] })?.message {
                for page in floating.messages(1) {
                    for field in [2, 3, 4] {
                        parts += page.messages(field).compactMap { $0.reference(1) }.map { drawable($0) }
                    }
                }
            }
            return IWorkText.joined(parts)
        }

        // MARK: Keynote

        func deck(_ show: Message, between: String) -> String {
            guard let tree = show.message(3) else { return "" }
            var nodes: [UInt64] = tree.references(2)
            if nodes.isEmpty, let root = tree.reference(1) { nodes = children(of: root) }
            return nodes.map { node in
                objects[node]?.message.reference(2).map { slide($0) } ?? ""
            }.joined(separator: between)
        }

        /// Slides under others, in the older files that have a tree of them.
        private func children(of node: UInt64, depth: Int = 0) -> [UInt64] {
            guard depth < 20, visits.more(), let message = objects[node]?.message else { return [] }
            return message.references(1).flatMap { [$0] + children(of: $0, depth: depth + 1) }
        }

        private func slide(_ id: UInt64) -> String {
            guard let slide = objects[id]?.message else { return "" }
            let named = [5, 6, 30].compactMap { slide.reference($0) }
            let others = (slide.references(42) + slide.references(7)).filter { !named.contains($0) && $0 != slide.reference(20) }
            var seen: Set<UInt64> = []
            var parts = (named + others).filter { seen.insert($0).inserted }.map { drawable($0) }
            if let note = slide.reference(27).flatMap({ objects[$0] })?.message.reference(1) {
                let said = storage(note)
                if !said.isEmpty { parts.append("Notes: " + said) }
            }
            return IWorkText.joined(parts)
        }

        // MARK: Text and tables

        /// The text in a shape, a group or a table.
        private func drawable(_ id: UInt64, sheet: String = "", depth: Int = 0) -> String {
            guard depth < 8, visits.more(), let object = objects[id] else { return "" }
            switch object.type {
            case 6000: return table(object.message, sheet: sheet)
            // One in the text of a document.
            case 6007: return object.message.message(1).map { table($0, sheet: sheet) } ?? ""
            case 3008: return IWorkText.joined(object.message.references(2).map { drawable($0, sheet: sheet, depth: depth + 1) })
            case 2011: return shape(object.message, depth: depth)
            // Placeholders of slides and pages.
            case 7, 12, 10011: return object.message.message(1).map { shape($0, depth: depth) } ?? ""
            case 2001, 2005: return storage(id, depth: depth)
            default: return ""
            }
        }

        private func shape(_ message: Message, depth: Int) -> String {
            [4, 2].compactMap { message.reference($0) }.map { storage($0, depth: depth + 1) }.first { !$0.isEmpty } ?? ""
        }

        private func storage(_ id: UInt64, depth: Int = 0) -> String {
            guard depth < 8, visits.more(), let object = objects[id], [2001, 2005].contains(object.type) else { return "" }
            let text = object.message.strings(3).joined()
            // What stands at a place in the text: tables, page numbers, notes.
            func placed(_ field: Int) -> [Int: UInt64] {
                Dictionary((object.message.message(field)?.messages(1) ?? []).compactMap { entry in
                    entry.reference(2).map { (entry.int(1) ?? 0, $0) }
                }) { first, _ in first }
            }
            let attached = placed(9), notes = placed(16)
            var result = ""
            var footnotes: [String] = []
            var place = 0
            for scalar in text.unicodeScalars {
                switch scalar {
                case "\u{FFFC}":
                    if let attachment = attached[place].flatMap({ objects[$0] }) {
                        if attachment.type == 2003, let drawn = attachment.message.reference(1) {
                            let inside = drawable(drawn, depth: depth + 1)
                            if !inside.isEmpty { result += "\n\n" + inside + "\n\n" }
                        } else if let written = attachment.message.string(1) {
                            result += written
                        }
                    }
                case "\u{0E}":
                    if let note = notes[place].flatMap({ objects[$0] })?.message.reference(1) {
                        footnotes.append(storage(note, depth: depth + 1))
                        result += "[\(footnotes.count)]"
                    }
                // Page, section and column breaks, and a line's.
                case "\u{04}", "\u{05}", "\u{06}", "\u{0C}", "\u{0F}": result += "\n\n"
                case "\u{2028}", "\u{2029}", "\r", "\u{0B}": result += "\n"
                default:
                    if scalar.value >= 0x20 || scalar == "\n" || scalar == "\t" { result.unicodeScalars.append(scalar) }
                }
                place += scalar.value > 0xFFFF ? 2 : 1
            }
            result = result.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
            let listed = footnotes.enumerated().map { "[\($0.offset + 1)] \($0.element)" }
            return ([result] + listed).joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }

        private func table(_ info: Message, sheet: String) -> String {
            guard let model = info.reference(2).flatMap({ objects[$0] })?.message, let store = model.message(4) else { return "" }
            let width = model.int(7) ?? 0
            let strings = list(store.reference(4)).compactMapValues { $0.string(3) }
            let rich = list(store.reference(17)).compactMapValues { $0.reference(9) }
            let formats = list(store.reference(22)).merging(list(store.reference(11)).map { ($0.key, $0.value) }) { new, _ in new }
            let percentages = Set(formats.filter { $0.value.message(6)?.int(1) == 258 }.keys)

            let tiles = store.message(3)
            let size = min(tiles?.int(2) ?? 256, 65_536)
            var rows: [Int: [String]] = [:]
            for tile in tiles?.messages(1) ?? [] {
                guard let content = tile.reference(2).flatMap({ objects[$0] })?.message else { continue }
                let start = min(tile.int(1) ?? 0, 1_000_000) * size
                for row in content.messages(5) {
                    let isNew = !(row.data(6) ?? []).isEmpty
                    guard let cells = row.data(isNew ? 6 : 3), let places = row.data(isNew ? 7 : 4) else { continue }
                    var offsets = stride(from: places.startIndex, to: places.endIndex - 1, by: 2).map { Int(places[$0]) | Int(places[$0 + 1]) << 8 }
                    while offsets.last == 0xFFFF { offsets.removeLast() }
                    let scale = isNew && row.int(8) == 1 ? 4 : 1
                    let filled = offsets.prefix(max(width, 1)).map { offset -> String in
                        guard offset != 0xFFFF, offset * scale < cells.count else { return "" }
                        return cell(cells[(cells.startIndex + offset * scale)...], strings: strings, rich: rich, percentages: percentages)
                    }
                    if filled.contains(where: { !$0.isEmpty }) { rows[start + min(row.int(1) ?? 0, size)] = filled }
                }
            }
            let title = model.string(8) ?? ""
            let name = [sheet, title].filter { !$0.isEmpty }.joined(separator: " – ")
            let isWhole = rows.count <= SpreadsheetText.maxRowsPerSheet
            return SpreadsheetText.described(
                named: name.isEmpty ? "Table" : name, rows: rows.sorted { $0.key < $1.key }.map(\.value), label: "Table", commaGroups: false, isWhole: isWhole
            ) ?? ""
        }

        /// The strings, formats or texts that a table's cells have numbers for.
        private func list(_ id: UInt64?) -> [Int: Message] {
            guard let list = id.flatMap({ objects[$0] })?.message else { return [:] }
            let entries = list.messages(3) + list.references(4).compactMap { objects[$0] }.flatMap { $0.message.messages(3) }
            return Dictionary(entries.compactMap { entry in entry.int(1).map { ($0, entry) } }) { first, _ in first }
        }

        private func cell(_ bytes: ArraySlice<UInt8>, strings: [Int: String], rich: [Int: UInt64], percentages: Set<Int>) -> String {
            var reader = Reader(bytes)
            guard let head = reader.bytes(4) else { return "" }
            let version = head[head.startIndex]
            var number: Decimal?, double: Double?, seconds: Double?, string: Int?, richText: Int?
            var isShare = false
            let kind: UInt8
            if version >= 5 {
                kind = head[head.startIndex + 1]
                guard reader.bytes(4) != nil, let flags = reader.int32() else { return "" }
                if flags & 0x1 != 0 { number = reader.bytes(16).flatMap(IWorkText.decimal) }
                if flags & 0x2 != 0 { double = reader.double() }
                if flags & 0x4 != 0 { seconds = reader.double() }
                if flags & 0x8 != 0 { string = reader.int32() }
                if flags & 0x10 != 0 { richText = reader.int32() }
                for bit in 5...12 where flags & (1 << bit) != 0 { _ = reader.int32() }
                if flags & 0x2000 != 0, let format = reader.int32() { isShare = percentages.contains(format) }
            } else {
                // As saved until 2018.
                kind = head[head.startIndex + (version >= 4 ? 1 : 2)]
                guard let flags = reader.int32() else { return "" }
                if version > 1 { _ = reader.int32() }
                let before = flags & (version > 1 ? 0x0D8E : 0x018E)
                _ = reader.bytes(before.nonzeroBitCount * 4)
                if flags & 0x200 != 0 { richText = reader.int32() }
                _ = reader.bytes((flags & (version > 1 ? 0x3000 : 0x1000)).nonzeroBitCount * 4)
                if flags & 0x10 != 0 { string = reader.int32() }
                if flags & 0x20 != 0 { double = reader.double() }
                if flags & 0x40 != 0 { seconds = reader.double() }
            }
            switch kind {
            case 2, 10:
                guard var value = number ?? double.flatMap({ $0.isFinite ? Decimal(string: "\($0)") : nil }) else { return "" }
                if isShare { value *= 100 }
                // A third is 0.3333333333 and enough.
                return ColumnFigures.text(ColumnFigures.rounded(value, to: isShare ? 4 : 10)) + (isShare ? "%" : "")
            case 3: return string.flatMap { strings[$0] } ?? ""
            case 5: return seconds.flatMap(IWorkText.date) ?? ""
            case 6: return double.map { $0 > 0 ? "TRUE" : "FALSE" } ?? ""
            case 7: return double.flatMap { SpreadsheetText.duration(serial: $0 / 86_400) } ?? ""
            case 9: return richText.flatMap { rich[$0] }.flatMap { objects[$0] }?.message.reference(1).map { storage($0, depth: 1) } ?? ""
            default: return ""
            }
        }
    }

    private static func joined(_ parts: [String]) -> String {
        parts.filter { $0.contains { !$0.isWhitespace } }.joined(separator: "\n\n")
    }

    /// Seconds from the start of 2001 as "2024-01-05" or "2024-01-05 14:30".
    private static func date(_ seconds: Double) -> String? {
        guard abs(seconds) < 1e11 else { return nil }
        let minutes = Int((seconds / 60).rounded(.down))
        let days = Int((Double(minutes) / 1_440).rounded(.down))
        let day = SpreadsheetText.civilDate(daysSince1970: days + 11_323)
        let time = minutes - days * 1_440
        return String(format: "%04d-%02d-%02d", day.year, day.month, day.day) + (time == 0 ? "" : String(format: " %02d:%02d", time / 60, time % 60))
    }

    /// A decimal of 128 bits: a sign, a power of ten and 113 bits of digits.
    private static func decimal(_ bytes: ArraySlice<UInt8>) -> Decimal? {
        let bytes = Array(bytes)
        let power = (Int(bytes[15] & 0x7F) << 7 | Int(bytes[14] >> 1)) - 0x1820
        guard (-120...60).contains(power) else { return nil }
        var digits = Decimal(Int(bytes[14] & 1))
        for byte in bytes[..<14].reversed() { digits = digits * 256 + Decimal(Int(byte)) }
        let value = Decimal(sign: .plus, exponent: power, significand: digits)
        guard value.isFinite else { return nil }
        return bytes[15] & 0x80 != 0 ? -value : value
    }

    // MARK: - Reading bytes

    /// An .iwa file's blocks, each a 0, a length of three bytes, and Snappy
    /// without its usual checksum.
    static func unpacked(_ file: [UInt8]) -> [UInt8] {
        var result: [UInt8] = []
        var place = 0
        while place + 4 <= file.count, file[place] == 0 {
            let length = Int(file[place + 1]) | Int(file[place + 2]) << 8 | Int(file[place + 3]) << 16
            guard place + 4 + length <= file.count, let block = snappy(file[(place + 4)..<(place + 4 + length)]) else { break }
            result += block
            place += 4 + length
        }
        return result
    }

    static func snappy(_ block: ArraySlice<UInt8>) -> [UInt8]? {
        var reader = Reader(block)
        // Blocks hold 64 KB; a damaged one could say it holds anything.
        guard let size = reader.varint(), size <= 1 << 24 else { return nil }
        var result: [UInt8] = []
        result.reserveCapacity(Int(size))
        while let tag = reader.byte() {
            var length = Int(tag >> 2) + 1
            if tag & 3 == 0 {
                if length > 60 {
                    guard let extra = reader.bytes(length - 60) else { return nil }
                    length = extra.reversed().reduce(0) { $0 << 8 | Int($1) } + 1
                }
                guard let literal = reader.bytes(length) else { return nil }
                result += literal
            } else {
                let offset: Int
                switch tag & 3 {
                case 1:
                    guard let low = reader.byte() else { return nil }
                    length = Int(tag >> 2 & 7) + 4
                    offset = Int(tag >> 5) << 8 | Int(low)
                case 2:
                    guard let bytes = reader.bytes(2) else { return nil }
                    offset = bytes.reversed().reduce(0) { $0 << 8 | Int($1) }
                default:
                    guard let bytes = reader.bytes(4) else { return nil }
                    offset = bytes.reversed().reduce(0) { $0 << 8 | Int($1) }
                }
                guard offset > 0, offset <= result.count else { return nil }
                // One at a time: it may repeat what it is just writing.
                for _ in 0..<length { result.append(result[result.count - offset]) }
            }
            guard result.count <= size else { return nil }
        }
        return result.count == size ? result : nil
    }

    struct Reader {
        private let data: ArraySlice<UInt8>
        private var place: Int

        init(_ data: ArraySlice<UInt8>) {
            self.data = data
            place = data.startIndex
        }

        var isAtEnd: Bool { place >= data.endIndex }

        mutating func byte() -> UInt8? {
            guard place < data.endIndex else { return nil }
            defer { place += 1 }
            return data[place]
        }

        mutating func bytes(_ count: Int) -> ArraySlice<UInt8>? {
            guard count >= 0, count <= data.endIndex - place else { return nil }
            defer { place += count }
            return data[place..<(place + count)]
        }

        mutating func varint() -> UInt64? {
            var value: UInt64 = 0
            for shift in stride(from: UInt64(0), to: 70, by: 7) {
                guard let byte = byte() else { return nil }
                if shift < 64 { value |= UInt64(byte & 0x7F) << shift }
                if byte & 0x80 == 0 { return value }
            }
            return nil
        }

        mutating func int32() -> Int? {
            bytes(4).map { $0.reversed().reduce(0) { $0 << 8 | Int($1) } }
        }

        mutating func double() -> Double? {
            bytes(8).map { Double(bitPattern: $0.reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }) }
        }
    }

    /// A Protocol Buffers message, its fields by number.
    struct Message {
        private enum Value {
            case varint(UInt64)
            case bytes(ArraySlice<UInt8>)
        }

        private let values: [(field: Int, value: Value)]

        init(_ data: ArraySlice<UInt8>) {
            var reader = Reader(data)
            var values: [(field: Int, value: Value)] = []
            reading: while let key = reader.varint() {
                let field = Int(clamping: key >> 3)
                switch key & 7 {
                case 0:
                    guard let value = reader.varint() else { break reading }
                    values.append((field, .varint(value)))
                case 1: guard reader.bytes(8) != nil else { break reading }
                case 2:
                    guard let length = reader.varint(), let bytes = reader.bytes(Int(clamping: length)) else { break reading }
                    values.append((field, .bytes(bytes)))
                case 5: guard reader.bytes(4) != nil else { break reading }
                default: break reading
                }
            }
            self.values = values
        }

        func varint(_ field: Int) -> UInt64? {
            values.lazy.compactMap { if $0.field == field, case .varint(let value) = $0.value { value } else { nil } }.first
        }

        func int(_ field: Int) -> Int? { varint(field).map { Int(clamping: $0) } }

        private func all(_ field: Int) -> [ArraySlice<UInt8>] {
            values.compactMap { if $0.field == field, case .bytes(let bytes) = $0.value { bytes } else { nil } }
        }

        func data(_ field: Int) -> ArraySlice<UInt8>? { all(field).first }
        func strings(_ field: Int) -> [String] { all(field).map { String(decoding: $0, as: UTF8.self) } }
        func string(_ field: Int) -> String? { strings(field).first }
        func messages(_ field: Int) -> [Message] { all(field).map { Message($0) } }
        func message(_ field: Int) -> Message? { all(field).first.map { Message($0) } }
        /// The numbers of the objects a field refers to.
        func references(_ field: Int) -> [UInt64] { messages(field).compactMap { $0.varint(1) } }
        func reference(_ field: Int) -> UInt64? { references(field).first }
    }
}
