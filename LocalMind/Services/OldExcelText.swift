//
//  OldExcelText.swift
//  LocalMind
//
//  Excel's format from before .xlsx, which plenty of banks and accounting
//  programs still export. Many files called .xls are something else: a web
//  page with a table, tab-separated text or Excel's XML of 2003, which Excel
//  opens all the same. The real ones are records in a compound file,
//  described in Microsoft's [MS-XLS].
//

import Foundation

nonisolated enum OldExcelText {
    /// `data` isn't a zip archive, which is a .xlsx under the wrong name.
    static func text(_ data: Data, named name: String) -> String? {
        if let file = CompoundFile(data) {
            guard let book = file.stream("Workbook") ?? file.stream("Book") else { return nil }
            return workbook(book)
        }
        // From before there were several sheets, and a container for them.
        if [[0x09, 0x00], [0x09, 0x02], [0x09, 0x04], [0x09, 0x08]].contains(Array(data.prefix(2))) {
            return workbook([UInt8](data), named: name)
        }
        let start = String(decoding: data.prefix(4096).filter { $0 != 0 }, as: UTF8.self).lowercased()
        guard let text = declaredText(data, start: start) ?? DocumentImporter.decodeText(data) else { return nil }
        if start.contains("urn:schemas-microsoft-com:office:spreadsheet"), start.contains("<?xml") { return xml(text) }
        if start.contains("<html") || start.contains("<table") || start.contains("<!doctype html") { return webPage(text, named: name) }
        return SpreadsheetText.delimited(text, named: name, fileExtension: "xls")
    }

    /// Whether it takes a password to open.
    static func isPasswordProtected(_ data: Data) -> Bool {
        guard let file = CompoundFile(data), let book = file.stream("Workbook") ?? file.stream("Book") else { return false }
        var isLocked = false
        eachRecord(of: book, from: 0) { type, _, _ in
            if type == 0x2F { isLocked = true }
            return type != 0x2F && type != 0x0A
        }
        return isLocked
    }

    // MARK: - Records

    /// What's needed from the workbook's records to read its sheets.
    private struct Book {
        /// Excel 97 is 8, Excel 5 and 95 are 5.
        var version = 8
        var codePage: Int?
        var uses1904 = false
        var strings: [String] = []
        /// By the number of a cell's format.
        var kinds: [SpreadsheetText.NumberKind?] = []
        var sheets: [(name: String, start: Int)] = []
    }

    /// Each record's type, where its contents start, and how long they are,
    /// until `body` says it's enough.
    private static func eachRecord(of book: [UInt8], from start: Int, _ body: (Int, Int, Int) -> Bool) {
        var place = start
        while place + 4 <= book.count {
            let type = book.uint16(place), length = book.uint16(place + 2)
            guard place + 4 + length <= book.count, body(type, place + 4, length) else { return }
            place += 4 + length
        }
    }

    private static func workbook(_ bytes: [UInt8], named name: String = "Sheet 1") -> String? {
        var book = Book()
        var formats: [Int: String] = [:]
        var cellFormats: [Int] = []
        var stringParts: [Range<Int>] = []
        var isInStrings = false
        var isLocked = false
        var isFirst = true
        eachRecord(of: bytes, from: 0) { type, start, length in
            if type == 0x3C, isInStrings {
                stringParts.append(start..<(start + length))
                return true
            }
            isInStrings = false
            let record = bytes[start..<(start + length)]
            switch type {
            case 0x09, 0x209, 0x409, 0x809:
                if isFirst { book.version = type == 0x809 ? (record.uint16(0) >= 0x600 ? 8 : 5) : [0x09: 2, 0x209: 3][type] ?? 4 }
                isFirst = false
            case 0x0A: return book.version < 5
            case 0x2F: isLocked = true
            case 0x42: book.codePage = record.uint16(0)
            case 0x22: book.uses1904 = record.uint16(0) == 1
            case 0x1E, 0x41E:
                if book.version >= 5 {
                    formats[record.uint16(0)] = string(record.dropFirst(2), in: book, longCount: book.version == 8)
                } else {
                    formats[formats.count] = string(record.dropFirst(book.version == 4 ? 2 : 0), in: book, longCount: false)
                }
            case 0x43, 0x243, 0x443, 0xE0:
                cellFormats.append(book.version >= 5 ? record.uint16(2) : Int(record.dropFirst(1).first ?? 0))
            case 0x85 where length > 7:
                // Not charts, macros and Visual Basic.
                if record[start + 5] == 0 {
                    let name = string(record.dropFirst(6), in: book, longCount: false)
                    book.sheets.append((name, record.uint32(0)))
                }
            case 0xFC:
                isInStrings = true
                stringParts.append(start..<(start + length))
            default: break
            }
            return !isLocked
        }
        guard !isLocked else { return nil }
        book.kinds = cellFormats.map { id in
            if let code = formats[id] { return SpreadsheetText.numberKind(ofFormat: code) }
            return SpreadsheetText.numberKind(ofBuiltInFormat: id)
        }
        book.strings = sharedStrings(bytes, parts: stringParts)
        if book.version < 5 { book.sheets = [(name, 0)] }
        // An Excel 5 sheet can also stand alone.
        if book.sheets.isEmpty { book.sheets = [(name, 0)] }
        let sections = book.sheets.compactMap { sheet -> String? in
            let rows = rows(of: bytes, from: sheet.start, in: book, formats: formats)
            return SpreadsheetText.described(named: sheet.name, rows: rows, isWhole: rows.count <= SpreadsheetText.maxRowsPerSheet)
        }
        return sections.isEmpty ? nil : sections.joined(separator: "\n\n")
    }

    private static func rows(of bytes: [UInt8], from start: Int, in book: Book, formats: [Int: String]) -> [[String]] {
        var cells: [Int: [Int: String]] = [:]
        var depth = 0
        // The place of a formula whose text comes in a record of its own.
        var awaiting: (row: Int, column: Int)?
        eachRecord(of: bytes, from: start) { type, start, length in
            let record = bytes[start..<(start + length)]
            // A chart on the sheet is a sheet in the sheet.
            if [0x09, 0x209, 0x409, 0x809].contains(type) {
                depth += 1
                return true
            }
            if type == 0x0A {
                depth -= 1
                return depth > 0
            }
            guard depth == 1 else { return true }
            let row = record.uint16(0), column = record.uint16(2)
            func set(_ value: String, at column: Int) {
                if !value.isEmpty, column < 16_384 { cells[row, default: [:]][column] = value }
            }
            // Before Excel 3, three bytes on a cell's looks.
            let isOldest = book.version == 2
            func shown(_ number: Double, format: Int) -> String {
                guard number.isFinite else { return "" }
                let kind = isOldest ? formats[format].flatMap(SpreadsheetText.numberKind(ofFormat:))
                    : book.kinds.indices.contains(format) ? book.kinds[format] : nil
                return SpreadsheetText.shown(number, as: kind, uses1904: book.uses1904)
            }
            let format = isOldest ? Int(record.dropFirst(5).first ?? 0) & 0x3F : record.uint16(4)
            let value = isOldest ? 7 : 6
            switch type {
            case 0x02 where isOldest: set(shown(Double(record.uint16(7)), format: format), at: column)
            case 0x03, 0x203: set(shown(record.double(value), format: format), at: column)
            case 0x04 where isOldest: set(string(record.dropFirst(7), in: book, longCount: false), at: column)
            case 0x204, 0xD6: set(string(record.dropFirst(6), in: book, longCount: true), at: column)
            case 0xFD:
                let index = record.uint32(6)
                if book.strings.indices.contains(index) { set(book.strings[index], at: column) }
            case 0x27E: set(shown(packed(record.uint32(6)), format: format), at: column)
            case 0xBD:
                for index in 0..<max(0, (length - 6) / 6) {
                    set(shown(packed(record.uint32(6 + index * 6)), format: record.uint16(4 + index * 6)), at: column + index)
                }
            case 0x05, 0x205:
                set(logical(record.uint16(value) & 0xFF, isError: record.uint16(value) >> 8 != 0), at: column)
            case 0x06, 0x206, 0x406:
                awaiting = nil
                guard record.uint16(value + 6) == 0xFFFF else {
                    set(shown(record.double(value), format: format), at: column)
                    break
                }
                switch record.uint16(value) & 0xFF {
                case 0: awaiting = (row, column)
                case 1: set(logical(record.uint16(value + 2) & 0xFF, isError: false), at: column)
                case 2: set(logical(record.uint16(value + 2) & 0xFF, isError: true), at: column)
                default: break
                }
            case 0x07, 0x207:
                if let place = awaiting {
                    let text = string(record, in: book, longCount: !isOldest)
                    if !text.isEmpty { cells[place.row, default: [:]][place.column] = text }
                }
                awaiting = nil
            default: break
            }
            return true
        }
        return cells.sorted { $0.key < $1.key }.map { _, row in
            (0...(row.keys.max() ?? 0)).map { row[$0] ?? "" }
        }
    }

    /// A number squeezed into four bytes: the top of a double or a whole
    /// number, either perhaps in hundredths.
    private static func packed(_ bits: Int) -> Double {
        let number = bits & 2 != 0
            ? Double(Int32(truncatingIfNeeded: bits) >> 2)
            : Double(bitPattern: UInt64(bits & 0xFFFF_FFFC) << 32)
        return bits & 1 != 0 ? number / 100 : number
    }

    private static func logical(_ value: Int, isError: Bool) -> String {
        guard isError else { return value == 0 ? "FALSE" : "TRUE" }
        return [0x00: "#NULL!", 0x07: "#DIV/0!", 0x0F: "#VALUE!", 0x17: "#REF!", 0x1D: "#NAME?", 0x24: "#NUM!", 0x2A: "#N/A"][value] ?? ""
    }

    /// How many letters, then the letters: since Excel 97, after a byte that
    /// says whether they have one byte each or two.
    private static func string(_ bytes: ArraySlice<UInt8>, in book: Book, longCount: Bool) -> String {
        guard let first = bytes.first else { return "" }
        let count = longCount ? bytes.uint16(0) : Int(first)
        let rest = bytes.dropFirst(longCount ? 2 : 1)
        guard book.version == 8 else { return CompoundFile.text(rest.prefix(count), codePage: book.codePage ?? 1252) }
        guard let flags = rest.first else { return "" }
        let letters = rest.dropFirst()
        return flags & 1 != 0 ? letters.prefix(count * 2).utf16Text : String(String.UnicodeScalarView(letters.prefix(count).map { Unicode.Scalar($0) }))
    }

    /// The texts of the workbook's cells, each kept once. They run on over
    /// several records, and one cut in two starts its second half with a
    /// byte on how its letters are stored from there.
    private static func sharedStrings(_ bytes: [UInt8], parts: [Range<Int>]) -> [String] {
        guard let first = parts.first, first.count >= 8 else { return [] }
        var strings: [String] = []
        var part = 0
        var place = first.lowerBound + 8
        func atEnd() -> Bool { part >= parts.count }
        /// On to the next record when this one is used up.
        func settle() {
            while part < parts.count, place >= parts[part].upperBound {
                part += 1
                if part < parts.count { place = parts[part].lowerBound }
            }
        }
        func byte() -> Int {
            settle()
            guard !atEnd() else { return 0 }
            defer { place += 1 }
            return Int(bytes[place])
        }
        func number(_ count: Int) -> Int { (0..<count).reduce(0) { $0 | byte() << ($1 * 8) } }
        func skip(_ count: Int) {
            var left = count
            while left > 0 {
                settle()
                guard !atEnd() else { return }
                let step = min(left, parts[part].upperBound - place)
                place += step
                left -= step
            }
        }
        settle()
        while !atEnd() {
            var left = number(2)
            var isWide: Bool
            let flags = byte()
            isWide = flags & 1 != 0
            let runs = flags & 8 != 0 ? number(2) : 0
            let extra = flags & 4 != 0 ? number(4) : 0
            var units: [UInt16] = []
            while left > 0, !atEnd() {
                if place >= parts[part].upperBound {
                    settle()
                    guard !atEnd() else { break }
                    isWide = bytes[place] & 1 != 0
                    place += 1
                    continue
                }
                let room = parts[part].upperBound - place
                let count = min(left, isWide ? room / 2 : room)
                // Half a letter, in a damaged file.
                guard count > 0 else { return strings }
                for index in 0..<count {
                    units.append(isWide ? UInt16(bytes.uint16(place + index * 2)) : UInt16(bytes[place + index]))
                }
                place += count * (isWide ? 2 : 1)
                left -= count
            }
            strings.append(String(decoding: units, as: UTF16.self))
            skip(runs * 4 + extra)
            settle()
        }
        return strings
    }

    // MARK: - What only says it's Excel

    /// In the character set the page itself names.
    private static func declaredText(_ data: Data, start: String) -> String? {
        guard let match = start.range(of: #"(?:charset|encoding)\s*=\s*["']?[a-z0-9_\-]+"#, options: .regularExpression),
              let name = start[match].split(whereSeparator: { "=\"' ".contains($0) }).last, !name.hasPrefix("utf"),
              !data.prefix(200).contains(0), let encoding = DocumentImporter.encoding(named: String(name)) else { return nil }
        return String(data: data, encoding: encoding)
    }

    /// The rows of every table in the page, as one sheet.
    static func webPage(_ html: String, named name: String) -> String? {
        let html = html.replacingOccurrences(of: #"(?is)<(head|style|script)\b[^>]*>.*?</\1\s*>|<!--.*?-->"#, with: "", options: .regularExpression)
        // Closing tags may be left out: a row runs to the next one.
        let rows = pieces(of: html, startingWith: #"(?i)<tr\b[^>]*>"#, endingWith: #"(?i)</tr\s*>|</table\s*>"#).map { row in
            pieces(of: row.body, startingWith: #"(?i)<t[dh]\b[^>]*>"#, endingWith: #"(?i)</t[dh]\s*>"#).flatMap { cell -> [String] in
                let text = cell.body.replacingOccurrences(of: #"(?i)<br\s*/?>|</(p|div|li)>"#, with: " ", options: .regularExpression)
                    .replacingOccurrences(of: #"<[^>]*>"#, with: "", options: .regularExpression)
                let words = SpreadsheetText.decodeEntities(text).split(whereSeparator: \.isWhitespace).joined(separator: " ")
                let span = cell.tag.range(of: #"(?i)(?<=\bcolspan=)["']?\d+"#, options: .regularExpression).map { cell.tag[$0].filter(\.isNumber) }
                let across = span.flatMap { Int($0) } ?? 1
                return [words] + Array(repeating: "", count: min(max(across, 1), 100) - 1)
            }
        }
        return SpreadsheetText.described(named: name, rows: rows, commaGroups: false, isWhole: rows.count <= SpreadsheetText.maxRowsPerSheet)
    }

    /// What follows each match of a tag, up to its end or the next one.
    private static func pieces(of text: String, startingWith tag: String, endingWith end: String) -> [(tag: String, body: String)] {
        guard let starts = try? NSRegularExpression(pattern: tag), let ends = try? NSRegularExpression(pattern: end) else { return [] }
        let whole = text as NSString
        let found = starts.matches(in: text, range: NSRange(location: 0, length: whole.length)).map(\.range)
        return found.enumerated().map { index, range in
            let from = range.location + range.length
            let next = index + 1 < found.count ? found[index + 1].location : whole.length
            let close = ends.firstMatch(in: text, range: NSRange(location: from, length: next - from))?.range.location ?? next
            return (whole.substring(with: range), whole.substring(with: NSRange(location: from, length: close - from)))
        }
    }

    /// The XML that Excel 2002 and 2003 could save, and reports still use.
    static func xml(_ text: String) -> String? {
        // Some write every tag with a prefix.
        let text = text.replacingOccurrences(of: #"<(/?)(?:ss|s):"#, with: "<$1", options: .regularExpression)
        let sections = pieces(of: text, startingWith: #"<Worksheet\b[^>]*>"#, endingWith: "</Worksheet>").enumerated().compactMap { index, sheet -> String? in
            let rows = pieces(of: sheet.body, startingWith: #"<Row\b[^>]*[^/]>|<Row>"#, endingWith: "</Row>").map { row in
                var cells: [String] = []
                for cell in pieces(of: row.body, startingWith: #"<Cell\b[^>]*>"#, endingWith: "</Cell>") {
                    let values = SpreadsheetText.attributeValues(in: cell.tag)
                    if let place = values["ss:Index"].flatMap(Int.init), place <= 16_384 {
                        while cells.count < place - 1 { cells.append("") }
                    }
                    let data = pieces(of: cell.body, startingWith: #"<Data\b[^>]*>"#, endingWith: "</Data>").first
                    var value = SpreadsheetText.decodeEntities(
                        (data?.body ?? "").replacingOccurrences(of: #"<[^>]*>"#, with: "", options: .regularExpression)
                    )
                    switch data.flatMap({ SpreadsheetText.attributeValues(in: $0.tag)["ss:Type"] }) {
                    case "DateTime":
                        value = value.replacingOccurrences(of: #"T00:00:00(\.0+)?$"#, with: "", options: .regularExpression)
                            .replacingOccurrences(of: #"T(\d\d:\d\d)(:00)?(\.0+)?$"#, with: " $1", options: .regularExpression)
                    case "Boolean": value = value == "1" ? "TRUE" : "FALSE"
                    case "Number": value = SpreadsheetText.tidyNumber(value)
                    default: break
                    }
                    cells.append(value)
                    if let across = values["ss:MergeAcross"].flatMap(Int.init), across > 0 {
                        cells += Array(repeating: "", count: min(across, 100))
                    }
                }
                return cells
            }
            let name = SpreadsheetText.attributeValues(in: sheet.tag)["ss:Name"] ?? "Sheet \(index + 1)"
            return SpreadsheetText.described(named: name, rows: rows, isWhole: rows.count <= SpreadsheetText.maxRowsPerSheet)
        }
        return sections.isEmpty ? nil : sections.joined(separator: "\n\n")
    }
}
