import Foundation

/// What banks give for money apps: OFX and QFX, QIF, and the camt.053 XML and MT940 of
/// European banks. Read as they are, a model got tags and codes; as a table,
/// what was spent where is added up exactly.
nonisolated enum BankFileText {
    struct Entry {
        var day = ""
        var about: [String] = []
        var category = ""
        var amount: Decimal?
    }

    struct Account {
        var name = ""
        var currency = ""
        var balances: [String] = []
        var entries: [Entry] = []
    }

    /// nil when it's none of these.
    static func text(_ raw: String, named name: String) -> String? {
        let raw = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let accounts: [Account]
        if raw.range(of: "<STMTTRN>", options: .caseInsensitive) != nil {
            accounts = ofx(raw)
        } else if raw.contains(":camt.05") || raw.range(of: #"<([A-Za-z0-9]+:)?BkToCstmr(Stmt|AcctRpt|DbtCdtNtfctn)[ >]"#, options: .regularExpression) != nil {
            accounts = camt(raw)
        } else if raw.range(of: #"(?mi)^!Type:"#, options: .regularExpression) != nil {
            accounts = qif(raw)
        } else if isMT940(raw) {
            accounts = mt940(raw)
        } else {
            return nil
        }
        let full = accounts.filter { !$0.entries.isEmpty }
        let parts = full.compactMap { account -> String? in
            let title = full.count > 1 && !account.name.isEmpty ? "\(name), \(account.name)" : name
            let hasCategories = account.entries.contains { !$0.category.isEmpty }
            var rows = [["Date", "Description"] + (hasCategories ? ["Category"] : []) + ["Money out", "Money in"]]
            for entry in account.entries {
                let amount = entry.amount.map { ColumnFigures.text($0 < 0 ? -$0 : $0) } ?? ""
                let isOut = (entry.amount ?? 0) < 0
                // The note often is the name again, or the whole of a name
                // that was cut short.
                let about = entry.about.enumerated().filter { index, words in
                    !entry.about.enumerated().contains { other, longer in
                        other != index && longer.localizedCaseInsensitiveContains(words) && (longer.count > words.count || other < index)
                    }
                }.map(\.element)
                rows.append([entry.day, about.joined(separator: ", ").replacingOccurrences(of: "|", with: "/")]
                    + (hasCategories ? [entry.category] : []) + [isOut ? amount : "", isOut ? "" : amount])
            }
            guard let table = SpreadsheetText.described(named: title, rows: rows, label: "Table", commaGroups: false) else { return nil }
            let facts = [account.name.isEmpty ? "" : "Account: \(account.name)", account.currency.isEmpty ? "" : "Currency: \(account.currency)"]
                + account.balances
            let known = facts.filter { !$0.isEmpty }.joined(separator: "\n")
            return known.isEmpty ? table : known + "\n\n" + table
        }
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }

    // MARK: - OFX

    /// Its older form is SGML: a value has no closing tag, and ends with the
    /// line or at the next tag.
    private static func ofx(_ raw: String) -> [Account] {
        blocks("STMTRS|CCSTMTRS", in: raw).map { statement in
            var account = Account(name: value("ACCTID", in: statement), currency: value("CURDEF", in: statement))
            for (tag, name) in [("LEDGERBAL", "Balance"), ("AVAILBAL", "Available")] {
                guard let balance = blocks(tag, in: statement).first, let amount = amount(value("BALAMT", in: balance)) else { continue }
                account.balances.append("\(name) on \(day(value("DTASOF", in: balance))): \(ColumnFigures.text(amount))")
            }
            account.entries = blocks("STMTTRN", in: statement).map { entry in
                var about = [value("NAME", in: entry), value("MEMO", in: entry)].filter { !$0.isEmpty }
                if about.isEmpty { about = [(value("TRNTYPE", in: entry).capitalized + " " + value("CHECKNUM", in: entry)).trimmingCharacters(in: .whitespaces)] }
                return Entry(
                    day: day(value("DTPOSTED", in: entry)), about: about,
                    amount: amount(value("TRNAMT", in: entry))
                )
            }
            return account
        }
    }

    // MARK: - camt.052, .053 and .054

    private static func camt(_ raw: String) -> [Account] {
        // Some write every tag with a prefix.
        let raw = raw.replacingOccurrences(of: #"<(/?)[A-Za-z0-9]+:(?=[A-Z])"#, with: "<$1", options: .regularExpression)
        return blocks("Stmt|Rpt|Ntfctn", in: raw).map { statement in
            let owner = blocks("Acct", in: statement).first ?? ""
            var account = Account(name: value("IBAN", in: owner), currency: value("Ccy", in: owner))
            for balance in blocks("Bal", in: statement) {
                let name = ["OPBD": "Opening balance", "CLBD": "Closing balance"][value("Cd", in: balance)]
                guard let name, let amount = amount(value("Amt", in: balance)) else { continue }
                account.balances.append("\(name) on \(value("Dt", in: balance)): \(ColumnFigures.text(value("CdtDbtInd", in: balance) == "DBIT" ? -amount : amount))")
            }
            account.entries = blocks("Ntry", in: statement).map { entry in
                let isOut = value("CdtDbtInd", in: entry) == "DBIT"
                let day = ["BookgDt", "ValDt"].lazy.compactMap { blocks($0, in: entry).first }.first ?? ""
                // The other side: who was paid, or who paid.
                var about = blocks(isOut ? "Cdtr" : "Dbtr", in: entry).prefix(3).map { value("Nm", in: $0) }
                about += blocks("Ustrd", in: entry).prefix(3).map(tidy)
                if about.allSatisfy(\.isEmpty) { about = [value("AddtlNtryInf", in: entry), value("AddtlTxInf", in: entry)] }
                return Entry(
                    day: String((value("Dt", in: day) + value("DtTm", in: day)).prefix(10)),
                    about: about.filter { !$0.isEmpty },
                    amount: amount(value("Amt", in: entry)).map { isOut ? -$0 : $0 }
                )
            }
            return account
        }
    }

    // MARK: - QIF

    private static func qif(_ raw: String) -> [Account] {
        var accounts = [Account()]
        var entry = Entry()
        var isReading = false
        var isNamingAccount = false
        for line in raw.components(separatedBy: "\n") {
            guard let code = line.first else { continue }
            let value = tidy(String(line.dropFirst()))
            if code == "!" {
                // Lists of categories and shares are in some, too.
                let type = line.dropFirst().lowercased()
                isReading = ["type:bank", "type:cash", "type:ccard", "type:oth a", "type:oth l"].contains { type.hasPrefix($0) }
                isNamingAccount = type.hasPrefix("account")
                if isReading, accounts.last?.entries.isEmpty == false { accounts.append(Account()) }
                entry = Entry()
                continue
            }
            // Before a list of entries, the account they're from.
            guard isReading else {
                if code == "N", isNamingAccount {
                    if accounts.last?.entries.isEmpty == false { accounts.append(Account()) }
                    accounts[accounts.count - 1].name = value
                }
                continue
            }
            switch code {
            // 3/14'26, and 3/14' 6 for 2006.
            case "D":
                entry.day = value.replacingOccurrences(of: #"\s*'\s*(\d)$"#, with: "/200$1", options: .regularExpression)
                    .replacingOccurrences(of: #"\s*'\s*(\d\d)$"#, with: "/20$1", options: .regularExpression)
                    .replacingOccurrences(of: #"\s*'\s*"#, with: "/", options: .regularExpression)
                    .replacingOccurrences(of: #"/\s+"#, with: "/", options: .regularExpression)
            case "T": entry.amount = amount(value)
            case "U": if entry.amount == nil { entry.amount = amount(value) }
            case "P", "M": if !value.isEmpty { entry.about.append(value) }
            case "L": entry.category = value.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            case "^":
                if entry.amount != nil { accounts[accounts.count - 1].entries.append(entry) }
                entry = Entry()
            default: break
            }
        }
        return accounts.map { account in
            var account = account
            if let days = ColumnFigures.days(in: account.entries.map(\.day)) {
                for (index, day) in days.enumerated() { account.entries[index].day = day }
            }
            return account
        }
    }

    // MARK: - Pieces

    /// What's between each of these tags and its end.
    private static func blocks(_ names: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(
            pattern: "<(\(names))(?:\\s[^>]*)?>(.*?)</\\1\\s*>", options: [.caseInsensitive, .dotMatchesLineSeparators]
        ) else { return [] }
        let source = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: source.length)).map { source.substring(with: $0.range(at: 2)) }
    }

    private static func value(_ name: String, in text: String) -> String {
        guard let found = text.range(of: "<\(name)(\\s[^>]*)?>\\s*[^<\\s][^<\\n]*", options: [.regularExpression, .caseInsensitive]),
              let end = text[found].firstIndex(of: ">") else { return "" }
        return tidy(String(text[found][text.index(after: end)...]))
    }

    private static func tidy(_ text: String) -> String {
        SpreadsheetText.decodeEntities(text).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// 20260302120000[-5:EST]
    private static func day(_ written: String) -> String {
        let digits = Array(written.prefix(8))
        guard digits.count == 8, digits.allSatisfy(\.isNumber) else { return written }
        return "\(String(digits[0..<4]))-\(String(digits[4..<6]))-\(String(digits[6...]))"
    }

    private static func amount(_ written: String) -> Decimal? {
        var plain = written.filter { $0.isNumber || ".,-".contains($0) }
        // The last of them is the decimal mark, unless three digits follow a
        // comma: 1,234 from an American bank.
        if let mark = plain.lastIndex(where: { $0 == "," || $0 == "." }) {
            let isDecimal = plain[mark] == "." || plain.distance(from: mark, to: plain.endIndex) != 4
            let whole = plain[..<mark].filter { $0 != "," && $0 != "." }
            plain = whole + (isDecimal ? "." : "") + plain[plain.index(after: mark)...]
        }
        guard plain.contains(where: \.isNumber) else { return nil }
        return Decimal(string: plain, locale: Locale(identifier: "en_US_POSIX"))
    }
}
