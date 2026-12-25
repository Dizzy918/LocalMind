//
//  MathText.swift
//  LocalMind
//
//  Models write formulas in LaTeX, which showed as it was written:
//  "\(x^2 \leq \frac{a}{b}\)", often with the underscores gone to italics.
//  This turns the everyday part of it into plain characters, "x² ≤ a/b",
//  so a formula reads as one wherever text does: in the chat, an export, a
//  plain-text copy. It isn't typesetting; what it doesn't know is left as is.
//

import Foundation

nonisolated enum MathText {
    /// A stretch of a message: a formula, already converted, or the text
    /// around one, untouched.
    nonisolated struct Piece: Equatable, Sendable {
        var text: String
        var isMath: Bool
    }

    /// Markdown with its formulas converted, and escaped so that nothing in
    /// them is taken for Markdown.
    static func replacing(in markdown: String) -> String {
        guard mayHoldMath(markdown) else { return markdown }
        return pieces(of: markdown).map { $0.isMath ? escaped($0.text) : $0.text }.joined()
    }

    /// The same, for text that's shown as it is.
    static func plain(in text: String) -> String {
        guard mayHoldMath(text) else { return text }
        return pieces(of: text).map(\.text).joined()
    }

    private static func mayHoldMath(_ text: String) -> Bool {
        text.contains("$") || text.contains("\\(") || text.contains("\\[") || text.contains("\\begin{") || text.contains("\\boxed{")
    }

    // MARK: - Finding formulas

    nonisolated private enum Delimiter {
        /// `$…$`, which is also how prices are written.
        case dollar
        /// `\(…\)`, which is also how Markdown writes a literal bracket.
        case parenthesis
        /// `\[…\]` and `$$…$$`, on lines of their own as a rule.
        case display
        /// `\begin{align}…\end{align}` or `\boxed{…}`, with nothing around it.
        case environment
    }

    /// The most characters one formula runs to, so an opening mark that's
    /// never closed doesn't cost a search of the whole message.
    private static let longestFormula = 4_000

    static func pieces(of text: String) -> [Piece] {
        let characters = Array(text)
        var pieces: [Piece] = []
        var prose = ""
        var index = 0

        func take(_ formula: String, upTo end: Int) {
            if !prose.isEmpty { pieces.append(Piece(text: prose, isMath: false)) }
            prose = ""
            pieces.append(Piece(text: formula, isMath: true))
            index = end
        }

        while index < characters.count {
            let character = characters[index]
            if character == "`" {
                // Code stays as written.
                let end = endOfCode(in: characters, from: index)
                prose += String(characters[index..<end])
                index = end
            } else if character == "\\", index + 1 < characters.count {
                let opening = characters[index + 1]
                if opening == "(" || opening == "[" {
                    let closing: [Character] = ["\\", opening == "(" ? ")" : "]"]
                    if let end = find(closing, in: characters, from: index + 2),
                       let formula = written(characters, index + 2..<end, delimiter: opening == "(" ? .parenthesis : .display, openedAt: index) {
                        take(formula, upTo: end + 2)
                        continue
                    }
                }
                if opening == "b", let end = endOfEnvironment(in: characters, from: index),
                   let formula = written(characters, index..<end, delimiter: .environment, openedAt: index) {
                    take(formula, upTo: end)
                    continue
                }
                // Any other escape, such as "\$", is Markdown's.
                prose.append(character)
                prose.append(opening)
                index += 2
            } else if character == "$" {
                if index + 1 < characters.count, characters[index + 1] == "$" {
                    if let end = find(["$", "$"], in: characters, from: index + 2),
                       let formula = written(characters, index + 2..<end, delimiter: .display, openedAt: index) {
                        take(formula, upTo: end + 2)
                    } else {
                        prose += "$$"
                        index += 2
                    }
                } else if let end = closingDollar(in: characters, from: index),
                          let formula = written(characters, index + 1..<end, delimiter: .dollar, openedAt: index) {
                    take(formula, upTo: end + 1)
                } else {
                    prose.append(character)
                    index += 1
                }
            } else {
                prose.append(character)
                index += 1
            }
        }
        if !prose.isEmpty { pieces.append(Piece(text: prose, isMath: false)) }
        return pieces
    }

    /// Where the code span opening at `start` ends, or just its backticks
    /// when it's never closed.
    private static func endOfCode(in characters: [Character], from start: Int) -> Int {
        func run(at position: Int) -> Int {
            var end = position
            while end < characters.count, characters[end] == "`" { end += 1 }
            return end - position
        }
        let ticks = run(at: start)
        var index = start + ticks
        while index < characters.count {
            let found = run(at: index)
            if found == ticks { return index + found }
            index += max(found, 1)
        }
        return start + ticks
    }

    private static func find(_ closing: [Character], in characters: [Character], from start: Int) -> Int? {
        var index = start
        let limit = min(characters.count - 1, start + longestFormula)
        while index < limit {
            if characters[index] == closing[0], characters[index + 1] == closing[1] { return index }
            // "\\" ends a line of a formula; its second half opens nothing.
            index += characters[index] == "\\" ? 2 : 1
        }
        return nil
    }

    /// Where the formula that `\begin{…}` at `start` opens ends, or nil when
    /// it opens something else. LaTeX needs no `$$` around these, and models
    /// that write steps under one another often leave them out: the whole
    /// working used to show as it was written.
    /// The same goes for the box around a final answer.
    private static func endOfEnvironment(in characters: [Character], from start: Int) -> Int? {
        if characters[start...].starts(with: "\\boxed{") {
            var open = 0
            var index = start + 6
            while index < min(characters.count, start + longestFormula) {
                if characters[index] == "\\" { index += 1 } else if characters[index] == "{" { open += 1 } else if characters[index] == "}" { open -= 1 }
                index += 1
                if open == 0 { return min(index, characters.count) }
            }
            return nil
        }
        func name(after command: String, at position: Int) -> (name: String, end: Int)? {
            let opening = Array(command + "{")
            guard characters[position...].starts(with: opening) else { return nil }
            let first = position + opening.count
            guard let close = characters[first...].prefix(20).firstIndex(of: "}") else { return nil }
            return (String(characters[first..<close]), close + 1)
        }
        guard let opened = name(after: "\\begin", at: start), environments.contains(opened.name) else { return nil }
        var depth = 1
        var index = opened.end
        let limit = min(characters.count, start + longestFormula)
        while index < limit {
            guard characters[index] == "\\" else {
                index += 1
                continue
            }
            if let inner = name(after: "\\begin", at: index), inner.name == opened.name {
                depth += 1
                index = inner.end
            } else if let inner = name(after: "\\end", at: index), inner.name == opened.name {
                depth -= 1
                index = inner.end
                if depth == 0 { return index }
            } else {
                index += 2
            }
        }
        return nil
    }

    /// What holds a formula by itself, starred or not.
    private static let environments = Set([
        "align", "aligned", "alignat", "alignedat", "flalign", "equation", "gather", "gathered", "multline", "eqnarray",
        "split", "cases", "dcases", "rcases", "array", "tabular", "matrix", "pmatrix", "bmatrix", "Bmatrix", "vmatrix", "Vmatrix",
    ].flatMap { [$0, $0 + "*"] })

    /// The `$` that closes the one at `start`, or nil when that's money, a
    /// shell variable, or just a `$`. Only a formula with a LaTeX command in
    /// it has a space inside its marks or goes on to the next line, or, as in
    /// "20$\%$ of 5$\pi$", touches a word or number outside them.
    private static func closingDollar(in characters: [Character], from start: Int) -> Int? {
        func isWord(_ position: Int) -> Bool {
            guard characters.indices.contains(position) else { return false }
            return characters[position].isLetter || characters[position].isNumber || characters[position] == "$"
        }
        guard start + 1 < characters.count else { return nil }
        var hasCommand = false
        var isLoose = characters[start + 1].isWhitespace
        let touchesWord = isWord(start - 1)
        if isLoose, touchesWord { return nil }
        var index = start + 1
        while index < characters.count, index - start < 300 {
            if characters[index] == "\\" {
                if index + 1 < characters.count, (characters[index + 1].isASCII && characters[index + 1].isLetter) || characters[index + 1] == "%" { hasCommand = true }
                index += 2
                continue
            }
            if characters[index].isNewline {
                // A blank line ends the paragraph, and the formula with it.
                guard index + 1 < characters.count, !characters[index + 1].isNewline else { return nil }
                isLoose = true
            }
            if characters[index] == "$" {
                if characters[index - 1].isWhitespace { isLoose = true }
                guard index > start + 1, characters.count == index + 1 || characters[index + 1] != "$" else { return nil }
                let touches = touchesWord || isWord(index + 1)
                if hasCommand { return isLoose && touches ? nil : index }
                return isLoose || touches ? nil : index
            }
            index += 1
        }
        return nil
    }

    /// The formula in `range` as plain characters; nil when it doesn't look
    /// like one, or is one this can't write out.
    private static func written(_ characters: [Character], _ range: Range<Int>, delimiter: Delimiter, openedAt start: Int) -> String? {
        var source = String(characters[range])
        guard looksLikeMath(source, delimiter: delimiter) else { return nil }

        // In a quote or a list item, a formula's later lines have the first
        // one's margin, and its lines here need it back.
        var lineStart = start
        while lineStart > 0, !characters[lineStart - 1].isNewline { lineStart -= 1 }
        let margin = String(characters[lineStart..<start].prefix { $0 == " " || $0 == "\t" || $0 == ">" })
        if margin.contains(">") {
            source = source.replacingOccurrences(of: #"\n[ \t]*(>[ \t]?)+"#, with: "\n", options: .regularExpression)
        }

        // The rows of a matrix go under one another only where nothing
        // follows them. In a sentence, or a product of two, each matrix used
        // to begin on the last one's last line.
        let isInline = delimiter == .dollar || delimiter == .parenthesis
        let isMatrixLast = source.components(separatedBy: "\\begin{").count == 2
            && source.range(of: #"matrix\}[\s.,;}]*$"#, options: .regularExpression) != nil
        var reader = Reader(source, flatMatrices: isInline || !isMatrixLast)
        let converted = tidied(reader.sequence())
        // An inline one it can't read might not be a formula: "\(\d+\)".
        if reader.metUnknown, isInline { return nil }
        guard !converted.isEmpty else { return nil }
        let formula = converted.replacingOccurrences(of: "\n", with: "\n" + margin)
        let closing = delimiter == .environment ? 0 : delimiter == .dollar ? 1 : 2
        let after = characters[(range.upperBound + closing)...].prefix { !$0.isNewline }
        guard converted.contains("\n") else {
            // "…= 9.\end{align}Now", with the line between them gone.
            return formula + (!isInline && (after.first?.isLetter == true || after.first?.isNumber == true) ? " " : "")
        }
        // One of several lines stands apart from the sentence it's in. Its
        // first line used to follow on from the words before it.
        let before = String(characters[lineStart..<start])
        let isInSentence = before.range(of: #"^[\s>]*([-*+]|\d+[.)])?\s*$"#, options: .regularExpression) == nil
        let goesOn = after.first { !$0.isWhitespace }.map { !".,;:!?)".contains($0) } ?? false
        return (isInSentence ? "\n" + margin : "") + formula + (goesOn ? "\n" + margin : "")
    }

    private static func looksLikeMath(_ source: String, delimiter: Delimiter) -> Bool {
        let content = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { return false }
        if delimiter == .dollar, content.contains(where: { "€£¥".contains($0) }) { return false }
        if content.range(of: #"\\[A-Za-z{}|]"#, options: .regularExpression) != nil { return true }
        if delimiter == .dollar {
            // "$[0, 1)$", which closes as it didn't open.
            if content.range(of: #"^[\[(][^\[\](),]{1,15},[^\[\](),]{1,15}[\])]$"#, options: .regularExpression) != nil { return true }
            // From one bracket into the next: "Q1 ($) | Q2 ($)", the header
            // of a table, which came apart when the pipe went with it.
            var open = 0
            for character in content {
                if character == "(" { open += 1 } else if character == ")" { open -= 1 }
                if open < 0 { return false }
            }
        }
        // Words make it a sentence between two prices: "$5 now or 10$".
        if delimiter != .display,
           content.range(of: #"[A-Za-z]{4,}|\b(or|and|to|for|the|is|of|per|vs|now|but)\b"#, options: .regularExpression) != nil { return false }
        if content.contains(where: { "^_=".contains($0) }) { return true }
        // "\[x\]" is a box someone didn't want ticked.
        guard delimiter != .display else {
            return content.range(of: #"[A-Za-z]{3}"#, options: .regularExpression) == nil
                && content.range(of: #"[0-9A-Za-z)] ?[<>+/-] ?[0-9A-Za-z(-]"#, options: .regularExpression) != nil
        }
        // "n", "x + 1", "f(x)", but not "\(optional\)".
        // "100\%", with the escape a formula needs, and "1{,}000", with its
        // comma kept from being a list's.
        // "\$20" is a price written as a formula, and "\," a thin space.
        let bare = content.replacingOccurrences(of: #"\\[%$#&,;:! ]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "{,}", with: ",")
        return content.count <= 40
            && bare.allSatisfy { ($0.isASCII && ($0.isLetter || $0.isNumber)) || " +-*/<>|,.'()!:".contains($0) }
    }

    // MARK: - Writing them out

    /// Made once: a page of working has hundreds of lines to go over.
    private static let extraSpaces: [(pattern: NSRegularExpression, replacement: String)] = [
        (" {2,}", " "),
        (#"(?<=[(\[⟨⌊⌈]) |(?<=[∂∇∀∃∄¬∠]) (?![×·])| (?=[)\],;⟩⌋⌉])"#, ""),
        // The row after a matrix's last "\\".
        (#"; *(?=[)\]}|‖])"#, ""),
        // "$20", from "\$ 20".
        (#"(?<=\$) (?=\d)"#, ""),
        // A sign in front of a number, not between two.
        (#"(^\s*|[(=,]\s*)([±∓]) "#, "$1$2"),
    ].compactMap { pattern, replacement in
        (try? NSRegularExpression(pattern: pattern)).map { ($0, replacement) }
    }

    /// Runs of spaces as one, none just inside brackets, and no blank lines.
    private static func tidied(_ text: String) -> String {
        text.components(separatedBy: "\n")
            .map { line in
                extraSpaces.reduce(line) { line, rule in
                    rule.pattern.stringByReplacingMatches(
                        in: line, range: NSRange(line.startIndex..., in: line), withTemplate: rule.replacement)
                }
                .trimmingCharacters(in: .whitespaces)
            }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    /// A formula that Markdown shows as it stands. A pipe would start a new
    /// cell in a table, and "- b" on a line of its own a list.
    private static func escaped(_ formula: String) -> String {
        var result = ""
        var isLineStart = true
        for character in formula {
            if character == "|" {
                result.append("∣")
            } else if "\\`*_[<~$".contains(character) || (isLineStart && "-+>#".contains(character)) {
                result.append("\\")
                result.append(character)
            } else {
                result.append(character)
            }
            if !character.isWhitespace || character.isNewline { isLineStart = character.isNewline }
        }
        return result
    }

    /// Reads LaTeX from start to end, writing it out as it goes.
    nonisolated private struct Reader {
        private let source: [Character]
        private var index = 0
        private var depth = 0
        private var environments: [String] = []
        /// Whether there was a command it doesn't know.
        private(set) var metUnknown = false
        /// Whether the command just read was the name of a function.
        private var wroteName = false

        /// Whether the rows of a matrix go on one line: "(a, b; c, d)".
        private let flatMatrices: Bool

        init(_ text: String, flatMatrices: Bool = false) {
            source = Array(text)
            self.flatMatrices = flatMatrices
        }

        private var isInFlatMatrix: Bool { flatMatrices && environments.last?.hasSuffix("matrix") == true }

        private var next: Character? { index < source.count ? source[index] : nil }

        /// Everything up to `closing`, or to the end.
        mutating func sequence(until closing: Character? = nil) -> String {
            var result = ""
            while let character = next {
                if character == closing {
                    index += 1
                    break
                }
                switch character {
                case "\\":
                    if let sign = infix(), depth < 30 {
                        depth += 1
                        defer { depth -= 1 }
                        index += sign.count + 1
                        let top = result.trimmingCharacters(in: .whitespaces)
                        let bottom = sequence(until: closing).trimmingCharacters(in: .whitespaces)
                        return sign == "over" ? MathText.fraction(top, bottom) : "(\(top) choose \(bottom))"
                    }
                    wroteName = false
                    let written = command()
                    // "n log n", not "nlog n".
                    if wroteName, let last = result.last, last.isLetter || last.isNumber || last == ")" { result += " " }
                    wroteName = false
                    result += written
                case "{":
                    result += argument()
                case "}":
                    index += 1
                case "^", "_":
                    index += 1
                    // A script belongs to what it follows: "\sum _i".
                    while result.last == " " { result.removeLast() }
                    result += script(character)
                case "&":
                    index += 1
                    // Columns of a matrix, or where lines are to line up.
                    if isInFlatMatrix { result += ", " } else if let environment = environments.last, MathText.tabular.contains(environment) { result += "\u{2003}" }
                case "'":
                    index += 1
                    result += "′"
                case "$" where environments.last == "tabular":
                    index += 1
                case "~", "\n", "\r\n", "\t":
                    index += 1
                    result += " "
                default:
                    index += 1
                    result.append(character)
                }
            }
            return result
        }

        /// "over" or "choose" when that's the command next, which stands
        /// between what it's about: "{a \over b}".
        private func infix() -> String? {
            ["over", "choose"].first { name in
                let end = index + 1 + name.count
                return source[(index + 1)...].starts(with: name)
                    && (end >= source.count || !(source[end].isASCII && source[end].isLetter))
            }
        }

        /// The next argument: a group in braces, a command or one character.
        private mutating func argument() -> String {
            while next == " " { index += 1 }
            guard let character = next else { return "" }
            if character == "\\" { return command() }
            index += 1
            guard character == "{" else { return character == "'" ? "′" : String(character) }
            // Nested past any real formula: leave the rest to be read flat.
            guard depth < 30 else { return "" }
            depth += 1
            defer { depth -= 1 }
            return sequence(until: "}")
        }

        /// A braced argument as it's written, for `\text{…}` and names.
        private mutating func rawArgument() -> String {
            while next == " " { index += 1 }
            guard next == "{" else { return argument() }
            index += 1
            var open = 1
            var result = ""
            while let character = next {
                index += 1
                if character == "{" { open += 1 }
                if character == "}" { open -= 1 }
                if open == 0 { break }
                if character != "{", character != "}" { result.append(character) }
            }
            return result
        }

        private mutating func script(_ mark: Character) -> String {
            let content = argument().trimmingCharacters(in: .whitespaces)
            guard !content.isEmpty else { return "" }
            if mark == "^" {
                if content == "∘" || content == "°" { return "°" }
                if content.allSatisfy({ $0 == "′" || $0 == "*" || $0 == "†" }) { return content }
                // Another way to write a transpose.
                if content == "⊤" { return "ᵀ" }
            }
            let table = mark == "^" ? MathText.superscripts : MathText.subscripts
            let wanted = content.filter { $0 != " " }
            let written = wanted.compactMap { table[$0] }
            if written.count == wanted.count { return String(written) }
            if content.count == 1 { return "\(mark)\(content)" }
            return "\(mark)(\(content))" + (next == "\\" ? " " : "")
        }

        private mutating func command() -> String {
            index += 1
            guard let first = next else { return "" }
            guard first.isASCII, first.isLetter else {
                index += 1
                switch first {
                case "\\":
                    // "\\[4pt]": the space after a line.
                    if next == "[", let end = source[index...].prefix(12).firstIndex(of: "]") { index = end + 1 }
                    return isInFlatMatrix ? "; " : "\n"
                case ",", ";", ":", " ", "\n", ">": return " "
                case "!", "/", "(", ")", "[", "]": return ""
                case "|": return "‖"
                default: return String(first)
                }
            }
            var name = ""
            while let letter = next, letter.isASCII, letter.isLetter {
                name.append(letter)
                index += 1
            }
            switch name {
            case "frac", "dfrac", "tfrac", "cfrac":
                let top = argument().trimmingCharacters(in: .whitespaces)
                let bottom = argument().trimmingCharacters(in: .whitespaces)
                return MathText.fraction(top, bottom)
            case "binom", "dbinom", "tbinom":
                let top = argument()
                return "(\(top) choose \(argument()))"
            case "sqrt":
                var root = "√"
                if next == "[" {
                    index += 1
                    let degree = sequence(until: "]")
                    let scripted = degree.compactMap { MathText.superscripts[$0] }
                    root = degree == "3" ? "∛" : degree == "4" ? "∜" : String(scripted) + "√"
                }
                let content = argument().trimmingCharacters(in: .whitespaces)
                return root + (MathText.isSingleTerm(content) ? content : "(\(content))")
            case "text", "textnormal", "emph", "textbf", "textit", "textrm", "textsf", "texttt", "mbox":
                return rawArgument()
            case "mathrm", "mathbf", "mathit", "mathsf", "mathtt", "mathcal", "mathscr", "mathfrak",
                 "boldsymbol", "bm", "pmb", "bold", "boxed", "overleftrightarrow", "overleftarrow", "underline", "fbox", "overparen",
                 "cancel", "bcancel", "xcancel", "mathop", "mathrel", "mathbin", "mathord":
                return argument()
            case "underbrace", "overbrace":
                // Its label isn't an index: "x + 1₂" said something else.
                let content = argument()
                while next == " " { index += 1 }
                guard next == "_" || next == "^" else { return content }
                index += 1
                return "\(content) (\(argument().trimmingCharacters(in: .whitespaces))) "
            case "phantom", "hphantom", "vphantom":
                // Room for something, not the thing itself.
                _ = argument()
                return ""
            case "cr":
                return "\n"
            case "root":
                // "\root 3 \of x"
                let degree = argument().trimmingCharacters(in: .whitespaces)
                while next == " " { index += 1 }
                if source[index...].starts(with: "\\of") { index += 3 }
                let content = argument().trimmingCharacters(in: .whitespaces)
                let root = degree == "3" ? "∛" : degree == "4" ? "∜" : String(degree.compactMap { MathText.superscripts[$0] }) + "√"
                return root + (MathText.isSingleTerm(content) ? content : "(\(content))")
            case "rule":
                _ = rawArgument()
                _ = rawArgument()
                return ""
            case "cancelto":
                _ = argument()
                return argument()
            case "rm", "bf", "it", "sf", "tt", "cal":
                // The old way: "{\rm cis}".
                while next == " " { index += 1 }
                return ""
            case "cline":
                _ = rawArgument()
                return ""
            case "multicolumn":
                _ = rawArgument()
                _ = rawArgument()
                return argument()
            case "renewcommand":
                _ = argument()
                _ = argument()
                return ""
            case "substack":
                return argument().components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: ", ")
            case "operatorname":
                if next == "*" { index += 1 }
                let name = rawArgument()
                wroteName = true
                return spacedName(name)
            case "mathbb":
                return String(rawArgument().map { MathText.blackboard[$0] ?? $0 })
            case "hat", "widehat", "bar", "overline", "vec", "overrightarrow", "tilde", "widetilde", "dot", "ddot",
                 "acute", "grave", "breve", "check", "mathring":
                let content = argument()
                guard content.count == 1, let mark = MathText.accents[name] else { return content }
                return content + mark
            case "left", "right", "middle":
                while next == " " { index += 1 }
                if next == "." { index += 1 }
                return ""
            case "big", "Big", "bigg", "Bigg", "bigl", "bigr", "Bigl", "Bigr", "biggl", "biggr", "Biggl", "Biggr",
                 "displaystyle", "textstyle", "scriptstyle", "limits", "nolimits", "nonumber", "notag", "hline",
                 "allowbreak", "arraystretch", "tiny", "scriptsize", "footnotesize", "small", "normalsize", "large", "Large", "LARGE", "huge", "centering", "toprule", "midrule", "bottomrule":
                return ""
            case "color", "textcolor":
                _ = rawArgument()
                return name == "color" ? "" : argument()
            case "stackrel", "overset", "underset":
                let mark = argument().trimmingCharacters(in: .whitespaces)
                let base = argument()
                if mark == "?", base.trimmingCharacters(in: .whitespaces) == "=" { return " ≟ " }
                let written = MathText.scripted(mark, raised: name != "underset") ?? (name == "underset" ? "_(\(mark))" : "^(\(mark))")
                // " → " keeps its spaces outside.
                let end = base.lastIndex { $0 != " " }.map { base.index(after: $0) } ?? base.endIndex
                return String(base[..<end]) + written + String(base[end...])
            case "xrightarrow", "xleftarrow":
                if next == "[" {
                    index += 1
                    _ = sequence(until: "]")
                }
                let over = argument().trimmingCharacters(in: .whitespaces)
                if over.isEmpty { return name == "xrightarrow" ? " → " : " ← " }
                return name == "xrightarrow" ? " –\(over)→ " : " ←\(over)– "
            case "not":
                // The stroke joins the sign before it: "=" becomes "≠".
                let sign = argument().trimmingCharacters(in: .whitespaces)
                return sign.isEmpty ? "" : " " + (sign + "\u{338}").precomposedStringWithCanonicalMapping + " "
            case "ce":
                return MathText.chemistry(rawArgument())
            case "SI", "qty":
                let amount = rawArgument()
                return "\(amount) \(argument().trimmingCharacters(in: .whitespaces))"
            case "num", "si", "unit":
                return argument()
            case "hspace", "vspace":
                if next == "*" { index += 1 }
                _ = rawArgument()
                return " "
            case "label":
                _ = rawArgument()
                return ""
            case "tag":
                return " (\(rawArgument()))"
            case "begin":
                let environment = rawArgument()
                environments.append(environment)
                if ["array", "tabular", "alignat", "alignat*", "alignedat"].contains(environment) { _ = rawArgument() }
                return MathText.brackets[environment]?.open ?? ""
            case "end":
                let environment = rawArgument()
                if !environments.isEmpty { environments.removeLast() }
                return MathText.brackets[environment]?.close ?? ""
            case "pmod":
                return " (mod \(argument()))"
            default:
                if MathText.functions.contains(name) {
                    wroteName = true
                    return spacedName(name)
                }
                if let relation = MathText.relations[name] { return " \(relation) " }
                if let symbol = MathText.symbols[name] { return symbol }
                metUnknown = true
                return "\\" + name
            }
        }

        /// "sin θ", but "sin(x)" and "sin²".
        private func spacedName(_ name: String) -> String {
            guard let next, next == "\\" || next == "{" || next.isLetter || next.isNumber else { return name }
            return name + " "
        }
    }

    /// "a/b", with brackets around what would otherwise read differently.
    private static func fraction(_ top: String, _ bottom: String) -> String {
        let isPlain = top.allSatisfy { $0.isLetter || $0.isNumber || scripts.contains($0) }
        let isDifferential = bottom.count == 2 && (bottom.first == "d" || bottom.first == "∂")
        return (isPlain ? top : "(\(top))") + "/" + (isDifferential || isSingleTerm(bottom) ? bottom : "(\(bottom))")
    }

    /// A number, or one letter with its scripts: "12", "x", "aᵢ²".
    private static func isSingleTerm(_ text: String) -> Bool {
        if text.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }) { return true }
        let rest = text.drop { $0 == "√" }
        guard let first = rest.first, first.isLetter || first.isNumber else { return false }
        return rest.dropFirst().allSatisfy { scripts.contains($0) }
    }

    /// What's in `\ce{…}`: "H2SO4" is H₂SO₄, "SO4^2-" is SO₄²⁻ and "->" an
    /// arrow.
    static func chemistry(_ source: String) -> String {
        var text = source
        for (written, arrow) in [("<=>", " ⇌ "), ("<->", " ↔ "), ("->", " → "), ("<-", " ← ")] {
            text = text.replacingOccurrences(of: written, with: arrow)
        }
        let characters = Array(text)
        var result = ""
        var index = 0
        /// Whether a number here counts atoms, rather than molecules.
        var followsElement = false
        while index < characters.count {
            let character = characters[index]
            index += 1
            if character == "^" {
                while index < characters.count, "0123456789+-".contains(characters[index]) {
                    result += scripted(String(characters[index]), raised: true) ?? ""
                    index += 1
                }
            } else if character == "_" {
                followsElement = true
            } else if followsElement, character.isASCII, character.isNumber {
                result += scripted(String(character), raised: false) ?? String(character)
            } else if followsElement, "+-".contains(character), index == characters.count || characters[index] == " " {
                result += scripted(String(character), raised: true) ?? String(character)
            } else {
                result.append(character)
                followsElement = character.isLetter || character == ")" || character == "]"
            }
        }
        return result
    }

    // MARK: - Characters

    /// `text` in raised or lowered characters; nil unless there's one for
    /// each of its own.
    static func scripted(_ text: String, raised: Bool) -> String? {
        let table = raised ? superscripts : subscripts
        let characters = text.compactMap { table[$0] }
        return characters.count == text.count ? String(characters) : nil
    }

    private static let superscripts = table(
        "0123456789+-=()abcdefghijklmnoprstuvwxyzABDEGHIJKLMNOPRTUVWβγδθ",
        "⁰¹²³⁴⁵⁶⁷⁸⁹⁺⁻⁼⁽⁾ᵃᵇᶜᵈᵉᶠᵍʰⁱʲᵏˡᵐⁿᵒᵖʳˢᵗᵘᵛʷˣʸᶻᴬᴮᴰᴱᴳᴴᴵᴶᴷᴸᴹᴺᴼᴾᴿᵀᵁⱽᵂᵝᵞᵟᶿ"
    )
    private static let subscripts = table(
        "0123456789+-=(),aehijklmnoprstuvxβγρφχ",
        "₀₁₂₃₄₅₆₇₈₉₊₋₌₍₎,ₐₑₕᵢⱼₖₗₘₙₒₚᵣₛₜᵤᵥₓᵦᵧᵨᵩᵪ"
    )
    private static let scripts = Set(superscripts.values).union(subscripts.values).subtracting([","])
    private static let blackboard = table("ABCDEFHIKNPQRZ", "𝔸𝔹ℂ𝔻𝔼𝔽ℍ𝕀𝕂ℕℙℚℝℤ")

    private static func table(_ from: String, _ to: String) -> [Character: Character] {
        Dictionary(zip(from, to), uniquingKeysWith: { first, _ in first })
    }

    private static let accents: [String: String] = [
        "hat": "\u{302}", "widehat": "\u{302}", "bar": "\u{304}", "overline": "\u{304}",
        "vec": "\u{20D7}", "overrightarrow": "\u{20D7}", "tilde": "\u{303}", "widetilde": "\u{303}",
        "dot": "\u{307}", "ddot": "\u{308}",
        "acute": "\u{301}", "grave": "\u{300}", "breve": "\u{306}", "check": "\u{30C}", "mathring": "\u{30A}",
    ]

    private static let tabular: Set<String> = [
        "matrix", "pmatrix", "bmatrix", "Bmatrix", "vmatrix", "Vmatrix", "smallmatrix", "array", "tabular", "cases", "dcases", "rcases",
    ]
    private static let brackets: [String: (open: String, close: String)] = [
        "pmatrix": ("(", ")"), "bmatrix": ("[", "]"), "Bmatrix": ("{", "}"),
        "vmatrix": ("|", "|"), "Vmatrix": ("‖", "‖"), "cases": ("{ ", ""), "dcases": ("{ ", ""), "rcases": ("", " }"),
    ]

    private static let functions: Set<String> = [
        "sin", "cos", "tan", "cot", "sec", "csc", "arcsin", "arccos", "arctan", "sinh", "cosh", "tanh",
        "log", "ln", "lg", "exp", "lim", "limsup", "liminf", "max", "min", "sup", "inf", "arg", "det",
        "dim", "ker", "deg", "gcd", "Pr", "coth", "hom", "argmax", "argmin",
    ]

    /// Written with a space on either side, whatever the source has.
    private static let relations: [String: String] = [
        "leq": "≤", "le": "≤", "leqslant": "≤", "geq": "≥", "ge": "≥", "geqslant": "≥", "neq": "≠", "ne": "≠",
        "approx": "≈", "equiv": "≡", "sim": "∼", "simeq": "≃", "cong": "≅", "propto": "∝", "ll": "≪", "gg": "≫",
        "lt": "<", "gt": ">", "times": "×", "div": "÷", "pm": "±", "mp": "∓",
        "in": "∈", "notin": "∉", "ni": "∋", "subset": "⊂", "subseteq": "⊆", "supset": "⊃", "supseteq": "⊇",
        "cup": "∪", "cap": "∩", "setminus": "∖", "land": "∧", "wedge": "∧", "lor": "∨", "vee": "∨",
        "oplus": "⊕", "otimes": "⊗", "mid": "|", "parallel": "∥", "perp": "⊥", "models": "⊨", "vdash": "⊢",
        "to": "→", "rightarrow": "→", "longrightarrow": "→", "leftarrow": "←", "gets": "←",
        "leftrightarrow": "↔", "Rightarrow": "⇒", "Longrightarrow": "⇒", "implies": "⇒", "Leftarrow": "⇐",
        "impliedby": "⇐", "Leftrightarrow": "⇔", "iff": "⇔", "mapsto": "↦", "rightleftharpoons": "⇌",
        "bmod": "mod", "mod": "mod", "coloneqq": "≔", "longleftrightarrow": "↔", "Longleftrightarrow": "⇔",
        "longleftarrow": "←", "longmapsto": "↦", "hookrightarrow": "↪", "rightharpoonup": "⇀", "leadsto": "⇝",
        "nRightarrow": "⇏", "nmid": "∤", "nparallel": "∦", "nsubseteq": "⊈", "subsetneq": "⊊", "supsetneq": "⊋",
        "prec": "≺", "succ": "≻", "preceq": "⪯", "succeq": "⪰", "lesssim": "≲", "gtrsim": "≳", "asymp": "≍",
        "doteq": "≐", "triangleq": "≜", "odot": "⊙", "ominus": "⊖", "uplus": "⊎", "sqcup": "⊔", "sqcap": "⊓",
        "trianglelefteq": "⊴", "Join": "⋈", "bowtie": "⋈", "vDash": "⊨", "smallsetminus": "∖",
    ]

    private static let symbols: [String: String] = [
        "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ε", "varepsilon": "ε", "zeta": "ζ",
        "eta": "η", "theta": "θ", "vartheta": "ϑ", "iota": "ι", "kappa": "κ", "lambda": "λ", "mu": "μ",
        "nu": "ν", "xi": "ξ", "pi": "π", "rho": "ρ", "varrho": "ϱ", "sigma": "σ", "varsigma": "ς", "tau": "τ",
        "upsilon": "υ", "phi": "φ", "varphi": "φ", "chi": "χ", "psi": "ψ", "omega": "ω",
        "Gamma": "Γ", "Delta": "Δ", "Theta": "Θ", "Lambda": "Λ", "Xi": "Ξ", "Pi": "Π", "Sigma": "Σ",
        "Upsilon": "Υ", "Phi": "Φ", "Psi": "Ψ", "Omega": "Ω",
        "sum": "∑", "prod": "∏", "coprod": "∐", "int": "∫", "iint": "∬", "iiint": "∭", "oint": "∮",
        "partial": "∂", "nabla": "∇", "infty": "∞", "cdot": "·", "ast": "*", "star": "⋆", "circ": "∘",
        "bullet": "•", "prime": "′", "degree": "°", "angle": "∠", "triangle": "△", "square": "□", "blacksquare": "■",
        "forall": "∀", "exists": "∃", "nexists": "∄", "neg": "¬", "lnot": "¬", "emptyset": "∅", "varnothing": "∅",
        "therefore": "∴", "because": "∵", "top": "⊤", "bot": "⊥", "dagger": "†", "checkmark": "✓",
        "hbar": "ℏ", "AA": "Å", "bigcup": "⋃", "bigcap": "⋂", "bigoplus": "⨁", "bigotimes": "⨂", "bigvee": "⋁", "bigwedge": "⋀", "bigsqcup": "⨆",
        "clubsuit": "♣", "diamondsuit": "♦", "heartsuit": "♥", "spadesuit": "♠", "bigcirc": "◯", "bigtriangleup": "△",
        "mho": "℧", "swarrow": "↙", "nwarrow": "↖", "thinspace": " ", "enspace": " ", "imath": "ı", "jmath": "ȷ", "pounds": "£", "euro": "€", "S": "§", "ell": "ℓ", "Re": "ℜ", "Im": "ℑ", "aleph": "ℵ", "wp": "℘",
        "ldots": "…", "dots": "…", "cdots": "⋯", "vdots": "⋮", "ddots": "⋱", "dotsc": "…", "dotsb": "⋯",
        "langle": "⟨", "rangle": "⟩", "lfloor": "⌊", "rfloor": "⌋", "lceil": "⌈", "rceil": "⌉",
        "lvert": "|", "rvert": "|", "vert": "|", "lVert": "‖", "rVert": "‖", "Vert": "‖",
        "lbrace": "{", "rbrace": "}", "uparrow": "↑", "downarrow": "↓", "nearrow": "↗", "searrow": "↘",
        "oiint": "∯", "Box": "□", "Diamond": "◇", "diamond": "⋄", "measuredangle": "∡", "complement": "∁",
        "sharp": "♯", "flat": "♭", "dotsm": "⋯", "dotsi": "⋯",
        "quad": " ", "qquad": " ", "space": " ", "colon": ":", "backslash": "\\",
    ]
}
