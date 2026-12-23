//
//  DiagramText.swift
//  LocalMind
//
//  What can be told about a Mermaid diagram from its text.
//

import Foundation

nonisolated enum DiagramText {
    /// Whether a code block is a diagram. Some models leave out the language.
    static func isDiagram(_ code: String, language: String) -> Bool {
        switch language.trimmingCharacters(in: .whitespaces).lowercased() {
        case "mermaid", "mmd": return !code.allSatisfy(\.isWhitespace)
        case "", "text", "plaintext":
            return code.prefixMatch(of: #/\s*(?:(?:graph|flowchart)\s+(?:TD|TB|LR|RL|BT)\b|(?:sequenceDiagram|classDiagram|stateDiagram(?:-v2)?|erDiagram)\s*\n)/#) != nil
        default: return false
        }
    }

    // MARK: Putting right

    /// The diagram with the slips models often make put right, for when
    /// Mermaid takes them for a mistake: `A[User (browser)]`, where a label
    /// with brackets needs quotes, `A → B`, `// a comment`. Nil when nothing
    /// was changed.
    static func repaired(_ code: String) -> String? {
        var lines = code.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        // The language, written again inside the block.
        if let first = lines.firstIndex(where: { !$0.allSatisfy(\.isWhitespace) }),
           lines[first].trimmingCharacters(in: .whitespaces).lowercased() == "mermaid" {
            lines.remove(at: first)
        }
        lines.removeAll { $0.contains(#/^\s*(?:\/\/|#(?!\w*;))/#) }
        let start = lines.lazy.map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.hasPrefix("%%") && $0 != "---" && !$0.contains(#/^\w+:\s/#) } ?? ""
        switch start.prefix(while: \.isLetter) {
        case "graph", "flowchart":
            lines = lines.map(repairedFlow)
        case "pie":
            lines = lines.map { line in
                guard let match = line.wholeMatch(of: #/(\s*)(.+?)\s*:\s*([0-9.]+)\s*%?\s*/#) else { return line }
                let name = String(match.2).trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”"))
                return "\(match.1)\"\(name)\" : \(match.3)"
            }
        case "sequenceDiagram":
            // A semicolon ends the message.
            lines = lines.map { line in
                guard let match = line.wholeMatch(of: #/(.*?(?:>>|->|-\)|-x|Note [^:]*).*?:)(.*)/#) else { return line }
                return match.1 + String(match.2).replacing(#/;(?=.)/#) { _ in "#59;" }
            }
        default: break
        }
        let repaired = lines.joined(separator: "\n")
        return repaired == code ? nil : repaired
    }

    private static func repairedFlow(_ line: String) -> String {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("%%") || trimmed.contains(#/^(?:graph|flowchart|style|classDef|class|linkStyle|click|direction)\b/#) { return line }
        if let match = line.wholeMatch(of: #/(\s*subgraph\s+)([^"\[]*[(){}:][^"\[]*)/#) {
            return "\(match.1)\"\(match.2.trimmingCharacters(in: .whitespaces))\""
        }
        // "A --> B: words", as a sequence diagram has it.
        if let match = line.wholeMatch(of: #/(\s*\w+)\s*-{1,2}>\s*(\w+)\s*:\s+([^:|]+)/#) {
            return "\(match.1) -->|\(quoted(String(match.3)))| \(match.2)"
        }

        var result = ""
        var outside = ""
        var rest = line[...]
        func flush() {
            var text = outside.replacing(#/\s(?:\/\/|#)\s.*$/#, with: "")
            text = text.replacing(#/\s*(?:→|⟶|⇒|—>|–>)\s*/#, with: " --> ")
            text = text.replacing(#/(^|[^-.=<])->/#) { "\($0.1)-->" }
            // A keyword, which can't be the name of a step.
            text = text.replacing(#/(>\s*|\|\s*|&\s*|^\s*)end(?=\s*(?:$|[-&;]|=))/#) { match in
                match.1.allSatisfy(\.isWhitespace) && outside.allSatisfy { $0.isLetter || $0.isWhitespace } && result.isEmpty && rest.isEmpty
                    ? String(match.0) : "\(match.1)End"
            }
            result += text
            outside = ""
        }
        while let character = rest.first {
            if character == "|", let close = rest.dropFirst().firstIndex(of: "|") {
                let label = String(rest[rest.index(after: rest.startIndex)..<close])
                flush()
                result += "|\(needsQuotes(label) ? quoted(label) : label)|"
                rest = rest[rest.index(after: close)...]
                continue
            }
            if let closer = closers[character], outside.last.map({ $0.isLetter || $0.isNumber || $0 == "_" }) == true,
               let close = end(of: rest, opener: character, closer: closer) {
                let label = String(rest[rest.index(after: rest.startIndex)..<close])
                if outside.hasSuffix("end"), outside.dropLast(3).last.map({ $0.isLetter || $0.isNumber || $0 == "_" }) != true {
                    outside = outside.dropLast(3) + "End"
                }
                flush()
                result += "\(character)\(isShape(label) || !needsQuotes(label) ? label : quoted(label))\(closer)"
                rest = rest[rest.index(after: close)...]
                // What follows a label directly isn't a name.
                continue
            }
            outside.append(character)
            rest = rest.dropFirst()
        }
        flush()
        return result
    }

    private static let closers: [Character: Character] = ["[": "]", "(": ")", "{": "}"]

    /// Where the label that `text` begins with ends, brackets in it counted.
    private static func end(of text: Substring, opener: Character, closer: Character) -> Substring.Index? {
        var depth = 0
        var isQuoted = false
        for index in text.indices {
            let character = text[index]
            if character == "\"" { isQuoted.toggle() }
            if isQuoted { continue }
            if character == opener { depth += 1 }
            if character == closer {
                depth -= 1
                if depth == 0 { return index }
            }
        }
        return nil
    }

    /// `[(a database)]`, `((a circle))` and the like, whose second pair of
    /// brackets isn't part of the label.
    private static func isShape(_ label: String) -> Bool {
        guard label.count > 2, let first = label.first, let last = label.last else { return false }
        return closers[first] == last || ("/\\".contains(first) && "/\\".contains(last))
    }

    private static func needsQuotes(_ label: String) -> Bool {
        let label = label.trimmingCharacters(in: .whitespaces)
        if label.isEmpty { return true }
        if label.count > 1, label.hasPrefix("\""), label.hasSuffix("\""), !label.dropFirst().dropLast().contains("\"") { return false }
        return label.contains { "()[]{}\"|".contains($0) }
    }

    private static func quoted(_ label: String) -> String {
        var label = label.trimmingCharacters(in: .whitespaces)
        if label.count > 1, label.hasPrefix("\""), label.hasSuffix("\"") { label = String(label.dropFirst().dropLast()) }
        return "\"\(label.isEmpty ? " " : label.replacingOccurrences(of: "\"", with: "#quot;"))\""
    }

    // MARK: Exports

    static func diagrams(in text: String) -> [String] {
        guard text.contains("```") || text.contains("~~~") else { return [] }
        return MarkdownFence.segments(of: text).compactMap(diagram)
    }

    /// `text` with the diagrams that have a picture as that picture.
    static func replacing(_ pictures: [String: Data], in text: String) -> String {
        MarkdownFence.segments(of: text).map { segment in
            switch segment {
            case .prose(let lines):
                return lines.joined(separator: "\n")
            case .code(let fence, let lines):
                if let code = diagram(segment), let picture = pictures[code] {
                    return "\n![Diagram](data:image/png;base64,\(picture.base64EncodedString()))\n"
                }
                let indent = String(repeating: " ", count: fence.indent)
                let marks = String(repeating: fence.marker, count: fence.length)
                return ([indent + marks + fence.info] + lines + [indent + marks]).joined(separator: "\n")
            }
        }.joined(separator: "\n")
    }

    private static func diagram(_ segment: MarkdownFence.Segment) -> String? {
        guard case .code(let fence, let lines) = segment else { return nil }
        let code = lines.map(fence.unindented).joined(separator: "\n")
        return isDiagram(code, language: fence.language) ? code : nil
    }

    /// How many dots a PNG has to a point: a diagram is drawn with two, and
    /// came out twice its size in a file. One when it doesn't say.
    static func dotsPerPoint(png: Data) -> Double {
        let bytes = [UInt8](png.prefix(4096))
        guard bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) else { return 1 }
        func number(at index: Int) -> Int { bytes[index..<index + 4].reduce(0) { $0 << 8 | Int($1) } }
        var index = 8
        while index + 17 <= bytes.count {
            let length = number(at: index)
            let name = String(decoding: bytes[index + 4..<index + 8], as: UTF8.self)
            if name == "IDAT" { return 1 }
            if name == "pHYs" {
                guard bytes[index + 16] == 1 else { return 1 } // per metre
                let dots = Double(number(at: index + 8)) * 0.0254 / 72
                return dots > 1.05 ? dots : 1
            }
            index += length + 12
        }
        return 1
    }

    static func pixelsWide(png: Data) -> Int? {
        let bytes = [UInt8](png.prefix(24))
        guard bytes.count == 24, bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) else { return nil }
        return bytes[16..<20].reduce(0) { $0 << 8 | Int($1) }
    }
}
