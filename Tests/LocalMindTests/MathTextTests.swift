//
//  MathTextTests.swift
//  LocalMindTests
//
//  LaTeX formulas in answers, written out as plain characters.
//

import XCTest
@testable import LocalMind

final class MathTextTests: XCTestCase {

    func testEverydayFormulasReadAsFormulas() {
        let cases: [(latex: String, shown: String)] = [
            (#"\(x^2 \leq \frac{a}{b}\)"#, "x² ≤ a/b"),
            (#"$E = mc^2$"#, "E = mc²"),
            (#"$F = ma + b$"#, "F = ma + b"),
            (#"$n$"#, "n"),
            (#"\(\frac{-b \pm \sqrt{b^2 - 4ac}}{2a}\)"#, "(-b ± √(b² - 4ac))/(2a)"),
            (#"\(\frac{dy}{dx}\)"#, "dy/dx"),
            (#"\(\sum_{i=1}^{n} a_{ij}\)"#, "∑ᵢ₌₁ⁿ aᵢⱼ"),
            (#"\(\sqrt[3]{8} = 2\)"#, "∛8 = 2"),
            (#"\(e^{i\pi} + 1 = 0\)"#, "e^(iπ) + 1 = 0"),
            (#"\(f: \mathbb{R}^n \to \mathbb{R}\)"#, "f: ℝⁿ → ℝ"),
            (#"\(\sin\theta + \cos^2 x\)"#, "sin θ + cos² x"),
            (#"\(90^\circ\)"#, "90°"),
            (#"\(\left( \frac{1}{2} \right)^{-1}\)"#, "(1/2)⁻¹"),
            (#"\(5\% \text{ of } N\)"#, "5% of N"),
            (#"\(\vec{v}\)"#, "v\u{20D7}"),
        ]
        for (latex, shown) in cases {
            XCTAssertEqual(MathText.plain(in: "So \(latex)."), "So \(shown).", latex)
        }
    }

    func testPricesVariablesAndCodeAreLeftAlone() {
        let texts = [
            "It costs $5 now or $10 later.",
            "Between $5-$10, or 5 and 10$.",
            "That's $5 and 10$.",
            "Add $HOME/bin:$PATH to it.",
            #"Escaped: \$x = 1\$"#,
            #"Code: `\(x^2\)` and ``$y^2$``"#,
            #"An aside \(optional\), a box \[x\], a pattern \(\d+\)."#,
            #"Never closed \(x^2 and $y"#,
            "$$ is cheap, $$$ is not",
        ]
        for text in texts {
            XCTAssertEqual(MathText.replacing(in: text), text)
        }
    }

    func testAFormulaOnSeveralLinesKeepsThem() {
        let text = """
        Thus
        \\[
        \\begin{aligned}
        x &= 1 \\\\
        -y &= 2
        \\end{aligned}
        \\]
        Done.
        """
        XCTAssertEqual(MathText.plain(in: text), "Thus\nx = 1\n-y = 2\nDone.")
        // The second line isn't a bullet.
        XCTAssertEqual(MessageMarkdownView.parse(text), [.text("Thus\nx = 1\n\\-y = 2\nDone.")])
        XCTAssertEqual(MathText.plain(in: "$$\n\\begin{cases} 1 & x > 0 \\\\ 0 & x = 0 \\end{cases}\n$$"),
                       "{ 1 \u{2003} x > 0\n0 \u{2003} x = 0")
    }

    func testAFormulaIsNotTakenForMarkdown() throws {
        XCTAssertEqual(MarkdownHTML.html(from: #"\(a*b*c = d\)"#), "<p>a*b*c = d</p>")
        guard case .table(let table)? = MessageMarkdownView.parse("| f | v |\n|---|---|\n| $|a|$ | 2 |").first else {
            return XCTFail("the bars in a formula split the row")
        }
        XCTAssertEqual(table.rows, [["∣a∣", "2"]])
        // A quote is read twice: what the first pass wrote stays as it is.
        let once = MathText.replacing(in: #"> \([a_1, b] = c\)"#)
        XCTAssertEqual(MathText.replacing(in: once), once)
    }

    func testAnswersReadAloudSayTheFormula() {
        XCTAssertEqual(VoiceManager.speakableText(from: #"So \(x \geq 2\)."#), "So x ≥ 2.")
    }

    func testDeeplyNestedBracesDontOverflow() {
        let nested = String(repeating: "{", count: 1_900) + "x=1" + String(repeating: "}", count: 1_900)
        XCTAssertEqual(MathText.plain(in: "\\[" + nested + "\\]"), "x=1")
    }
}
