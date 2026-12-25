import XCTest
@testable import LocalMind

@MainActor
final class CodeRunnerTests: XCTestCase {
    private func run(_ code: String) async -> CodeRunner.Outcome { await CodeRunner.run(code) }

    func testWhatsPrintedAndTheLastValueComeBack() async {
        let sum = await run("const a = 1.1 + 2.2;\nconsole.log('sum', a);\n[3, 1, 2].sort()")
        XCTAssertEqual(sum, .init(text: "sum 3.3\n[1,2,3]"))
        let returned = await run("const x = await Promise.resolve(20); return x + 1")
        XCTAssertEqual(returned, .init(text: "21"))
        let table = await run("console.table([{ City: 'Sofia', People: 5 }])")
        XCTAssertEqual(table.text, "| City | People |\n| --- | --- |\n| Sofia | 5 |")
        let mistake = await run("nothing()")
        XCTAssertTrue(mistake.isError)
        XCTAssertTrue(mistake.text.contains("ReferenceError"), mistake.text)
    }

    func testARunFindsNothingOfTheOneBefore() async {
        _ = await run("var left = 5; globalThis.more = 1")
        let next = await run("typeof left + typeof more")
        XCTAssertEqual(next.text, "undefinedundefined")
    }

    func testTheInternetIsOutOfReach() async {
        let fetched = await run("try { await fetch('https://example.com'); return 'reached' } catch { return 'blocked' }")
        XCTAssertEqual(fetched.text, "blocked")
        let left = await run("location.href = 'https://example.com'; await new Promise(done => setTimeout(done, 300)); return document.URL")
        XCTAssertFalse(left.text.contains("example.com"), left.text)
    }

    func testALoopWithoutAnEndIsStopped() async {
        let endless = await run("while (true) {}")
        XCTAssertTrue(endless.isError)
        XCTAssertTrue(endless.text.contains("10 seconds"), endless.text)
        let after = await run("1 + 1")
        XCTAssertEqual(after.text, "2", "the next one runs all the same")
    }

    func testAttachedTablesAreThere() async {
        let file = "Date,Shop,Amount\n2026-03-01,Lidl,12.50\n2026-03-02,Kaufland,30\n2026-03-05,Lidl,7.25"
        let table = SpreadsheetText.delimited(file, named: "bank", fileExtension: "csv") ?? file
        let outcome = await CodeRunner.$files.withValue([table]) {
            await run("tables[0].rows.filter(row => row.Shop === 'Lidl').reduce((sum, row) => sum + row.Amount, 0) + ' ' + tables[0].columns.join()")
        }
        XCTAssertEqual(outcome.text, "19.75 Date,Shop,Amount")
    }

    func testAModelsCallIsAnswered() async {
        let answer = await CodeRunner.result(of: AIToolCall(id: "1", name: CodeRunner.toolName, arguments: #"{"code":"console.log(6 * 7)"}"#))
        XCTAssertEqual(answer.content, "42")
        let empty = await CodeRunner.result(of: AIToolCall(id: "2", name: CodeRunner.toolName, arguments: "{}"))
        XCTAssertTrue(empty.isError)
        XCTAssertEqual(ToolRun(name: CodeRunner.toolName, arguments: #"{"code":"a\nb"}"#, result: "").formattedArguments, "a\nb")
    }

    func testWhichCodeCanRunHere() {
        XCTAssertTrue(CodeRunner.canRun("console.log(1)", language: "JavaScript"))
        XCTAssertFalse(CodeRunner.canRun("print(1)", language: "python"))
        XCTAssertFalse(CodeRunner.canRun("const fs = require('fs')", language: "js"))
        XCTAssertFalse(CodeRunner.canRun("document.body.innerHTML = ''", language: "js"))
    }
}
