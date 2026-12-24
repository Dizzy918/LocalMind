//
//  MonthNames.swift
//  LocalMind
//
//  The months as twenty-odd languages other than English write them, for
//  questions about dates and about the rows of a spreadsheet.
//

import Foundation

nonisolated enum MonthNames {
    /// Lowercase and without accents, as the names here are kept.
    static func folded(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased()
    }

    /// "In January" and so on, where the name changes: Russian, Ukrainian,
    /// Serbian, Croatian, Czech and Polish. Their dates have another form.
    private static let inMonths = [
        "январе феврале марте апреле мае июне июле августе сентябре октябре ноябре декабре",
        "січні лютому березні квітні травні червні липні серпні вересні жовтні листопаді грудні",
        "јануару фебруару марту априлу мају јуну јулу августу септембру октобру новембру децембру",
        "januaru februaru martu aprilu maju junu julu avgustu septembru oktobru novembru decembru",
        "siječnju veljači ožujku travnju svibnju lipnju srpnju kolovozu rujnu listopadu studenome prosincu",
        "lednu únoru březnu dubnu květnu červnu červenci srpnu září říjnu listopadu prosinci",
        "styczniu lutym marcu kwietniu maju czerwcu lipcu sierpniu wrześniu październiku listopadzie grudniu",
    ]

    /// Each name with its month from 1, on its own and as in a date: "май",
    /// "мая". One that's another month elsewhere is left out.
    static let elsewhere: [String: Int] = {
        var numbers: [String: Int] = [:]
        var unclear: Set<String> = []
        func add(_ names: [String]) {
            guard names.count == 12 else { return }
            for (index, name) in names.enumerated() {
                let word = folded(name)
                guard word.count >= 3, word.allSatisfy(\.isLetter) else { continue }
                if let other = numbers[word], other != index + 1 { unclear.insert(word) }
                numbers[word] = index + 1
            }
        }
        for language in ["bg", "cs", "da", "de", "el", "es", "fi", "fr", "hr", "hu", "id", "it", "nb", "nl", "pl", "pt", "ro", "ru", "sr", "sv", "tr", "uk"] {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: language)
            formatter.calendar = Calendar(identifier: .gregorian)
            let alone = formatter.standaloneMonthSymbols ?? []
            add(formatter.monthSymbols ?? [])
            add(alone)
            // "maaliskuussa", "márciusban", "τον Μάρτιο"
            switch language {
            case "fi": add(alone.map { $0 + "ssa" })
            case "hu": add(alone.map { $0 + "ban" }); add(alone.map { $0 + "ben" })
            case "el": add(alone.map { String($0.dropLast()) })
            default: break
            }
        }
        inMonths.forEach { add($0.components(separatedBy: " ")) }
        return numbers.filter { !unclear.contains($0.key) }
    }()
}
