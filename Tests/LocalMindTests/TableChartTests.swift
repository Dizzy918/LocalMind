import XCTest
@testable import LocalMind

final class TableChartTests: XCTestCase {
    func testAPlainTable() throws {
        let chart = try XCTUnwrap(TableChart(rows: [["Country", "Population"], ["Austria", "9.1 million"], ["Malta", "~520,000"], ["Total", "9.6 million"]]))
        XCTAssertEqual(chart.labels, ["Austria", "Malta"])
        XCTAssertEqual(chart.groups.count, 1)
        XCTAssertEqual(try XCTUnwrap(chart.groups[0][0].values[0]), 9_100_000, accuracy: 1)
        XCTAssertEqual(chart.groups[0][0].values[1], 520_000)
        XCTAssertFalse(chart.isTimeline)
    }

    func testMoneyAndPercentGetChartsOfTheirOwn() throws {
        let chart = try XCTUnwrap(TableChart(rows: [
            ["Year", "Revenue", "Costs", "Growth"], ["2022", "$1,200", "$900", "4%"], ["2023", "$1,500", "$1,000", "-2.5%"], ["2024", "$1,800", "—", "12%"]
        ]))
        XCTAssertEqual(chart.groups.map { $0.map(\.name) }, [["Revenue", "Costs"], ["Growth"]])
        XCTAssertEqual(chart.groups[0][1].values, [900, 1000, nil])
        XCTAssertEqual(chart.groups[1][0].values, [4, -2.5, 12])
        XCTAssertTrue(chart.isTimeline)
    }

    func testAColumnTooSmallToSeeBesideAnotherStandsAlone() throws {
        let chart = try XCTUnwrap(TableChart(rows: [["City", "People", "Museums"], ["Vienna", "1900000", "100"], ["Graz", "290000", "20"]]))
        XCTAssertEqual(chart.groups.map { $0.map(\.name) }, [["People"], ["Museums"]])
    }

    func testUnitsAndRowNumbers() throws {
        let chart = try XCTUnwrap(TableChart(rows: [["#", "Peak", "Height"], ["1", "Everest", "8,849 m"], ["2", "K2", "8,611 m"], ["3", "Lhotse", "8,516 m"]]))
        XCTAssertEqual(chart.labels, ["Everest", "K2", "Lhotse"])
        XCTAssertEqual(chart.groups[0][0].unit, "m")
        XCTAssertEqual(chart.groups[0][0].values, [8849, 8611, 8516])
        XCTAssertFalse(chart.isTimeline)
    }

    func testAUnitInTheName() throws {
        let chart = try XCTUnwrap(TableChart(rows: [["Fuel", "Share (%)", "Cost (€)"], ["Wind", "40", "30"], ["Gas", "60", "50"]]))
        XCTAssertEqual(chart.groups.map { $0[0].unit }, ["%", "€"])
    }

    func testEuropeanNumbers() throws {
        let chart = try XCTUnwrap(TableChart(rows: [["Monat", "Ausgaben"], ["Januar", "1.234,50 €"], ["Februar", "980,00 €"], ["März", "(12,00 €)"]]))
        XCTAssertEqual(chart.groups[0][0].values, [1234.5, 980, -12])
        XCTAssertTrue(chart.isTimeline)
    }

    func testNothingToDraw() {
        let tables = [
            [["Name", "Role"], ["Ana", "Editor"], ["Ben", "Writer"]],
            // Ranges, mixed units, and one row.
            [["Food", "Minutes"], ["Rice", "10-15"], ["Beans", "40-60"]],
            [["Trip", "Length"], ["A", "5 km"], ["B", "3 miles"]],
            [["Country", "People"], ["Malta", "520,000"]],
            // The same name twice can't be told apart on an axis.
            [["Shop", "Spent"], ["Lidl", "5"], ["Lidl", "7"]],
            [["Version", "Released"], ["1", "2020-01-02"], ["2", "2021-01-02"]],
            [["Only"], ["1"], ["2"]], []
        ]
        for rows in tables { XCTAssertNil(TableChart(rows: rows), "\(rows)") }
    }

    func testTimes() {
        for label in ["2024", "Q1 2024", "Jan", "March 2025", "2026-03-14", "2023/2024", "Week 3", "Day 1"] {
            XCTAssertTrue(TableChart.isTime(label), label)
        }
        for label in ["Vienna", "Marching", "Austria 2024", "", "iPhone 15", "1"] { XCTAssertFalse(TableChart.isTime(label), label) }
    }
}
