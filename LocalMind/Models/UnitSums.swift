//
//  UnitSums.swift
//  LocalMind
//
//  "72 °F in Celsius", "26.2 miles to km" and "how many grams are in 3
//  pounds?", worked out from the units' definitions rather than remembered
//  by a model as a number that is about right.
//

import Foundation

nonisolated enum UnitSums {
    private enum Kind { case length, weight, volume, area, speed, temperature }

    private struct Unit {
        let name: String
        let kind: Kind
        /// How many of the kind's basic unit it is: metres, grams, litres,
        /// square metres or metres an hour.
        let size: Decimal
        let words: [String]
    }

    private static func size(_ text: String) -> Decimal { Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")) ?? 0 }

    private static let units: [Unit] = [
        Unit(name: "mm", kind: .length, size: size("0.001"), words: ["mm", "millimeter", "millimetre"]),
        Unit(name: "cm", kind: .length, size: size("0.01"), words: ["cm", "centimeter", "centimetre"]),
        Unit(name: "m", kind: .length, size: 1, words: ["m", "meter", "metre"]),
        Unit(name: "km", kind: .length, size: 1000, words: ["km", "kilometer", "kilometre"]),
        Unit(name: "inches", kind: .length, size: size("0.0254"), words: ["inch", "inche"]),
        Unit(name: "feet", kind: .length, size: size("0.3048"), words: ["ft", "foot", "feet"]),
        Unit(name: "yards", kind: .length, size: size("0.9144"), words: ["yd", "yard"]),
        Unit(name: "miles", kind: .length, size: size("1609.344"), words: ["mi", "mile"]),
        Unit(name: "mg", kind: .weight, size: size("0.001"), words: ["mg", "milligram"]),
        Unit(name: "g", kind: .weight, size: 1, words: ["g", "gram", "gramme"]),
        Unit(name: "kg", kind: .weight, size: 1000, words: ["kg", "kilo", "kilogram"]),
        Unit(name: "ounces", kind: .weight, size: size("28.349523125"), words: ["oz", "ounce"]),
        Unit(name: "pounds", kind: .weight, size: size("453.59237"), words: ["lb", "pound"]),
        Unit(name: "stone", kind: .weight, size: size("6350.29318"), words: ["stone"]),
        Unit(name: "ml", kind: .volume, size: size("0.001"), words: ["ml", "milliliter", "millilitre"]),
        Unit(name: "litres", kind: .volume, size: 1, words: ["l", "liter", "litre"]),
        Unit(name: "US cups", kind: .volume, size: size("0.2365882365"), words: ["cup", "us cup"]),
        Unit(name: "US fluid ounces", kind: .volume, size: size("0.0295735295625"), words: ["fl oz", "fluid ounce"]),
        Unit(name: "US gallons", kind: .volume, size: size("3.785411784"), words: ["gal", "gallon", "us gallon"]),
        Unit(name: "US tablespoons", kind: .volume, size: size("0.01478676478125"), words: ["tbsp", "tablespoon"]),
        Unit(name: "US teaspoons", kind: .volume, size: size("0.00492892159375"), words: ["tsp", "teaspoon"]),
        Unit(name: "square metres", kind: .area, size: 1, words: ["m2", "m²", "sqm", "sq m", "square meter", "square metre"]),
        Unit(name: "square feet", kind: .area, size: size("0.09290304"), words: ["ft2", "ft²", "sqft", "sq ft", "square foot", "square feet"]),
        Unit(name: "acres", kind: .area, size: size("4046.8564224"), words: ["acre"]),
        Unit(name: "hectares", kind: .area, size: 10_000, words: ["ha", "hectare"]),
        Unit(name: "km/h", kind: .speed, size: 1000, words: ["km/h", "kmh", "kph", "kilometers per hour", "kilometres per hour"]),
        Unit(name: "mph", kind: .speed, size: size("1609.344"), words: ["mph", "miles per hour"]),
        Unit(name: "°C", kind: .temperature, size: 1, words: ["c", "°c", "celsius", "degrees c", "degrees celsius", "centigrade"]),
        Unit(name: "°F", kind: .temperature, size: 1, words: ["f", "°f", "fahrenheit", "degrees f", "degrees fahrenheit"]),
    ]

    private static let byWord: [String: Unit] = {
        var result: [String: Unit] = [:]
        for unit in units {
            for word in unit.words {
                result[word] = unit
                if word.count > 2 || word == "lb" || word == "mi" { result[word + "s"] = unit }
            }
        }
        return result
    }()

    private static let unitPattern = "(" + byWord.keys.sorted { ($0.count, $0) > ($1.count, $1) }
        .map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|") + ")"
    private static let amount = #"(-?\d[\d,]*(?:\.\d+)?)"#

    /// "5 miles in km", "convert 72°F to celsius".
    private static let conversion = try? NSRegularExpression(
        pattern: #"(?<![\w.,/$€£-])\#(amount)\s?\#(unitPattern)\s+(?:in|to|into|as)\s+\#(unitPattern)(?![\w/²])"#, options: .caseInsensitive
    )
    /// "how many cups are in 2 litres", "how many grams in a pound".
    private static let count = try? NSRegularExpression(
        pattern: #"\bhow (?:many|much) \#(unitPattern) (?:is|are|are there|make|make up)?\s*(?:in\s+)?(?:\#(amount)|an?|one)\s?\#(unitPattern)(?![\w/²])"#,
        options: .caseInsensitive
    )

    /// What the units are called elsewhere. Not a German Pfund or a French
    /// livre, which are half a kilo to some and a pound to others.
    private static let elsewhere: [String: Unit] = {
        let names: [String: String] = [
            "mm": "мм|милиметър|милиметра|миллиметр|миллиметра|миллиметров|millimètre|milímetro|millimetro|milimetr",
            "cm": "см|сантиметър|сантиметра|сантиметри|сантиметр|сантиметров|сантиметрах|сантиметры|zentimeter|centimètre|centímetro|centimetro|centymetry|centymetrów|centimetri",
            "m": "м|метър|метра|метри|метр|метров|метрах|метры|mètre|metro|metri|metros|metry|metrów",
            "km": "км|километър|километра|километри|километр|километров|километрах|километры|kilomètre|kilómetro|quilômetro|quilómetro|chilometro|chilometri|kilometry|kilometrów|kilometrach|kilometri",
            "inch": "инч|инча|инча|инчове|дюйм|дюйма|дюймов|дюймах|дюймы|zoll|pouce|pulgada|polegada|pollice|pollici|cale|cali|calach|tum|tommer",
            "ft": "фут|фута|футове|футов|футах|футы|fuß|fuss|pied|pies|piede|piedi|pés|stopy|stóp|stopach|voet|fot|fod",
            "yd": "ярд|ярда|ярдове|ярдов|ярдах|ярды|yarda|jarda|jardów",
            "mi": "миля|мили|миль|милях|meile|meilen|milles|milla|milha|miglio|miglia|mile|mil|milach|mijl|mijlen",
            "g": "г|гр|грам|грама|грамове|грамм|грамма|граммов|граммах|граммы|gramm|gramo|grama|grammo|grammi|gramy|gramów|gramach",
            "kg": "кг|кило|килограм|килограма|килограми|килограмм|килограмма|килограммов|килограммах|kilogramm|kilogramo|quilo|quilograma|chilo|chili|chilogrammo|chilogrammi|kilogramy|kilogramów|kilogramach",
            "oz": "унция|унции|унций|унциях|unze|unzen|onces|onza|onça|oncia|uncja|uncje|uncji|uncjach",
            "lb": "паунд|паунда|паундове|фунт|фунта|фунтов|фунтах|фунты|funt|funty|funtów|funtach|libbra|libbre",
            "ml": "мл|милилитър|милилитра|миллилитр|миллилитра|миллилитров|mililitro|millilitro|millilitri",
            "l": "л|литър|литра|литри|литр|литров|литрах|литры|litro|litri|litry|litrów|litrach",
            "gal": "галон|галона|галона|галлон|галлона|галлонов|gallone|gallonen|galón|galones|galão|galões|galony|galonów",
            "ha": "хектар|хектара|хектари|гектар|гектара|гектаров|hektar|hectárea|ettaro|ettari|hektary|hektarów",
            "acre": "акър|акъра|акра|акри|акр|акров|acri|akr|akry|akrów",
            "km/h": "км/ч|км/час",
            "mph": "мили в час|мили/ч|миль в час",
            "°c": "°с|градуса целзий|градуса по целзий|целзий|градусов цельсия|градусах цельсия|цельсия|цельсий|цельсию|grad celsius|grad|degrés celsius|grados celsius|graus celsius|gradi celsius|centígrados|stopni celsjusza|celsjusza|stopniach celsjusza",
            "°f": "градуса фаренхайт|градуса по фаренхайт|фаренхайт|градусов фаренгейта|градусах фаренгейта|фаренгейта|фаренгейт|фаренгейту|grad fahrenheit|degrés fahrenheit|grados fahrenheit|graus fahrenheit|gradi fahrenheit|stopni fahrenheita|fahrenheita|stopniach fahrenheita",
        ]
        var result = byWord
        for (unit, words) in names {
            for word in words.components(separatedBy: "|") {
                result[word] = byWord[unit]
                if result[word + "s"] == nil { result[word + "s"] = byWord[unit] }
            }
        }
        return result
    }()

    private static let patternElsewhere = "(" + elsewhere.keys.sorted { ($0.count, $0) > ($1.count, $1) }
        .map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|") + ")"

    /// "72°F в Целзий", "5 km in Meilen", "180 cm en pieds".
    private static let conversionElsewhere = try? NSRegularExpression(
        pattern: #"(?<![\w.,/$€£-])(-?\d+(?:[.,\x{00A0} ]\d{3})*(?:[.,]\d+)?)\s?\#(patternElsewhere)\s+(?:са\s+|sind\s+)?(?:в|във|у|in|nach|en|à|em|a|na|w|v|do|till|til|naar|i)\s+\#(patternElsewhere)(?![\w/²])"#,
        options: .caseInsensitive
    )
    /// "колко грама са 5 унции", "wie viele Gramm sind 5 Unzen"
    private static let countElsewhere = try? NSRegularExpression(
        pattern: #"(?<!\w)(?:колко|сколько|wie viele?|combien de|cu[aá]nt[oa]s|quant[aieo]s?|hoeveel|ile|hvor mange|hur många)\s\#(patternElsewhere)\s(?:\p{L}+\s){0,3}?(\d+(?:[.,]\d+)?)\s?\#(patternElsewhere)(?![\w/²])"#,
        options: .caseInsensitive
    )

    /// The "5 feet" of "5 feet 10 inches in cm", and the "10 inches" of
    /// "how many cm is 5 feet 10 inches".
    private static let partBefore = try? NSRegularExpression(
        pattern: #"(?<![\w.,/$€£-])(\d+(?:[.,]\d+)?)\s?\#(patternElsewhere)(?:,|\s+(?:and|und|et|y|e|i|и))?\s*$"#, options: .caseInsensitive
    )
    private static let partAfter = try? NSRegularExpression(
        pattern: #"^(?:,|\s+(?:and|und|et|y|e|i|и))?\s*(\d+(?:[.,]\d+)?)\s?\#(patternElsewhere)(?![\w/²])"#, options: .caseInsensitive
    )

    /// The 5'10" of "how tall is 5'10" in cm", and "5 ft 10 in", whose "in"
    /// was taken for the word. Not the minutes and seconds of 48°51'24".
    private static let feetAndInches = #"(?i)(?<![\w.,°'’])(\d{1,2})\s?(?:'|’|′|ft\b|feet\b|foot\b)\s?(\d{1,2}(?:\.\d+)?)\s?(?:"|”|″|''|in\b(?=\s+(?:in|to|into|as)\b|\s*[?.!]?\s*$))"#

    static func results(in text: String) -> [String] {
        guard text.count <= 2_000 else { return [] }
        let text = text.replacingOccurrences(of: feetAndInches, with: "$1 feet $2 inches", options: .regularExpression)
        let whole = NSRange(text.startIndex..., in: text)
        func group(_ match: NSTextCheckingResult, _ index: Int) -> String? {
            Range(match.range(at: index), in: text).map { String(text[$0]) }
        }
        func part(_ pattern: NSRegularExpression?, in rest: Substring) -> (amount: Decimal, unit: Unit)? {
            let rest = String(rest)
            guard let match = pattern?.firstMatch(in: rest, range: NSRange(rest.startIndex..., in: rest)),
                  let amount = Range(match.range(at: 1), in: rest).flatMap({ Arithmetic.numberElsewhere(String(rest[$0])) }),
                  let unit = Range(match.range(at: 2), in: rest).flatMap({ elsewhere[rest[$0].lowercased()] }) else { return nil }
            return (amount, unit)
        }
        /// With the feet before the inches, or the inches after the feet.
        func result(_ amount: Decimal?, _ from: String?, into to: String?, at match: NSTextCheckingResult) -> String? {
            guard let amount, let from = from.flatMap({ elsewhere[$0.lowercased()] }), let to = to.flatMap({ elsewhere[$0.lowercased()] }),
                  let range = Range(match.range, in: text) else { return nil }
            if let before = part(partBefore, in: text[..<range.lowerBound]), let sum = together(before, (amount, from), into: to) { return sum }
            if let after = part(partAfter, in: text[range.upperBound...]), let sum = together((amount, from), after, into: to) { return sum }
            return converted(amount, from, into: to)
        }
        let conversions = (conversion?.matches(in: text, range: whole) ?? []).compactMap { match in
            result(group(match, 1).flatMap { Arithmetic.number($0, in: text) }, group(match, 2), into: group(match, 3), at: match)
        }
        let counted = (count?.matches(in: text, range: whole) ?? []).compactMap { match in
            result(Arithmetic.number(group(match, 2) ?? "1", in: text), group(match, 3), into: group(match, 1), at: match)
        }
        if !(conversions + counted).isEmpty { return conversions + counted }

        func number(_ text: String?) -> Decimal? {
            guard let text else { return nil }
            return text.hasPrefix("-") ? Arithmetic.numberElsewhere(String(text.dropFirst())).map { -$0 } : Arithmetic.numberElsewhere(text)
        }
        return (conversionElsewhere?.matches(in: text, range: whole) ?? []).compactMap { match in
            result(number(group(match, 1)), group(match, 2), into: group(match, 3), at: match)
        } + (countElsewhere?.matches(in: text, range: whole) ?? []).compactMap { match in
            result(number(group(match, 2)), group(match, 3), into: group(match, 1), at: match)
        }
    }

    /// "5 feet 10 inches = 177.8 cm"; nil for "5 miles and 10 km", which are
    /// two lengths.
    private static func together(_ first: (amount: Decimal, unit: Unit), _ second: (amount: Decimal, unit: Unit), into to: Unit) -> String? {
        guard first.unit.kind == second.unit.kind, first.unit.kind == to.kind, to.kind != .temperature,
              second.amount >= 0, second.amount * second.unit.size < first.unit.size else { return nil }
        let value = (first.amount * first.unit.size + second.amount * second.unit.size) / to.size
        return "\(Arithmetic.plain(first.amount)) \(first.unit.name) \(Arithmetic.plain(second.amount)) \(second.unit.name) \(said(value, to))"
    }

    private static func converted(_ amount: Decimal, _ from: Unit, into to: Unit) -> String? {
        var from = from, to = to
        // An ounce of a liquid is another ounce.
        if from.kind == .volume, to.name == "ounces" { to = byWord["fl oz"] ?? to }
        if to.kind == .volume, from.name == "ounces" { from = byWord["fl oz"] ?? from }
        guard from.kind == to.kind, from.name != to.name else { return nil }
        let value: Decimal
        if from.kind == .temperature {
            value = to.name == "°F" ? amount * 9 / 5 + 32 : (amount - 32) * 5 / 9
        } else {
            guard amount >= 0 else { return nil }
            value = amount * from.size / to.size
        }
        return "\(Arithmetic.plain(amount)) \(from.name) \(said(value, to))"
    }

    private static func said(_ value: Decimal, _ unit: Unit) -> String {
        // Four places are more than a kitchen or a road asks for, but a
        // small amount in a large unit needs its first digits.
        var places = 4, exact = value, rounded = Decimal()
        while places < 12, abs(value) > 0, abs(value) < Decimal(sign: .plus, exponent: 2 - places, significand: 1) { places += 1 }
        NSDecimalRound(&rounded, &exact, places, .plain)
        let sign = rounded == value ? "=" : "≈"
        return "\(sign) \(Arithmetic.plain(rounded)) \(unit.name)"
    }
}
