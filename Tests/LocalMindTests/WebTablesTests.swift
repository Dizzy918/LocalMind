import XCTest
@testable import LocalMind

final class WebTablesTests: XCTestCase {
    private func lines(_ html: String) -> [String] {
        WebTables.written(in: html).components(separatedBy: "\n").filter { !$0.isEmpty && $0 != String(WebTables.end) }
    }

    func testACellWithBreaksStaysOnItsRow() {
        XCTAssertEqual(
            lines("<table class=\"a\"><tr><th>Plan<br>name</th><th><p>Price</p></th></tr><tr><td><div>Basic</div></td><td>5</td></tr></table>"),
            ["Plan name | Price", "Basic | 5"]
        )
    }

    func testClosingTagsMayBeLeftOut() {
        XCTAssertEqual(lines("<TABLE><TR><TD>Rent<TD>900<TR><TD>Power<TD>60</TABLE>"), ["Rent | 900", "Power | 60"])
    }

    func testCellsOverSeveralRowsAndColumns() {
        XCTAssertEqual(
            lines("""
            <table><caption>Costs</caption><thead><tr><th>Year</th><th colspan=2>Cost</th><th>Note</th></tr></thead>
            <tr><td rowspan="2">2025</td><td>Rent</td><td>900</td><td rowspan=2>paid</td></tr><tr><td>Power</td><td>60</td></tr>
            <tr><td rowspan=2>Home</td><td rowspan=2>75</td><td>1</td></tr><tr><td>2</td><td>late</td></tr></table>
            """),
            ["<caption>Costs</caption><thead>", "Year | Cost |  | Note", "2025 | Rent | 900 | paid", "2025 | Power | 60 | paid",
             "Home | 75 | 1", "Home |  | 2 | late"]
        )
    }

    func testTablesThatLayOutAPageAreLeftAlone() {
        let long = String(repeating: "Some words. ", count: 40)
        for html in [
            "<table><tr><td><h2>News</h2></td><td>Today</td></tr><tr><td>a</td><td>b</td></tr></table>",
            "<table><tr><td>Menu</td><td>\(long)</td></tr><tr><td>a</td><td>b</td></tr></table>",
            "<table><tr><td><p>One</p><p>Two</p></td></tr><tr><td>Three</td></tr></table>",
            "<table><tr><td>a</td><td>b</td></tr></table>", "</table></td></tr><td>", "<table><tr><td>cut off", "No table here"
        ] {
            XCTAssertEqual(WebTables.written(in: html), html)
        }
    }

    func testATableInsideOneThatLaysOutThePageIsRead() {
        XCTAssertEqual(
            WebTables.written(in: "<table><tr><td><table><tr><td>a<td>1<tr><td>b<td>2</table></td></tr></table>"),
            "<table><tr><td>\n\na | 1\nb | 2\n\u{E002}\n\u{E002}\n</td></tr></table>"
        )
    }
}
