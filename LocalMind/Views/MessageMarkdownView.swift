//
//  MessageMarkdownView.swift
//  LocalMind
//

import SwiftUI
import AppKit

nonisolated enum MarkdownBlock: Hashable, Sendable {
    case text(String)
    case code(language: String, code: String)
    case image(source: String)
    case heading(level: Int, text: String)
    case rule
    case table(MarkdownTable)
}

/// A GitHub-style pipe table.
nonisolated struct MarkdownTable: Hashable, Sendable {
    enum Alignment: Hashable, Sendable { case leading, center, trailing }

    var header: [String]
    var alignments: [Alignment]
    /// Each row has exactly as many cells as the header.
    var rows: [[String]]
}

struct MessageMarkdownView: View {
    let text: String

    private var blocks: [MarkdownBlock] { Self.parse(text) }

    /// Splits a message into renderable blocks. `Text` only understands
    /// inline markdown, so headings, rules, tables, fenced code and images are
    /// lifted out here; they used to show as raw "##", "---" and pipes.
    nonisolated static func parse(_ text: String) -> [MarkdownBlock] {
        var result: [MarkdownBlock] = []
        let components = text.components(separatedBy: "```")

        for (index, component) in components.enumerated() {
            if index % 2 == 0 {
                let trimmed = component.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                for block in splitTextAndImages(trimmed) {
                    if case .text(let run) = block {
                        result.append(contentsOf: splitHeadingsAndRules(run))
                    } else {
                        result.append(block)
                    }
                }
            } else {
                let lines = component.components(separatedBy: .newlines)
                if let firstLine = lines.first {
                    let language = firstLine.trimmingCharacters(in: .whitespaces)
                    let code = codeBody(
                        Array(lines.dropFirst()),
                        fenceIndent: fenceIndent(before: components[index - 1])
                    )
                    result.append(.code(language: language, code: code))
                }
            }
        }
        return result
    }

    /// The spaces in front of an opening fence: the end of the text before it,
    /// when that's only spaces (a fence inside a list item).
    private nonisolated static func fenceIndent(before text: String) -> Int {
        let lastLine = text.split(separator: "\n", omittingEmptySubsequences: false).last ?? ""
        return lastLine.allSatisfy { $0 == " " } ? lastLine.count : 0
    }

