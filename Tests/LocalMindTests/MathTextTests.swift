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

    func testChemistryIsWritten() {
        XCTAssertEqual(MathText.plain(in: #"$\ce{H2SO4 + 2NaOH -> Na2SO4 + 2H2O}$"#), "H₂SO₄ + 2NaOH → Na₂SO₄ + 2H₂O")
        XCTAssertEqual(MathText.plain(in: #"$\ce{SO4^2-}$ and $\ce{Na+}$"#), "SO₄²⁻ and Na⁺")
        XCTAssertEqual(MathText.plain(in: #"$\ce{Ca(OH)2}$"#), "Ca(OH)₂")
    }

    func testMoreOfWhatModelsWriteIsRead() {
        let written = [
            #"$x \not\in A$"#: "x ∉ A",
            #"$\textcolor{red}{x+1}$"#: "x+1",
            #"$A \xrightarrow{k_1} B$"#: "A –k₁→ B",
            #"$X_n \stackrel{d}{\to} X$"#: "Xₙ →ᵈ X",
            #"$\| v \|$"#: "‖ v ‖",
            #"$100\%$"#: "100%",
            #"$O(n\log n)$"#: "O(n log n)",
            #"$\operatorname{rank}(A)$"#: "rank(A)",
            #"$\langle u,v\rangle$"#: "⟨u,v⟩",
            #"$x = \pm 1$"#: "x = ±1",
            #"$\nabla \times E$"#: "∇ × E",
            #"$\lim_{x\to 0}\frac{\sin x}{x}$"#: "lim_(x → 0) (sin x)/x",
        ]
        for (source, expected) in written { XCTAssertEqual(MathText.plain(in: source), expected, source) }
        XCTAssertEqual(MathText.plain(in: "$5 to $10, or 20% off"), "$5 to $10, or 20% off")
    }

    func testLabelsTransposesAndGroupedDigits() {
        XCTAssertEqual(MathText.plain(in: #"$\underbrace{x+1}_{2} = \overbrace{y}^{\text{top}}$"#), "x+1 (2) = y (top)")
        XCTAssertEqual(MathText.plain(in: #"$A^\top B$ and $1{,}000$"#), "Aᵀ B and 1,000")
        XCTAssertEqual(MathText.plain(in: #"$a \nmid b, A \not\subset B, \sum_{\substack{i<n \\ j>0}} \acute{e}$"#),
                       "a ∤ b, A ⊄ B, ∑_(i<n, j>0) é")
    }

    /// Worked maths often has its steps in "align" with no "$$" around it.
    func testSteppedWorkingNeedsNoDollars() {
        let text = #"""
        We get \begin{align*}
        2x + 3 &= 7 \\
        x &= \boxed{2}.
        \end{align*}Now check it.
        """#
        XCTAssertEqual(MathText.plain(in: text), "We get \n2x + 3 = 7\nx = 2.\nNow check it.")
        XCTAssertEqual(MathText.plain(in: #"So \begin{align}x &= 1.\end{align}Then"#), "So x = 1. Then")
        XCTAssertEqual(MathText.plain(in: #"\begin{array}{c|c} a & b \\ \hline 1 & 2 \end{array}"#), "a \u{2003} b\n1 \u{2003} 2")
        for other in [#"\begin{itemize} \item x \end{itemize}"#, #"\begin{align} never closed"#, #"\begin"#, #"\begin{"#, #"`\begin{align}x\end{align}`"#] {
            XCTAssertEqual(MathText.plain(in: other), other)
        }
    }

    func testTheFinalAnswerIsReadWithoutDollars() {
        XCTAssertEqual(MathText.plain(in: #"The answer is \boxed{\frac{1}{2}}."#), "The answer is 1/2.")
        XCTAssertEqual(MathText.plain(in: #"\boxed{never closed"#), #"\boxed{never closed"#)
        XCTAssertEqual(MathText.plain(in: #"\boxed{\"#), #"\boxed{\"#)
    }

    func testMatricesInASentenceStayOnItsLine() {
        XCTAssertEqual(MathText.plain(in: #"Take $\begin{pmatrix} 1 \\ 2 \end{pmatrix}$ and $\begin{pmatrix} a & b \\ c & d \\ \end{pmatrix}$."#),
                       "Take (1; 2) and (a, b; c, d).")
        XCTAssertEqual(MathText.plain(in: #"\[\begin{bmatrix} 1 & 2 \end{bmatrix} \begin{bmatrix} 3 \\ 4 \end{bmatrix} = 11\]"#), "[1, 2] [3; 4] = 11")
        XCTAssertEqual(MathText.plain(in: #"\[A = \begin{pmatrix} 1 & 2 \\ 3 & 4 \end{pmatrix}.\]"#), "A = (1 \u{2003} 2\n3 \u{2003} 4).")
    }

    func testDollarsWithSpacesOrWordsBesideThem() {
        let written = [
            #"Compute $ \frac{1}{31} \div 2 $."#: "Compute 1/31 ÷ 2.",
            "so $\\angle\nC=40^\\circ$ here": "so ∠C=40° here",
            #"90$\%$ of 5$\pi$"#: "90% of 5π",
            #"had $\$ 9$ left, or $\$20$"#: "had $9 left, or $20",
            #"less than $111,\! 111$ and $(0,0)\,$"#: "less than 111, 111 and (0,0)",
            #"cards ($\spadesuit$ or $\heartsuit$s)"#: "cards (♠ or ♥s)",
            #"${5 \choose 2} = {a+b \over 2}$"#: "(5 choose 2) = (a+b)/2",
            #"\[-6<3x<-2\]"#: "-6<3x<-2",
        ]
        for (source, expected) in written { XCTAssertEqual(MathText.plain(in: source), expected, source) }
        for price in ["$5 and 10$ more", "costs $ 5 or 6 $ today", "US$ and A$\nor $x", "from $HOME to $PATH", #"\[x\] and \[some text\]"#, "a $\n\n\\pi$"] {
            XCTAssertEqual(MathText.plain(in: price), price)
        }
    }

    func testDollarsInBracketsAreNotAFormula() {
        for text in ["| Year | Q1 ($) | Q2 ($) |", "Tax ($) = A ($) * B ($)", "$5 [x], $6 [y], $[0-9]$ $(pwd) $(ls, a)$b"] {
            XCTAssertEqual(MathText.plain(in: text), text)
        }
        guard case .table(let table)? = MessageMarkdownView.parse("| Year | Q1 ($) | Q2 ($) |\n|---|---|---|\n| 2024 | 1 | 2 |").first else {
            return XCTFail("not a table")
        }
        XCTAssertEqual(table.header, ["Year", "Q1 ($)", "Q2 ($)"])
    }

    func testIntervals() {
        XCTAssertEqual(MathText.plain(in: "On $[0, 1)$, $(a,b]$, $[-1, 1]$, $(x, y)$ and $(a+b)(c)$."),
                       "On [0, 1), (a,b], [-1, 1], (x, y) and (a+b)(c).")
    }
}
