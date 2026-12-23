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

    /// A flowchart with its labels in quotes. Models write
    /// `A[User (browser)]`, which Mermaid takes for a mistake: brackets in a
    /// label only go in quotes. Nil when there's nothing to put right.
    static func quotingLabels(_ code: String) -> String? {
        guard code.contains(#/(?m)^\s*(?:graph|flowchart)\b/#) else { return nil }
        let lines = code.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            guard !line.contains("%%") else { return String(line) }
            var line = String(line)
            // [label], but not the [(database)], [[box]] and [/slanted/] shapes.
            line = line.replacing(#/(\w)\[([^\]"\[(\/\\][^\]"\[]*[(){}][^\]"\[]*)\]/#) { "\($0.1)[\"\($0.2)\"]" }
            // {label}, but not {{hexagon}}.
            line = line.replacing(#/(\w)\{([^}"{][^}"{]*[()\[\]][^}"{]*)\}/#) { "\($0.1){\"\($0.2)\"}" }
            // (label (more)), but not ((circle)) and ([stadium]).
            line = line.replacing(#/(\w)\(([^()"\[]+\([^()"]*\)[^()"]*)\)(?=\s|$|;|&|-|=|:)/#) { "\($0.1)(\"\($0.2)\")" }
            // |the words on an arrow|
            line = line.replacing(#/\|([^|"]*[(){}\[\]][^|"]*)\|/#) { "|\"\($0.1)\"|" }
            return line
        }
        let quoted = lines.joined(separator: "\n")
        return quoted == code ? nil : quoted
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
