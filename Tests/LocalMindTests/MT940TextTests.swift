import XCTest
@testable import LocalMind

/// MT940 as the banks write it: the shapes are from their published samples.
final class MT940TextTests: XCTestCase {
    private func entries(_ lines: [String]) -> [[String]] {
        let raw = ([":20:X", ":25:NL81ASNB9999999999", ":60F:C260101EUR100,00"] + lines + [":62F:C260131EUR90,00", "-"]).joined(separator: "\r\n")
        let table = (BankFileText.text(raw, named: "x") ?? "").components(separatedBy: "Money out | Money in\n").last ?? ""
        return table.components(separatedBy: "\n").map { $0.components(separatedBy: " | ") }
    }

    func testGermanNumberedParts() {
        XCTAssertEqual(entries([
            ":61:2601020102DR800,NTRFNONREF//55",
            ":86:008?00DAUERAUFTRAG?100599?20EREF+77?21SVWZ+Miete?22 Januar?3010020030",
            "?31234567?32MUELLER",
        ]), [["2026-01-02", "MUELLER, Miete Januar", "800"]])
        // A line cut after 65 characters goes on in the middle of a word.
        XCTAssertEqual(entries([
            ":61:2601020102CR300,NTRFNONREF",
            ":86:159?00RETOURE?100399?20EREF+TFNR 40005 00005?21MTLG:Grund nicht s", "pezifizie?22rt Reject",
        ]).first?[1], "EREF+TFNR 40005 00005 MTLG:Grund nicht spezifiziert Reject")
        XCTAssertEqual(entries([":61:2601020102C5,NMSCNONREF", ":86:079?00SAMMLER?109800?200904059001"]).first?[1], "SAMMLER, 0904059001")
    }

    func testDutchNamedParts() {
        XCTAssertEqual(entries([
            ":61:260102D25,00NTRFEREF//1",
            ":86:/TRTP/SEPA OVERBOEKING/IBAN/NL12/NAME/J JANSEN/REMI/HUUR JANUARI/EREF/NOTPROVIDED",
        ]), [["2026-01-02", "J JANSEN, HUUR JANUARI", "25"]])
        XCTAssertEqual(entries([
            ":61:260102C7,5NTRFEREF//1", ":86:/CNTP/NL12ABNA/ABNANL2A/M DE VRIES/UTRECHT//REMI/USTD//Boeken/",
        ]), [["2026-01-02", "M DE VRIES, Boeken", "", "7.5"]])
        XCTAssertEqual(entries([
            ":61:260102D000000000044,95N0600733959555      T-MOBILE BV", ":86:BETALINGSKENM.  12", ":86:FACTUURNUMMER 98",
        ]), [["2026-01-02", "T-MOBILE BV, BETALINGSKENM. 12 FACTUURNUMMER 98", "44.95"]])
    }

    func testReversalsAndDaysAroundNewYear() {
        // Booked in January, counting from December; money taken back; no
        // entry for nothing.
        XCTAssertEqual(entries([
            ":61:2512310102RC10,00NTRFNONREF", ":86:Storno",
            ":61:2601050105RD4,00NTRFNONREF", ":86:Terug",
            ":61:260105    CD0,00NDEFNONREF",
        ]), [["2026-01-02", "Storno", "10"], ["2026-01-05", "Terug", "", "4"]])
    }

    func testOneTableForAnAccountsDays() throws {
        let raw = (1...4).map { day in
            """
            {1:F01ASNBNL21XXXX0000000000}{4:
            :20:0
            :25:NL81
            :60F:C26010\(day)EUR\(100 - day),00
            :61:26010\(day)010\(day)D1,00NTRFNONREF
            :86:Koffie
            :62F:C26010\(day)EUR\(99 - day),00
            :86:About the whole day
            -}{5:}
            """
        }.joined(separator: "\n")
        let text = try XCTUnwrap(BankFileText.text(raw, named: "januari"))
        XCTAssertTrue(text.hasPrefix("Account: NL81\nCurrency: EUR\nOpening balance on 2026-01-01: 99\nClosing balance on 2026-01-04: 95\n"), text)
        XCTAssertTrue(text.contains("Money out: total 4,"), text)
        XCTAssertFalse(text.contains("whole day"), text)
        XCTAssertEqual(text.components(separatedBy: "## Table").count, 2)
    }

    func testOtherTextIsNotOne() {
        for raw in ["", ":20:X", ":61:260102D25,00", "At :20: we met", ":20:X\n:61:tomorrow"] {
            XCTAssertNil(BankFileText.text(raw, named: "x"))
        }
    }
}
