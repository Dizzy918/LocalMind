import Foundation

/// MT940 and MT942, what European banks give a company's bookkeeping: a
/// statement for every day, in lines like ":61:2603020302D25,00NTRFNONREF".
/// As they are, nobody finds "the rent" in them, or adds them up.
extension BankFileText {
    nonisolated static func isMT940(_ raw: String) -> Bool {
        raw.range(of: #"(?m)^:20:"#, options: .regularExpression) != nil
            && raw.range(of: #"(?m)^:61:\d{6}"#, options: .regularExpression) != nil
    }

    nonisolated static func mt940(_ raw: String) -> [Account] {
        var accounts: [Account] = []
        var places: [String: Int] = [:]
        for statement in statements(raw) {
            func balance(_ tag: String) -> (currency: String, day: String, amount: Decimal)? {
                guard let written = statement.first(where: { $0.tag.hasPrefix(tag) })?.lines.first,
                      let parts = parts(of: written, #"^([CD])(\d{6})([A-Z]{3})([\d.,]+)"#), let amount = plainAmount(parts[3]) else { return nil }
                return (parts[2], day(parts[1]), parts[0] == "D" ? -amount : amount)
            }
            let opening = balance("60"), closing = balance("62")
            let name = statement.first { $0.tag.hasPrefix("25") }?.lines.first?.trimmingCharacters(in: .whitespaces) ?? ""
            let currency = opening?.currency ?? closing?.currency ?? ""
            // One statement a day: together they are the account's.
            let place = places[name + " " + currency] ?? accounts.count
            if place == accounts.count {
                places[name + " " + currency] = place
                accounts.append(Account(name: name, currency: currency))
                if let opening { accounts[place].balances.append("Opening balance on \(opening.day): \(ColumnFigures.text(opening.amount))") }
            }
            accounts[place].entries += entries(of: statement)
            if let closing {
                accounts[place].balances.removeAll { $0.hasPrefix("Closing") }
                accounts[place].balances.append("Closing balance on \(closing.day): \(ColumnFigures.text(closing.amount))")
            }
        }
        return accounts
    }

    private typealias Field = (tag: String, lines: [String])

    private nonisolated static func statements(_ raw: String) -> [[Field]] {
        var result: [[Field]] = []
        var isOpen = false
        for line in raw.components(separatedBy: "\n") {
            if let found = parts(of: line, #"^:(\d\d[A-Z]?|NS):(.*)$"#) {
                if found[0] == "20" || result.isEmpty { result.append([]) }
                result[result.count - 1].append((found[0], [found[1]]))
                isOpen = true
            } else if line.hasPrefix("-") && line.count <= 6 || line.hasPrefix("{1:") || line.hasPrefix("-}") {
                isOpen = false
            } else if isOpen, !line.allSatisfy(\.isWhitespace), let last = result[result.count - 1].indices.last {
                result[result.count - 1][last].lines.append(line)
            }
        }
        return result
    }

    private nonisolated static func entries(of statement: [Field]) -> [Entry] {
        var entries: [Entry] = []
        var notes: [String] = []
        var spare = "", side = ""
        func finish() {
            guard !entries.isEmpty, entries[entries.count - 1].about.isEmpty else { return }
            var about = Self.about(notes)
            // Rabobank used to write who it was after the reference.
            if !side.isEmpty, !about.contains(where: { $0.localizedCaseInsensitiveContains(side) }) { about.insert(side, at: 0) }
            entries[entries.count - 1].about = about.isEmpty && !spare.isEmpty ? [spare] : about
        }
        var isReading = false
        for field in statement {
            switch field.tag {
            case "61":
                finish()
                notes = []
                isReading = false
                // The day it counts from, the day it was booked, C or D (RC
                // and RD take one back), the amount, what kind it is, and
                // the reference.
                guard let found = parts(of: field.lines[0], #"^(\d{6})\s*(\d{4})?\s*([RE]?[CD])[A-Z]?\s*(\d[\d.]*(?:,\d*)?)\s*(?:[NFS][A-Z0-9]{3})?(.*)$"#),
                      let amount = plainAmount(found[3]), amount != 0 else { continue }
                var entry = Entry()
                entry.day = booked(found[1], near: found[0])
                entry.amount = found[2] == "D" || found[2] == "RC" || found[2] == "ED" ? -amount : amount
                let reference = found[4].components(separatedBy: "//")[0].trimmingCharacters(in: .whitespaces)
                side = parts(of: reference, #"^\S+ {3,}(\S.*)$"#)?[0] ?? ""
                spare = ([reference == "NONREF" ? "" : reference] + field.lines.dropFirst())
                    .filter { !$0.isEmpty }.joined(separator: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
                entries.append(entry)
                isReading = true
            case "86" where isReading:
                notes.append(unwrapped(field.lines))
            // Sberbank's own: 15 is who, 01 to 14 what for.
            case "NS" where isReading:
                let numbered = field.lines.map { (Int($0.prefix(2)) ?? 0, String($0.dropFirst(2))) }
                let name = squeezed(numbered.filter { $0.0 == 15 }.map(\.1).joined(separator: " "))
                let purpose = squeezed(numbered.filter { (1...14).contains($0.0) && $0.1.contains(where: \.isLetter) }.map(\.1).joined(separator: " "))
                if !name.isEmpty { side = name }
                if !purpose.isEmpty { notes.append(purpose) }
            default:
                // An :86: after the closing balance is about the statement.
                finish()
                isReading = false
            }
        }
        finish()
        return entries
    }

    /// Lines are cut after 65 characters, in the middle of a word.
    private nonisolated static func unwrapped(_ lines: [String]) -> String {
        var text = ""
        for (index, line) in lines.enumerated() {
            text += line
            guard index < lines.count - 1 else { break }
            if line.count != 65, !startsField(lines[index + 1]), line.last.map({ "?>^<~".contains($0) }) != true { text += " " }
        }
        return text
    }

    private nonisolated static func startsField(_ line: String) -> Bool {
        line.range(of: #"^[?>^<~]\d\d"#, options: .regularExpression) != nil
    }

    /// Who it was with, and what for.
    private nonisolated static func about(_ notes: [String]) -> [String] {
        let note = notes.joined(separator: " ")
        // German and Polish banks number the parts: 166?00GUTSCHRIFT?20…
        if let mark = parts(of: note, #"^\s*\d{0,3}\s*([?>^<~])\d\d"#)?[0] {
            var name = "", kind = "", purpose = ""
            for piece in note.components(separatedBy: mark).dropFirst() {
                guard let number = Int(piece.prefix(2)), piece.prefix(2).count == 2 else {
                    purpose += mark + piece
                    continue
                }
                let value = String(piece.dropFirst(2))
                switch number {
                case 0: kind = value
                case 20...29, 60...63:
                    // 27 characters are a full line of it, that goes on.
                    purpose += value + (value.count >= 27 ? "" : " ")
                case 32, 33: name += value
                default: break
                }
            }
            var found = [squeezed(name), said(in: purpose)].filter { !$0.isEmpty }
            // Only a number says little.
            if !kind.isEmpty, !found.contains(where: { $0.contains(where: \.isLetter) }) { found.insert(squeezed(kind), at: 0) }
            return found.isEmpty ? [squeezed(kind)].filter { !$0.isEmpty } : found
        }
        // Dutch ones name them: /TRTP/SEPA OVERBOEKING/NAME/…/REMI/…
        let text = " " + note
        let names = "NAME|REMI|TRTP|IBAN|BIC|EREF|MARF|CSID|CNTP|ORDP|BENM|PREF|TRCD|ISDT|PURP|SVCL|RTRN|ID|ADDR|ULTB|ULTD|UCRD|UDTR"
        if let regex = try? NSRegularExpression(pattern: "/(\(names))/(.*?)(?=/(?:\(names))/|$)") {
            let source = text as NSString
            var found: [String: String] = [:]
            for match in regex.matches(in: text, range: NSRange(location: 0, length: source.length)) {
                let key = source.substring(with: match.range(at: 1))
                if found[key] == nil { found[key] = source.substring(with: match.range(at: 2)) }
            }
            if found["REMI"] != nil || found["NAME"] != nil || found["CNTP"] != nil {
                // The other side's account, its bank, its name, its town.
                let side = found["CNTP"]?.components(separatedBy: "/") ?? []
                let name = found["NAME"] ?? (side.count > 2 ? side[2] : "")
                let purpose = (found["REMI"] ?? "").replacingOccurrences(of: #"^(USTD|STRD)/+"#, with: "", options: .regularExpression)
                let result = [name, purpose].map { squeezed($0).trimmingCharacters(in: CharacterSet(charactersIn: "/ ")) }.filter { !$0.isEmpty }
                if !result.isEmpty { return result }
            }
        }
        return [squeezed(note.replacingOccurrences(of: #"^999(PN\d{4})?(?=[A-Z])"#, with: "", options: .regularExpression))].filter { !$0.isEmpty }
    }

    /// EREF+1234MREF+77SVWZ+Rent for March: the words for people come after
    /// SVWZ+, the rest is for computers.
    private nonisolated static func said(in purpose: String) -> String {
        let codes = "EREF|KREF|MREF|CRED|DEBT|COAM|OAMT|SVWZ|ABWA|ABWE|IBAN|BIC"
        guard let regex = try? NSRegularExpression(pattern: "(\(codes))\\+(.*?)(?=(?:\(codes))\\+|$)") else { return squeezed(purpose) }
        let source = purpose as NSString
        let matches = regex.matches(in: purpose, range: NSRange(location: 0, length: source.length))
        guard let first = matches.first else { return squeezed(purpose) }
        if let words = matches.first(where: { source.substring(with: $0.range(at: 1)) == "SVWZ" }) {
            return squeezed(source.substring(with: words.range(at: 2)))
        }
        let before = squeezed(source.substring(to: first.range.location))
        return before.isEmpty ? squeezed(purpose) : before
    }

    private nonisolated static func squeezed(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// 1.234,5 or 1234,
    private nonisolated static func plainAmount(_ written: String) -> Decimal? {
        let plain = written.contains(",") ? written.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".") : written
        return Decimal(string: plain.hasSuffix(".") ? String(plain.dropLast()) : plain, locale: Locale(identifier: "en_US_POSIX"))
    }

    /// 260302
    private nonisolated static func day(_ written: String) -> String {
        let digits = Array(written)
        guard digits.count == 6 else { return written }
        return "\(digits[0] >= "8" ? "19" : "20")\(String(digits[0..<2]))-\(String(digits[2..<4]))-\(String(digits[4...]))"
    }

    /// "0102", with the year of the day it counts from: one booked on
    /// January 2 can count from December 31.
    private nonisolated static func booked(_ written: String, near other: String) -> String {
        let counted = day(other)
        guard written.count == 4, let month = Int(written.prefix(2)), let date = Int(written.suffix(2)),
              (1...12).contains(month), (1...31).contains(date), let year = Int(counted.prefix(4)), let near = Int(other.dropFirst(2).prefix(2)) else { return counted }
        let shift = near - month > 6 ? 1 : month - near > 6 ? -1 : 0
        return "\(year + shift)-\(written.prefix(2))-\(written.suffix(2))"
    }

    private nonisolated static func parts(of text: String, _ pattern: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let source = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: source.length)) else { return nil }
        return (1..<match.numberOfRanges).map { match.range(at: $0).location == NSNotFound ? "" : source.substring(with: match.range(at: $0)) }
    }
}
