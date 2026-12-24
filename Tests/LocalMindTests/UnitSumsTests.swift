//
//  UnitSumsTests.swift
//  LocalMindTests
//

import XCTest
@testable import LocalMind

final class UnitSumsTests: XCTestCase {
    func testOtherLanguages() {
        XCTAssertEqual(UnitSums.results(in: "Колко е 72°F в Целзий?"), ["72 °F ≈ 22.2222 °C"])
        XCTAssertEqual(UnitSums.results(in: "26,2 мили в км"), ["26.2 miles ≈ 42.1648 km"])
        XCTAssertEqual(UnitSums.results(in: "Wie viele Gramm sind 5 Unzen?"), ["5 ounces ≈ 141.7476 g"])
        XCTAssertEqual(UnitSums.results(in: "180 cm en pieds"), ["180 cm ≈ 5.9055 feet"])
        XCTAssertEqual(UnitSums.results(in: "25 градуса по Целзий във Фаренхайт"), ["25 °C = 77 °F"])
        // A thousand or one and a bit, a pound or half a kilo.
        for unclear in ["1.200 km in Meilen", "3 Pfund in Gramm", "5 км в час"] { XCTAssertEqual(UnitSums.results(in: unclear), [], unclear) }
    }

    func testUnitsAreConverted() {
        for (question, answer) in [
            ("What's 72°F in Celsius?", "72 °F ≈ 22.2222 °C"),
            ("convert -40 degrees Celsius to fahrenheit", "-40 °C = -40 °F"),
            ("26.2 miles to km", "26.2 miles ≈ 42.1648 km"),
            ("1,500 g in kg", "1500 g = 1.5 kg"),
            ("How many grams are in 3 pounds?", "3 pounds ≈ 1360.7771 g"),
            ("how many feet in a mile", "1 miles = 5280 feet"),
            ("How many ml is 2 cups?", "2 US cups ≈ 473.1765 ml"),
            ("8 oz to ml", "8 US fluid ounces ≈ 236.5882 ml"),
            ("100 km/h in mph", "100 km/h ≈ 62.1371 mph"),
            ("my flat is 80 m² in square feet?", "80 square metres ≈ 861.1128 square feet"),
            ("5 mg in kg", "5 mg = 0.000005 kg"),
        ] {
            XCTAssertEqual(UnitSums.results(in: question), [answer], question)
        }
    }

    func testOtherTalkOfUnitsIsLeftAlone() {
        for text in [
            "I ran 5 miles in the rain", "5 miles in 40 minutes", "Drive 3 km to C street", "Add 2 cups to a bowl", "A 5 m to 10 m gap",
            "5 kg in km", "Reduce it from 5 kg to 3 kg", "$5 m in g", "How many people live in a mile", "Give me 5 to 10 ideas", "",
        ] {
            XCTAssertEqual(UnitSums.results(in: text), [], text)
        }
    }

    func testConversionsGoWithTheQuestion() {
        XCTAssertEqual(Arithmetic.note(for: "26.2 miles to km")?.contains("26.2 miles ≈ 42.1648 km"), true)
    }
}