    /// A fence's lines as code. Indentation is kept: trimming all whitespace
    /// stripped the first line's, so an indented snippet came out skewed.
    /// As in CommonMark, a fence indented N spaces takes up to N off each line.
    nonisolated static func codeBody(_ lines: [String], fenceIndent: Int) -> String {
        var lines = lines.map { line -> String in
            let spaces = min(fenceIndent, line.prefix(while: { $0 == " " }).count)
            return String(line.dropFirst(spaces))
        }
        while let first = lines.first, first.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeFirst() }
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
        return lines.joined(separator: "\n")
    }

    /// Lifts ATX headings ("## Title"), thematic breaks ("---") and pipe
    /// tables out of a text run; everything else stays together as
    /// inline-markdown text.
    nonisolated static func splitHeadingsAndRules(_ text: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var buffer: [String] = []
        func flush() {
            let joined = buffer.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty { blocks.append(.text(joined)) }
            buffer.removeAll()
        }
        let lines = text.components(separatedBy: "\n")
        var index = 0
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let found = table(in: lines, at: index) {
                flush()
                blocks.append(.table(found.0))
                index = found.1
                continue
            }
            index += 1
            if let level = headingLevel(of: trimmed) {
                flush()
                var title = trimmed.dropFirst(level).trimmingCharacters(in: .whitespaces)
                // A closing run of #s is decoration ("## Title ##").
                while title.hasSuffix("#") { title.removeLast() }
                blocks.append(.heading(level: level, text: title.trimmingCharacters(in: .whitespaces)))
            } else if isRule(trimmed) {
                flush()
                blocks.append(.rule)
            } else {
                buffer.append(line)
            }
        }
        flush()
        return blocks
    }

    /// 1–6 for "# " … "###### "; nil otherwise ("#hashtag" isn't a heading).
    nonisolated static func headingLevel(of line: String) -> Int? {
        let hashes = line.prefix(while: { $0 == "#" }).count
        guard (1...6).contains(hashes) else { return nil }
        let rest = line.dropFirst(hashes)
        guard let first = rest.first, first == " " || first == "\t" else { return nil }
        guard !rest.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return hashes
    }

    /// A table whose header row is `lines[index]`, and the index of the
    /// first line after it. As on GitHub, the header must be followed by a
    /// delimiter row ("|---|:-:|") with the same number of cells; the body
    /// runs until a blank line or a line without a pipe.
    nonisolated static func table(in lines: [String], at index: Int) -> (MarkdownTable, Int)? {
        guard index + 1 < lines.count, lines[index].contains("|"),
              let alignments = delimiterAlignments(lines[index + 1]) else { return nil }
        let header = tableCells(lines[index])
        guard header.count == alignments.count else { return nil }
        var rows: [[String]] = []
        var next = index + 2
        while next < lines.count {
            let line = lines[next]
            guard line.contains("|"), !line.trimmingCharacters(in: .whitespaces).isEmpty else { break }
            let cells = tableCells(line)
            rows.append((0..<header.count).map { $0 < cells.count ? cells[$0] : "" })
            next += 1
        }
        return (MarkdownTable(header: header, alignments: alignments, rows: rows), next)
    }

    /// The column alignments a delimiter row sets, or nil if it isn't one.
    private nonisolated static func delimiterAlignments(_ line: String) -> [MarkdownTable.Alignment]? {
        guard line.contains("|") else { return nil }
        var alignments: [MarkdownTable.Alignment] = []
        for cell in tableCells(line) {
            let dashes = cell.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            guard !dashes.isEmpty, dashes.allSatisfy({ $0 == "-" }) else { return nil }
            switch (cell.hasPrefix(":"), cell.hasSuffix(":")) {
            case (true, true): alignments.append(.center)
            case (false, true): alignments.append(.trailing)
            default: alignments.append(.leading)
            }
        }
        return alignments
    }

    /// A row's cells, split on pipes; the outer pipes are optional and `\|`
    /// is a pipe inside a cell.
    nonisolated static func tableCells(_ line: String) -> [String] {
        var row = Substring(line.trimmingCharacters(in: .whitespaces))
        if row.hasPrefix("|") { row = row.dropFirst() }
        if row.hasSuffix("|"), !row.hasSuffix("\\|") { row = row.dropLast() }
        var cells: [String] = []
        var current = ""
        var characters = row.makeIterator()
        while let character = characters.next() {
            if character == "\\" {
                guard let following = characters.next() else { current.append(character); break }
                if following != "|" { current.append(character) }
                current.append(following)
            } else if character == "|" {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(character)
            }
        }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        return cells
    }

    private nonisolated static func isRule(_ line: String) -> Bool {
        let compact = line.filter { $0 != " " }
        guard compact.count >= 3, let first = compact.first, "-*_".contains(first) else { return false }
        return compact.allSatisfy { $0 == first }
    }

    /// Splits a text run on `![alt](src)` image markers and returns alternating
    /// text and image blocks. The src can be an http(s) URL or a `data:` URI.
    private nonisolated static func splitTextAndImages(_ text: String) -> [MarkdownBlock] {
        let pattern = #"!\[[^\]]*\]\(([^)]+)\)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return [.text(text)]
        }

        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return [.text(text)] }

        var blocks: [MarkdownBlock] = []
        var cursor = 0

        for match in matches {
            if match.range.location > cursor {
                let textRange = NSRange(location: cursor, length: match.range.location - cursor)
                let chunk = ns.substring(with: textRange).trimmingCharacters(in: .whitespacesAndNewlines)
                if !chunk.isEmpty { blocks.append(.text(chunk)) }
            }
            let src = ns.substring(with: match.range(at: 1))
            blocks.append(.image(source: src))
            cursor = match.range.location + match.range.length
        }

        if cursor < ns.length {
            let chunk = ns.substring(with: NSRange(location: cursor, length: ns.length - cursor))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !chunk.isEmpty { blocks.append(.text(chunk)) }
        }

        return blocks
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .text(let t):
                    Text(LocalizedStringKey(t))
                        .font(AppTheme.Typography.body)
                        .foregroundStyle(AppTheme.Colors.textPrimary)
                        .textSelection(.enabled)
                case .code(let lang, let code):
                    CodeBlockView(language: lang, code: code)
                case .image(let source):
                    InlineImageView(source: source)
                case .heading(let level, let title):
                    Text(LocalizedStringKey(title))
                        .font(Self.headingFont(level))
                        .foregroundStyle(AppTheme.Colors.textPrimary)
                        .textSelection(.enabled)
                        .padding(.top, level <= 2 ? AppTheme.Spacing.xs : 0)
                case .rule:
                    Divider()
                case .table(let table):
                    MarkdownTableView(table: table)
                }
            }
        }
    }
}

extension MessageMarkdownView {
    static func headingFont(_ level: Int) -> Font {
        switch level {
        case 1: return .system(size: 20, weight: .bold)
        case 2: return .system(size: 17, weight: .bold)
        case 3: return .system(size: 15, weight: .semibold)
        default: return .system(size: 14, weight: .semibold)
        }
    }
}

struct MarkdownTableView: View {
    let table: MarkdownTable

