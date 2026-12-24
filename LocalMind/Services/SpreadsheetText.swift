//
//  SpreadsheetText.swift
//  LocalMind
//
//  Spreadsheets and CSV files as text for the knowledge base and chat
//  attachments: each sheet under its name, one row per line, cells separated
//  by " | ". Excel
//  stores dates as day counts (45292 is 1 January 2024); cells formatted as
//  dates come out as dates, so a question about "March" can find them.
//

import Foundation

nonisolated enum SpreadsheetText {
    /// Rows read from one sheet. A longer sheet is cut short with a note, so
    /// one large export can't swamp the knowledge base.
    static let maxRowsPerSheet = 20_000

    // MARK: - Excel (.xlsx)

    /// `entries` maps each archive path, lowercased and without a leading
    /// slash ("xl/worksheets/sheet1.xml"), to its contents.
    static func xlsx(entries: [String: String]) -> String? {
        // Some exporters write every tag with a prefix ("<x:row>"), which is
        // the same document but matched nothing here.
        let entries = entries.mapValues { xml in
            xml.contains("<x:")
                ? xml.replacingOccurrences(of: "<x:", with: "<").replacingOccurrences(of: "</x:", with: "</")
                : xml
        }
        let sharedStrings = entries["xl/sharedstrings.xml"].map(sharedStringTable) ?? []
        let formats = entries["xl/styles.xml"].map(numberKinds) ?? [:]
        let workbook = entries["xl/workbook.xml"] ?? ""
        let uses1904 = Pattern.date1904.firstMatch(in: workbook) != nil
        var sections: [String] = []
        for sheet in orderedSheets(entries: entries, workbook: workbook) {
            let rows = xlsxRows(sheet.xml, sharedStrings: sharedStrings, numberKinds: formats, uses1904: uses1904)
            if let text = described(named: sheet.name, rows: rows, isWhole: rows.count <= maxRowsPerSheet * 2) {
                sections.append(text)
            }
        }
        return sections.isEmpty ? nil : sections.joined(separator: "\n\n")
    }

    /// The worksheets in the workbook's tab order, with their names. Falls
    /// back to the worksheet files in name order when the workbook can't be
    /// read.
    private static func orderedSheets(entries: [String: String], workbook: String) -> [(name: String, xml: String)] {
        // Relationship id → worksheet path.
        var targets: [String: String] = [:]
        for match in Pattern.relationship.matches(in: entries["xl/_rels/workbook.xml.rels"] ?? "") {
            let values = attributeValues(in: match[0] ?? "")
            guard let id = values["Id"], let target = values["Target"] else { continue }
            let path = target.hasPrefix("/") ? String(target.dropFirst()) : "xl/" + target
            targets[id] = path.lowercased()
        }
        var sheets: [(name: String, xml: String)] = []
        for match in Pattern.sheet.matches(in: workbook) {
            let values = attributeValues(in: match[0] ?? "")
            guard let id = values.first(where: { $0.key.hasSuffix(":id") })?.value,
                  let path = targets[id], let xml = entries[path] else { continue }
            sheets.append((values["name"] ?? "Sheet \(sheets.count + 1)", xml))
        }
        if !sheets.isEmpty { return sheets }
        return entries.keys
            .filter { $0.hasPrefix("xl/worksheets/") && $0.hasSuffix(".xml") }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .enumerated()
            .map { (name: "Sheet \($0.offset + 1)", xml: entries[$0.element] ?? "") }
    }

    /// The shared string table: cells of type "s" hold an index into it.
    static func sharedStringTable(_ xml: String) -> [String] {
        Pattern.sharedString.matches(in: xml).map { match in
            guard let body = match[1] else { return "" }
            return runText(body)
        }
    }

    /// The text of `<t>` runs, without phonetic guides (`<rPh>`), which
    /// repeat Japanese text in another script.
    private static func runText(_ xml: String) -> String {
        let visible = xml.replacingOccurrences(of: #"(?s)<rPh\b.*?</rPh>"#, with: "", options: .regularExpression)
        return Pattern.textRun.matches(in: visible)
            .map { unescapedOOXML(decodeEntities($0[1] ?? "")) }
            .joined()
    }

    /// How a cell format shows its number, where that changes the text: a
    /// date is stored as a day count and a percentage as a fraction.
    enum NumberKind: Equatable, Sendable {
        case date
        case percent
        /// Elapsed time ("[h]:mm"), which runs past 24 hours.
        case duration
    }

    /// The cell formats (`s` on a cell, an index into cellXfs) that show a
    /// date, a time or a percentage.
    static func numberKinds(_ stylesXML: String) -> [Int: NumberKind] {
        var customFormats: [Int: NumberKind] = [:]
        for match in Pattern.numberFormat.matches(in: stylesXML) {
            let values = attributeValues(in: match[0] ?? "")
            guard let id = values["numFmtId"].flatMap(Int.init), let code = values["formatCode"] else { continue }
            customFormats[id] = numberKind(ofFormat: code)
        }
        guard let cellFormats = Pattern.cellFormats.firstMatch(in: stylesXML)?[1] else { return [:] }
        var result: [Int: NumberKind] = [:]
        for (index, match) in Pattern.cellFormat.matches(in: cellFormats).enumerated() {
            guard let id = attributeValues(in: match[0] ?? "")["numFmtId"].flatMap(Int.init) else { continue }
            result[index] = customFormats[id] ?? numberKind(ofBuiltInFormat: id)
        }
        return result
    }

    static func numberKind(ofFormat code: String) -> NumberKind? {
        isDurationFormat(code) ? .duration : isDateFormat(code) ? .date : isPercentFormat(code) ? .percent : nil
    }

    /// Excel's own formats, which a file only refers to by number.
    static func numberKind(ofBuiltInFormat id: Int) -> NumberKind? {
        switch id {
        case 9, 10: .percent
        case 46: .duration
        // The last two ranges are for Chinese, Japanese and Korean.
        case 14...22, 45, 47, 27...36, 50...58: .date
        default: nil
        }
    }

    /// A cell's number as it's shown.
    static func shown(_ number: Double, as kind: NumberKind?, uses1904: Bool) -> String {
        switch kind {
        case .date: if let date = excelDate(serial: number, uses1904: uses1904) { return date }
        case .duration: if let elapsed = duration(serial: number) { return elapsed }
        case .percent: return String(format: "%.15g", number * 100) + "%"
        case nil: break
        }
        return String(format: "%.15g", number)
    }

    /// Indexes of the cell formats that show a date or time.
    static func dateStyleIndices(_ stylesXML: String) -> Set<Int> {
        Set(numberKinds(stylesXML).filter { $0.value == .date || $0.value == .duration }.keys)
    }

    /// Whether a number format code shows a percentage ("0.0%"), not
    /// counting a % in quoted text.
    static func isPercentFormat(_ code: String) -> Bool {
        formatCodeWithoutLiterals(code).contains("%")
    }

    private static func formatCodeWithoutLiterals(_ code: String) -> String {
        var stripped = code.replacingOccurrences(of: #""[^"]*""#, with: "", options: .regularExpression)
        stripped = stripped.replacingOccurrences(of: #"\[[^\]]*\]"#, with: "", options: .regularExpression)
        // Escaped characters, and the ones after "_" and "*", which stand
        // for a space of that width and a fill.
        return stripped.replacingOccurrences(of: #"[\\_*]."#, with: "", options: .regularExpression)
    }

    /// Whether a number format code shows elapsed time: hours, minutes or
    /// seconds in square brackets.
    static func isDurationFormat(_ code: String) -> Bool {
        code.replacingOccurrences(of: #""[^"]*""#, with: "", options: .regularExpression)
            .range(of: #"(?i)\[(h+|m+|s+)\]"#, options: .regularExpression) != nil
    }

    /// Elapsed time as "40:00:00". It was read as a date, so a 40-hour week
    /// came out as "1899-12-31 16:00".
    static func duration(serial: Double) -> String? {
        guard abs(serial) < 2_958_466 else { return nil }
        let seconds = Int((abs(serial) * 86_400).rounded())
        return (serial < 0 && seconds > 0 ? "-" : "")
            + "\(seconds / 3600):\(padded(seconds / 60 % 60, 2)):\(padded(seconds % 60, 2))"
    }

    /// Whether a number format code shows a date or time ("yyyy-mm-dd",
    /// "d mmm", "h:mm"). Quoted text, [colour] and [$-locale] sections and
    /// escaped characters don't count.
    static func isDateFormat(_ code: String) -> Bool {
        formatCodeWithoutLiterals(code).lowercased().contains { "ydmhs".contains($0) }
    }

    private static func xlsxRows(_ xml: String, sharedStrings: [String], numberKinds: [Int: NumberKind], uses1904: Bool) -> [[String]] {
        var rows: [[String]] = []
        for row in Pattern.row.matches(in: xml) {
            guard let body = row[1] else { continue }
            var cells: [String] = []
            for cell in Pattern.cell.matches(in: body) {
                let values = attributeValues(in: cell[1] ?? "")
                let value = cellValue(
                    cell[2] ?? "",
                    type: values["t"],
                    kind: values["s"].flatMap(Int.init).flatMap { numberKinds[$0] },
                    sharedStrings: sharedStrings,
                    uses1904: uses1904
                )
                guard !value.isEmpty else { continue }
                // Cells carry their reference ("C7"); empty ones are often
                // left out, so place each in its own column.
                let column = values["r"].flatMap(columnIndex) ?? cells.count
                if column >= cells.count {
                    cells += Array(repeating: "", count: column - cells.count + 1)
                }
                cells[column] = value
            }
            rows.append(cells)
            if rows.count > maxRowsPerSheet * 2 { break }
        }
        return rows
    }

    private static func cellValue(_ body: String, type: String?, kind: NumberKind?, sharedStrings: [String], uses1904: Bool) -> String {
        if type == "inlineStr" {
            return runText(body)
        }
        let raw = decodeEntities(Pattern.value.firstMatch(in: body)?[1] ?? "")
        switch type {
        case "s":
            guard let index = Int(raw.trimmingCharacters(in: .whitespaces)), sharedStrings.indices.contains(index) else { return "" }
            return sharedStrings[index]
        case "b":
            return raw == "1" ? "TRUE" : raw == "0" ? "FALSE" : raw
        case "str", "e", "d":
            return unescapedOOXML(raw)
        default:
            if let kind, let number = Double(raw) { return shown(number, as: kind, uses1904: uses1904) }
            return tidyNumber(raw)
        }
    }

    /// Column index of a cell reference: "A1" → 0, "AB12" → 27.
    static func columnIndex(_ reference: String) -> Int? {
        var index = 0
        var letters = 0
        for scalar in reference.unicodeScalars {
            let value = scalar.value
            guard (65...90).contains(value) || (97...122).contains(value) else { break }
            index = index * 26 + Int((value & ~0x20) - 64)
            letters += 1
            if letters > 3 { return nil }
        }
        return letters == 0 ? nil : index - 1
    }

    /// Floating-point noise trimmed: Excel writes 0.1 + 0.2 as
    /// 0.30000000000000004.
    static func tidyNumber(_ raw: String) -> String {
        guard raw.filter(\.isNumber).count > 15, let number = Double(raw) else { return raw }
        return String(format: "%.15g", number)
    }

    /// An Excel date serial as "2024-01-05", "2024-01-05 14:30" or, for a
    /// time alone, "14:30". nil when the number is no plausible date.
    static func excelDate(serial: Double, uses1904: Bool) -> String? {
        // Up to 31 December 9999, the last day Excel shows.
        guard serial >= 0, serial < 2_958_466 else { return nil }
        // Day 0 of the 1904 system is day 1462 of the 1900 system.
        let totalSeconds = Int(((uses1904 ? serial + 1462 : serial) * 86_400).rounded())
        let secondsOfDay = totalSeconds % 86_400
        // Day 25569 is 1 January 1970.
        let civil = civilDate(daysSince1970: totalSeconds / 86_400 - 25_569)
        let date = "\(padded(civil.year, 4))-\(padded(civil.month, 2))-\(padded(civil.day, 2))"
        var time = "\(padded(secondsOfDay / 3600, 2)):\(padded(secondsOfDay / 60 % 60, 2))"
        if secondsOfDay % 60 != 0 { time += ":\(padded(secondsOfDay % 60, 2))" }
        if serial < 1 { return time }
        return secondsOfDay == 0 ? date : "\(date) \(time)"
    }

    /// Gregorian year, month and day of a day count since 1 January 1970
    /// (Howard Hinnant's civil_from_days).
    static func civilDate(daysSince1970: Int) -> (year: Int, month: Int, day: Int) {
        let z = daysSince1970 + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let dayOfEra = z - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let shiftedMonth = (5 * dayOfYear + 2) / 153
        let day = dayOfYear - (153 * shiftedMonth + 2) / 5 + 1
        let month = shiftedMonth < 10 ? shiftedMonth + 3 : shiftedMonth - 9
        return (yearOfEra + era * 400 + (month <= 2 ? 1 : 0), month, day)
    }

    private static func padded(_ number: Int, _ width: Int) -> String {
        let digits = String(number)
        return String(repeating: "0", count: max(0, width - digits.count)) + digits
    }

    /// OOXML writes control characters as `_x000D_`; line breaks inside a
    /// cell become spaces when the row is joined.
    private static func unescapedOOXML(_ text: String) -> String {
        guard text.contains("_x00") else { return text }
        return text
            .replacingOccurrences(of: "_x000D_", with: "")
            .replacingOccurrences(of: "_x000A_", with: "\n")
            .replacingOccurrences(of: "_x0009_", with: " ")
    }

    // MARK: - CSV and TSV

    /// A CSV or TSV file as a table under `name`; nil when it holds no
    /// values. Long files repeat their header row like long sheets.
    static func delimited(_ text: String, named name: String, fileExtension: String) -> String? {
        // A first line of only "sep=;" tells Excel the separator. It was
        // taken for the header row, and repeated in place of the column names.
        var text = text
        if let firstLine = text.split(maxSplits: 1, omittingEmptySubsequences: false, whereSeparator: \.isNewline).first,
           firstLine.lowercased().hasPrefix("sep="), firstLine.count == 5, let named = firstLine.last {
            text = String(text.dropFirst(6))
            return described(named: name, rows: delimitedRows(text, separator: named), label: "Table", commaGroups: named == ",")
        }
        let fieldSeparator = separator(for: text, fileExtension: fileExtension)
        return described(named: name, rows: delimitedRows(text, separator: fieldSeparator), label: "Table", commaGroups: fieldSeparator == ",")
    }

    /// The field separator: a tab for .tsv; otherwise whichever of comma,
    /// semicolon (Excel's CSV where the decimal mark is a comma) and tab the
    /// first line that has any uses most, not counting any inside quotes. A
    /// title above the table has none, and says nothing about the rest.
    static func separator(for text: String, fileExtension: String) -> Character {
        if fileExtension.lowercased() == "tsv" { return "\t" }
        var inQuotes = false
        var commas = 0, semicolons = 0, tabs = 0
        for character in text.prefix(20_000) {
            if character == "\"" { inQuotes.toggle() }
            if inQuotes { continue }
            switch character {
            case ",": commas += 1
            case ";": semicolons += 1
            case "\t": tabs += 1
            case _ where character.isNewline && commas + semicolons + tabs > 0:
                if tabs > commas && tabs > semicolons { return "\t" }
                return semicolons > commas ? ";" : ","
            default: break
            }
        }
        if tabs > commas && tabs > semicolons { return "\t" }
        return semicolons > commas ? ";" : ","
    }

    /// Rows of delimited text, as RFC 4180 reads them: a quoted field may
    /// hold the separator, line breaks and doubled quotes. A quote that never
    /// closes, as in text exported without escaping, is only a character: it
    /// took the rest of the file into one cell.
    static func delimitedRows(_ text: String, separator: Character) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        var index = text.startIndex
        // Where the open quote was, to go back to if nothing closes it.
        var opened: (index: String.Index, row: [String], rows: Int)?
        var unclosed = 0
        while true {
            if index == text.endIndex {
                guard inQuotes, let start = opened else { break }
                index = start.index
                row = start.row
                rows.removeLast(rows.count - start.rows)
                field = "\""
                inQuotes = false
                unclosed += 1
                continue
            }
            let character = text[index]
            index = text.index(after: index)
            if inQuotes {
                if character == "\"" {
                    if index < text.endIndex, text[index] == "\"" {
                        field.append("\"")
                        index = text.index(after: index)
                    } else {
                        inQuotes = false
                    }
                } else {
                    field.append(character)
                }
            } else if character == "\"", unclosed < 20, field.allSatisfy({ $0 == " " }) {
                // Spaces after the comma too: 1, "Sofia, Bulgaria".
                field = ""
                inQuotes = true
                opened = (index, row, rows.count)
            } else if character == separator {
                row.append(field)
                field = ""
            } else if character.isNewline {
                row.append(field)
                rows.append(row)
                row = []
                field = ""
            } else {
                field.append(character)
            }
        }
        if !field.isEmpty || !row.isEmpty {
            row.append(field)
            rows.append(row)
        }
        return rows
    }

    // MARK: - OpenDocument (.ods)

    /// The text of an OpenDocument spreadsheet's content.xml. Cells hold
    /// their text as displayed, dates included.
    static func ods(content: String) -> String? {
        // Comments attached to cells aren't the cells' values.
        let body = content.replacingOccurrences(
            of: #"(?s)<office:annotation\b.*?</office:annotation>"#, with: "", options: .regularExpression
        )
        var sections: [String] = []
        for table in Pattern.odsTable.matches(in: body) {
            let name = attributeValues(in: table[1] ?? "")["table:name"] ?? "Sheet \(sections.count + 1)"
            var rows: [[String]] = []
            for row in Pattern.odsRow.matches(in: table[2] ?? "") {
                var cells: [String] = []
                var blanks = 0
                for cell in Pattern.odsCell.matches(in: row[1] ?? "") {
                    let text = odsCellText(cell[2] ?? "")
                    let repeated = attributeValues(in: cell[1] ?? "")["table:number-columns-repeated"].flatMap(Int.init) ?? 1
                    // Sheets pad every row out to the last column with one
                    // empty cell "repeated" a thousand times: blanks count
                    // only once something follows them.
                    if text.isEmpty {
                        blanks = min(blanks + max(1, repeated), 1024)
                        continue
                    }
                    cells += Array(repeating: "", count: blanks) + Array(repeating: text, count: max(1, min(repeated, 64)))
                    blanks = 0
                }
                rows.append(cells)
                if rows.count > maxRowsPerSheet * 2 { break }
            }
            if let text = described(named: name, rows: rows, isWhole: rows.count <= maxRowsPerSheet * 2) {
                sections.append(text)
            }
        }
        return sections.isEmpty ? nil : sections.joined(separator: "\n\n")
    }

    private static func odsCellText(_ xml: String) -> String {
        guard !xml.isEmpty else { return "" }
        var text = xml.replacingOccurrences(of: #"<text:(s|tab|line-break)\b[^>]*/>"#, with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: "</text:p>", with: "\n")
        text = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        return decodeEntities(text)
    }

    // MARK: - Shared

    /// Characters of rows per block. The knowledge base retrieves passages
    /// of about 700 characters, so each block, with its heading and header
    /// row, comes back whole.
    static let blockCharacters = 600

    /// A sheet's rows under its name, after the totals of its number columns.
    /// They come first because the end of a long file may not fit the model.
    static func described(named name: String, rows: [[String]], label: String = "Sheet", commaGroups: Bool = true, isWhole: Bool = true) -> String? {
        let (above, rows) = TableShape.arranged(rows)
        guard let text = section(named: name, rows: rows, label: label) else { return nil }
        let top = above.isEmpty ? "" : "Above \(name):\n" + above.joined(separator: "\n") + "\n\n"
        // A sheet that wasn't read to its end has no totals to give.
        guard isWhole else { return top + text }
        let figures = ColumnFigures.lines(rows: rows, commaGroups: commaGroups)
        guard !figures.isEmpty else { return top + text }
        return top + "## Totals of \(name)\n" + figures.joined(separator: "\n") + "\n\n" + text
    }

    /// A document's text, its tables of figures with their totals before them
    /// as a spreadsheet's have. Its rows are the lines with "|" between cells.
    static func addingFigures(toTablesIn text: String) -> String {
        guard text.contains("| ") else { return text }
        let lines = text.components(separatedBy: "\n")
        var tables: [Range<Int>] = []
        for (index, line) in lines.enumerated() where line.contains("| ") {
            if tables.last?.upperBound == index {
                tables[tables.count - 1] = tables[tables.count - 1].lowerBound..<(index + 1)
            } else {
                tables.append(index..<(index + 1))
            }
        }
        var result: [String] = []
        var place = 0
        var number = 0
        for (index, table) in tables.enumerated() {
            result += lines[place..<table.lowerBound]
            place = table.upperBound
            // One line between two of them may be a row with a single cell,
            // and neither then is the whole table.
            let isWhole = (index == 0 || table.lowerBound - tables[index - 1].upperBound > 1)
                && (index == tables.count - 1 || tables[index + 1].lowerBound - table.upperBound > 1)
            let rows = lines[table].map { line in
                line.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            }
            if isWhole, !ColumnFigures.lines(rows: rows, commaGroups: false).isEmpty,
               let described = described(named: "Table \(number + 1)", rows: rows, label: "Table", commaGroups: false) {
                number += 1
                if result.last?.isEmpty == false { result.append("") }
                result += [described, ""]
            } else {
                result += lines[table]
            }
        }
        result += lines[place...]
        return result.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A sheet's rows as lines under its name; nil when it has no values.
    /// A long sheet is cut into blocks, each starting again with the sheet's
    /// name and its first row: a passage from row 300 is no use without the
    /// column names.
    static func section(named name: String, rows: [[String]], label: String = "Sheet") -> String? {
        var lines: [String] = []
        var skipped = 0
        for row in rows {
            var cells = row.map {
                $0.components(separatedBy: .newlines)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
            }
            while cells.last?.isEmpty == true { cells.removeLast() }
            guard !cells.isEmpty else { continue }
            if lines.count < maxRowsPerSheet {
                lines.append(cells.joined(separator: " | "))
            } else {
                skipped += 1
            }
        }
        guard let header = lines.first else { return nil }
        if skipped > 0 { lines.append("… more rows not imported") }

        var blocks: [[String]] = []
        var current: [String] = []
        var length = 0
        for line in lines.dropFirst() {
            if !current.isEmpty, length + line.count > blockCharacters {
                blocks.append(current)
                current = []
                length = 0
            }
            current.append(line)
            length += line.count + 1
        }
        if !current.isEmpty || blocks.isEmpty { blocks.append(current) }

        return blocks.enumerated().map { index, block in
            let heading = index == 0 ? "## \(label): \(name)" : "## \(label): \(name) (continued)"
            return ([heading, header] + block).joined(separator: "\n")
        }
        .joined(separator: "\n\n")
    }

    /// The attributes of a start tag, values unescaped.
    static func attributeValues(in tag: String) -> [String: String] {
        var result: [String: String] = [:]
        for match in Pattern.attribute.matches(in: tag) {
            guard let name = match[1] else { continue }
            result[name] = decodeEntities(match[2] ?? match[3] ?? "")
        }
        return result
    }

    /// XML character references and the five predefined entities.
    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = ""
        var rest = text[...]
        while let ampersand = rest.firstIndex(of: "&") {
            result += rest[..<ampersand]
            rest = rest[ampersand...]
            if let semicolon = rest.prefix(12).firstIndex(of: ";"),
               let character = entity(String(rest[rest.index(after: rest.startIndex)..<semicolon])) {
                result += character
                rest = rest[rest.index(after: semicolon)...]
            } else {
                result += "&"
                rest = rest.dropFirst()
            }
        }
        return result + rest
    }

    private static func entity(_ name: String) -> String? {
        switch name {
        case "amp": return "&"
        case "lt": return "<"
        case "gt": return ">"
        case "quot": return "\""
        case "apos": return "'"
        default:
            let number: UInt32?
            if name.hasPrefix("#x") || name.hasPrefix("#X") {
                number = UInt32(name.dropFirst(2), radix: 16)
            } else if name.hasPrefix("#") {
                number = UInt32(name.dropFirst())
            } else {
                number = nil
            }
            return number.flatMap { Unicode.Scalar($0) }.map { String(Character($0)) }
        }
    }
}

/// A compiled regular expression whose matches come back as capture groups
/// (index 0: the whole match; nil: a group that didn't take part).
/// NSRegularExpression is immutable and safe to share between threads.
nonisolated private struct Pattern: @unchecked Sendable {
    private let regex: NSRegularExpression?

    init(_ pattern: String) {
        regex = try? NSRegularExpression(pattern: pattern)
    }

    func matches(in text: String) -> [[String?]] {
        guard let regex, !text.isEmpty else { return [] }
        let string = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: string.length)).map { match in
            (0..<match.numberOfRanges).map { index in
                let range = match.range(at: index)
                return range.location == NSNotFound ? nil : string.substring(with: range)
            }
        }
    }

    func firstMatch(in text: String) -> [String?]? {
        guard let regex, !text.isEmpty else { return nil }
        let string = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: string.length)) else { return nil }
        return (0..<match.numberOfRanges).map { index in
            let range = match.range(at: index)
            return range.location == NSNotFound ? nil : string.substring(with: range)
        }
    }

    static let attribute = Pattern(#"([A-Za-z_][\w:.-]*)\s*=\s*(?:"([^"]*)"|'([^']*)')"#)
    static let date1904 = Pattern(#"<workbookPr\b[^>]*\bdate1904\s*=\s*["'](?:1|true)["']"#)
    static let relationship = Pattern(#"<Relationship\b[^>]*>"#)
    static let sheet = Pattern(#"<sheet\b[^>]*>"#)
    static let sharedString = Pattern(#"(?s)<si\b[^>]*?(?:/>|>(.*?)</si>)"#)
    static let textRun = Pattern(#"(?s)<t\b[^>]*?(?:/>|>(.*?)</t>)"#)
    static let numberFormat = Pattern(#"<numFmt\b[^>]*>"#)
    static let cellFormats = Pattern(#"(?s)<cellXfs\b[^>]*>(.*?)</cellXfs>"#)
    static let cellFormat = Pattern(#"<xf\b[^>]*>"#)
    static let row = Pattern(#"(?s)<row\b[^>]*?(?:/>|>(.*?)</row>)"#)
    static let cell = Pattern(#"(?s)<c\b([^>]*?)(?:/>|>(.*?)</c>)"#)
    static let value = Pattern(#"(?s)<v\b[^>]*>(.*?)</v>"#)
    static let odsTable = Pattern(#"(?s)<table:table(\s[^>]*)?>(.*?)</table:table>"#)
    static let odsRow = Pattern(#"(?s)<table:table-row\b[^>]*?(?:/>|>(.*?)</table:table-row>)"#)
    static let odsCell = Pattern(#"(?s)<table:(?:covered-)?table-cell\b([^>]*?)(?:/>|>(.*?)</table:(?:covered-)?table-cell>)"#)
}
