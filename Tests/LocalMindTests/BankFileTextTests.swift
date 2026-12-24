import XCTest
@testable import LocalMind

final class BankFileTextTests: XCTestCase {
    private func answer(_ text: String?) -> [String] {
        TableQuestions.results(for: "How much did I spend at Lidl in March?", in: [text ?? ""])
    }

    private let expected = """
    Date | Description | Money out | Money in
    2026-03-02 | CARD LIDL 412 | 20.5
    2026-03-05 | SALARY, Tom & Co | | 2100
    2026-03-20 | CARD LIDL 88 | 15.25
    2026-04-01 | CARD LIDL 88 | 7
    """

    private func check(_ text: String?, _ facts: String, file: StaticString = #filePath, line: UInt = #line) {
        let tidy = text?.replacingOccurrences(of: "  ", with: " ") ?? ""
        XCTAssertTrue(tidy.hasPrefix(facts), tidy, file: file, line: line)
        XCTAssertTrue(tidy.contains(expected), tidy, file: file, line: line)
        XCTAssertTrue(answer(text).first?.contains("Money out total 35.75") == true, "\(answer(text))", file: file, line: line)
    }

    func testOFXWithoutClosingTags() {
        let entries = [("20260302120000[-5:EST]", "-20.50", "CARD LIDL 412", ""), ("20260305", "2,100.00", "SALARY", "Tom &amp; Co"),
                       ("20260320", "-15,25", "CARD LIDL 88", "Card Lidl 88"), ("20260401", "-7", "CARD LIDL 88", "")]
        let list = entries.map { day, amount, name, memo in
            "<STMTTRN>\n<TRNTYPE>OTHER\n<DTPOSTED>\(day)\n<TRNAMT>\(amount)\n<FITID>1\n<NAME>\(name)\n" + (memo.isEmpty ? "" : "<MEMO>\(memo)\n") + "</STMTTRN>\n"
        }.joined()
        let raw = """
        OFXHEADER:100
        DATA:OFXSGML

        <OFX><BANKMSGSRSV1><STMTTRNRS><STMTRS><CURDEF>USD<BANKACCTFROM><BANKID>1<ACCTID>001234</BANKACCTFROM>
        <BANKTRANLIST><DTSTART>20260301
        \(list)</BANKTRANLIST><LEDGERBAL><BALAMT>3052.25<DTASOF>20260401</LEDGERBAL></STMTRS></STMTTRNRS></BANKMSGSRSV1></OFX>
        """
        let facts = "Account: 001234\nCurrency: USD\nBalance on 2026-04-01: 3052.25\n\n"
        check(BankFileText.text(raw, named: "march"), facts)
        check(BankFileText.text(raw.replacingOccurrences(of: "\n", with: "\r\n"), named: "march"), facts)
    }

    func testWhatAnEntryIsAbout() {
        let entries = [
            "<NAME>AUTOMATIC WITHDR<MEMO>AUTOMATIC WITHDRAWAL, ELECTRIC", "<TRNTYPE>CHECK<CHECKNUM>1025", "<NAME>Lidl<MEMO>lidl"
        ].map { "<STMTTRN><DTPOSTED>20260302<TRNAMT>-1\($0)</STMTTRN>" }
        XCTAssertEqual(
            BankFileText.text("<STMTRS>\(entries.joined())</STMTRS>", named: "x")?.components(separatedBy: "\n").suffix(3),
            ["2026-03-02 | AUTOMATIC WITHDRAWAL, ELECTRIC | 1", "2026-03-02 | Check 1025 | 1", "2026-03-02 | Lidl | 1"]
        )
    }

    func testQIF() {
        let raw = """
        !Type:Bank
        D3/2'26
        T-20.50
        PCARD LIDL 412
        ^
        D3/5'26
        T2,100.00
        PSALARY
        MTom & Co
        ^
        D3/20'26
        T-15.25
        PCARD LIDL 88
        ^
        D4/1'26
        T-7.00
        PCARD LIDL 88
        ^
        """
        check(BankFileText.text(raw, named: "march"), "## Totals of march")
    }

    func testCamt() {
        let entries = [("2026-03-02", "20.50", "DBIT", "CARD LIDL 412"), ("2026-03-20", "15.25", "DBIT", "CARD LIDL 88"),
                       ("2026-04-01", "7.00", "DBIT", "CARD LIDL 88")]
        var list = entries.map { day, amount, kind, name in
            "<Ntry><Amt Ccy=\"EUR\">\(amount)</Amt><CdtDbtInd>\(kind)</CdtDbtInd><BookgDt><Dt>\(day)</Dt></BookgDt><NtryDtls><TxDtls><RltdPties><Dbtr><Nm>Me</Nm></Dbtr><Cdtr><Nm>\(name)</Nm></Cdtr></RltdPties></TxDtls></NtryDtls></Ntry>\n"
        }
        list.insert("<Ntry><Amt Ccy=\"EUR\">2100</Amt><CdtDbtInd>CRDT</CdtDbtInd><BookgDt><DtTm>2026-03-05T10:00:00</DtTm></BookgDt><NtryDtls><TxDtls><RltdPties><Dbtr><Pty><Nm>SALARY</Nm></Pty></Dbtr></RltdPties><RmtInf><Ustrd>Tom &amp; Co</Ustrd></RmtInf></TxDtls></NtryDtls></Ntry>\n", at: 1)
        let raw = """
        <?xml version="1.0"?><Document xmlns="urn:iso:std:iso:20022:tech:xsd:camt.053.001.02"><BkToCstmrStmt><Stmt>
        <Acct><Id><IBAN>BG80BNBG96611020345678</IBAN></Id><Ccy>EUR</Ccy></Acct>
        <Bal><Tp><CdOrPrtry><Cd>CLBD</Cd></CdOrPrtry></Tp><Amt Ccy="EUR">57.25</Amt><CdtDbtInd>DBIT</CdtDbtInd><Dt><Dt>2026-04-01</Dt></Dt></Bal>
        \(list.joined())</Stmt></BkToCstmrStmt></Document>
        """
        let facts = "Account: BG80BNBG96611020345678\nCurrency: EUR\nClosing balance on 2026-04-01: -57.25\n\n"
        check(BankFileText.text(raw, named: "march"), facts)
        let prefixed = raw.replacingOccurrences(of: #"<(/?)(?=[A-Z])"#, with: "<$1ns2:", options: .regularExpression)
        check(BankFileText.text(prefixed, named: "march"), facts)
    }

    func testOtherFilesAreLeftAlone() {
        // Some leave out which version it is.
        XCTAssertNotNil(BankFileText.text("<Document><BkToCstmrStmt><Stmt><Ntry><Amt Ccy=\"EUR\">5.00</Amt><CdtDbtInd>DBIT</CdtDbtInd><BookgDt><Dt>2026-03-01</Dt></BookgDt></Ntry></Stmt></BkToCstmrStmt></Document>", named: "x"))
        for raw in ["", "<a>1</a>", "!Type", "Type:Bank", "!Type:Cat\nNFood\n^\n", "<STMTTRN>", "<Document xmlns=\"x:camt.053\">"] {
            XCTAssertNil(BankFileText.text(raw, named: "x"), raw)
        }
    }
}