    var body: some View {
        Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow {
                ForEach(Array(table.header.enumerated()), id: \.offset) { column, cell in
                    self.cell(cell, column: column, isHeader: true)
                }
            }
            ForEach(Array(table.rows.enumerated()), id: \.offset) { _, row in
                Divider()
                GridRow {
                    ForEach(Array(row.enumerated()), id: \.offset) { column, cell in
                        self.cell(cell, column: column, isHeader: false)
                    }
                }
            }
        }
        .textSelection(.enabled)
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadiusSmall))
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadiusSmall)
                .stroke(AppTheme.Colors.border, lineWidth: 1)
        )
    }

    private func cell(_ text: String, column: Int, isHeader: Bool) -> some View {
        let alignment = column < table.alignments.count ? table.alignments[column] : .leading
        return Text(LocalizedStringKey(text))
            .font(.system(size: 13, weight: isHeader ? .semibold : .regular))
            .foregroundStyle(AppTheme.Colors.textPrimary)
            .multilineTextAlignment(Self.textAlignment(alignment))
            .padding(.horizontal, AppTheme.Spacing.sm)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: Self.frameAlignment(alignment))
            .background(isHeader ? AppTheme.Colors.codeHeader : Color.clear)
    }

    private static func textAlignment(_ alignment: MarkdownTable.Alignment) -> TextAlignment {
        switch alignment {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    private static func frameAlignment(_ alignment: MarkdownTable.Alignment) -> Alignment {
        switch alignment {
        case .leading: return .topLeading
        case .center: return .top
        case .trailing: return .topTrailing
        }
    }
}

struct InlineImageView: View {
    let source: String
    /// Remote images wait for a click. Fetching them as soon as an answer
    /// rendered let a model — or a web page a tool read into the chat —
    /// smuggle conversation text out in the image's URL.
    @State private var allowRemote = false

    var body: some View {
        if source.hasPrefix("data:") {
            if let image = decodeDataURI(source) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 480)
                    .cornerRadius(AppTheme.Dimensions.cornerRadiusSmall)
            } else {
                Text("⚠️ Could not decode image")
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(.secondary)
            }
        } else if let url = URL(string: source),
                  let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" {
            if allowRemote {
                remoteImage(url)
            } else {
                Button {
                    allowRemote = true
                } label: {
                    Label("Load image from \(url.host ?? "the web")", systemImage: "photo")
                        .font(AppTheme.Typography.captionSecondary)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(source)
            }
        } else {
            Text("⚠️ Image not shown: \(source.prefix(80))")
                .font(AppTheme.Typography.captionSecondary)
                .foregroundStyle(.secondary)
        }
    }

    private func remoteImage(_ url: URL) -> some View {
        AsyncImage(url: url) { phase in
            switch phase {
            case .empty:
                ProgressView().frame(maxWidth: 480, minHeight: 100)
            case .success(let image):
                image
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 480)
                    .cornerRadius(AppTheme.Dimensions.cornerRadiusSmall)
            case .failure:
                Text("⚠️ Failed to load image")
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(.secondary)
            @unknown default:
                EmptyView()
            }
        }
    }

    private func decodeDataURI(_ uri: String) -> NSImage? {
        guard let commaIdx = uri.firstIndex(of: ",") else { return nil }
        let base64Part = String(uri[uri.index(after: commaIdx)...])
        guard let data = Data(base64Encoded: base64Part) else { return nil }
        return NSImage(data: data)
    }
}

struct CodeBlockView: View {
    let language: String
    let code: String

    @State private var didCopy = false
    @State private var isHovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                if !language.isEmpty {
                    Text(language.uppercased())
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(action: copyToClipboard) {
                    Image(systemName: didCopy ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 12))
                        .foregroundStyle(didCopy ? .green : .secondary)
                        .padding(4)
                        .background(isHovering ? AppTheme.Colors.hover : Color.clear)
                        .cornerRadius(4)
                }
                .buttonStyle(.plain)
                .onHover { isHovering = $0 }
                .help(didCopy ? "Copied" : "Copy code")
                .accessibilityLabel(didCopy ? "Copied" : "Copy code")
            }
            .padding(.horizontal, AppTheme.Spacing.md)
            .padding(.vertical, AppTheme.Spacing.sm)
            .background(AppTheme.Colors.codeHeader)

            Text(code)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(AppTheme.Colors.textPrimary)
                .padding(AppTheme.Spacing.md)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(AppTheme.Colors.codeBackground)
        .cornerRadius(AppTheme.Dimensions.cornerRadiusSmall)
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadiusSmall)
                .stroke(AppTheme.Colors.border, lineWidth: 1)
        )
    }

    private func copyToClipboard() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(code, forType: .string)
        withAnimation { didCopy = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            withAnimation { didCopy = false }
        }
    }
}
