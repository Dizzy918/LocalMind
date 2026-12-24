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

    static func results(in text: String) -> [String] {
        guard text.count <= 2_000 else { return [] }
        let whole = NSRange(text.startIndex..., in: text)
        func group(_ match: NSTextCheckingResult, _ index: Int) -> String? {
            Range(match.range(at: index), in: text).map { String(text[$0]) }
        }
        let converted = (conversion?.matches(in: text, range: whole) ?? []).compactMap { match in
            result(group(match, 1), group(match, 2), into: group(match, 3))
        }
        let counted = (count?.matches(in: text, range: whole) ?? []).compactMap { match in
            result(group(match, 2) ?? "1", group(match, 3), into: group(match, 1))
        }
        return converted + counted
    }

    private static func result(_ amount: String?, _ from: String?, into to: String?) -> String? {
        guard let amount = amount.flatMap({ Arithmetic.signedNumber($0) }),
              var from = from.flatMap({ byWord[$0.lowercased()] }), var to = to.flatMap({ byWord[$0.lowercased()] }) else { return nil }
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
        // Four places are more than a kitchen or a road asks for, but a
        // small amount in a large unit needs its first digits.
        var places = 4, exact = value, rounded = Decimal()
        while places < 12, abs(value) > 0, abs(value) < Decimal(sign: .plus, exponent: 2 - places, significand: 1) { places += 1 }
        NSDecimalRound(&rounded, &exact, places, .plain)
        let sign = rounded == value ? "=" : "≈"
        return "\(Arithmetic.plain(amount)) \(from.name) \(sign) \(Arithmetic.plain(rounded)) \(to.name)"
    }
}
