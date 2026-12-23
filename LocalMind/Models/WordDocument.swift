//
//  WordDocument.swift
//  LocalMind
//
//  Answers and whole chats as Word documents (.docx): a letter or a report
//  a model wrote is mostly wanted in Word or Pages, and came out of the chat
//  only as Markdown, a web page or a PDF nobody can edit. Headings are real
//  headings, lists real lists that renumber, tables real tables.
//
//  A .docx is a zip of XML files. Both are written here; AppKit can write
//  one too, but without its pictures and with headings that are only big text.
//

import Foundation

nonisolated struct WordDocument {
    /// A picture in a format Word reads, with its size in pixels.
    nonisolated struct Picture: Sendable {
        var jpeg: Data
        var width: Int
        var height: Int
    }

    /// A stretch of text with one look.
    nonisolated struct Run: Equatable, Sendable {
        var text: String
        var isBold = false
        var isItalic = false
        var isStruck = false
        var isCode = false
        var link: String?
        /// "9B2393"
        var color: String?
    }

    /// The paper, in points.
    let paper: CGSize
    private let title: String
    private var body = ""
    private var links: [String] = []
    private var pictures: [Picture] = []
    /// A numbering of its own for each numbered list: where it starts, by level.
    private var numberings: [(level: Int, start: Int)] = []
    private let readPicture: (Data) -> Picture?

    init(title: String, paper: CGSize, readPicture: @escaping (Data) -> Picture?) {
        self.title = title
        self.paper = paper
        self.readPicture = readPicture
    }

    // MARK: - Contents

    mutating func addTitle(_ text: String) {
        paragraph([Run(text: text)], style: "Title")
    }

    /// Who wrote what follows, in a chat.
    mutating func addSpeaker(_ name: String) {
        paragraph([Run(text: name)], style: "Speaker")
    }

    mutating func addNote(_ runs: [Run]) {
        paragraph(runs, style: "Note")
    }

    /// `headingOffset` makes room above for the titles of a whole chat.
    mutating func add(markdown: String, headingOffset: Int = 0) {
        for block in MessageMarkdownView.parse(markdown) { add(block, headingOffset: headingOffset, isQuoted: false) }
    }

    mutating func add(picture data: Data, description: String = "") {
        guard let picture = readPicture(data), picture.width > 0, picture.height > 0 else { return }
        pictures.append(picture)
        let number = pictures.count
        // At 96 pixels to the inch, no larger than the page's text.
        let scale = min(1, textWidth / 20 / (Double(picture.width) * 0.75), 600 / (Double(picture.height) * 0.75))
        let width = Int(Double(picture.width) * 9525 * scale), height = Int(Double(picture.height) * 9525 * scale)
        body += """
        <w:p><w:r><w:drawing><wp:inline distT="0" distB="0" distL="0" distR="0"><wp:extent cx="\(width)" cy="\(height)"/>\
        <wp:docPr id="\(number)" name="Picture \(number)" descr="\(Self.escape(description))"/>\
        <a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture"><pic:pic>\
        <pic:nvPicPr><pic:cNvPr id="\(number)" name="Picture \(number)"/><pic:cNvPicPr/></pic:nvPicPr>\
        <pic:blipFill><a:blip r:embed="rIdPicture\(number)"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill>\
        <pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="\(width)" cy="\(height)"/></a:xfrm>\
        <a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr></pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></w:r></w:p>
        """
    }

    private mutating func add(_ block: MarkdownBlock, headingOffset: Int, isQuoted: Bool) {
        let plain = isQuoted ? "Quote" : nil
        switch block {
        case .text(let text):
            paragraph(Self.runs(of: text), style: plain)
        case .heading(let level, let text):
            paragraph(Self.runs(of: text), style: "Heading\(min(level + headingOffset, 6))")
        case .code(let language, let code):
            paragraph(Self.highlighted(code, language: language), style: "Code")
        case .image(let source, let description):
            if source.lowercased().hasPrefix("data:image/"), let comma = source.firstIndex(of: ","),
               let data = Data(base64Encoded: String(source[source.index(after: comma)...])) {
                add(picture: data, description: description)
            } else {
                // Named rather than fetched, as in the other exports.
                let name = description.isEmpty ? source : description
                paragraph([Run(text: "Image: \(name)", link: Self.webLink(source))], style: plain)
            }
        case .rule:
            body += "<w:p><w:pPr><w:pBdr><w:bottom w:val=\"single\" w:sz=\"6\" w:space=\"1\" w:color=\"C8C8CC\"/></w:pBdr></w:pPr></w:p>"
        case .table(let table):
            add(table)
        case .list(let items):
            add(items)
        case .quote(let text):
            if !isQuoted, let blocks = MessageMarkdownView.quotedBlocks(text) {
                for inner in blocks { add(inner, headingOffset: headingOffset, isQuoted: true) }
            } else {
                paragraph(Self.runs(of: text), style: "Quote")
            }
        case .attachment(let name, _):
            // The name alone, as a PDF shows it: the text can be a whole book.
            paragraph([Run(text: "📄 \(name)")], style: "Note")
        }
    }

    private mutating func paragraph(_ runs: [Run], style: String? = nil, properties: String = "") {
        body += paragraphXML(runs, style: style, properties: properties)
    }

    private mutating func paragraphXML(_ runs: [Run], style: String?, properties: String = "") -> String {
        let name = style.map { "<w:pStyle w:val=\"\($0)\"/>" } ?? ""
        let settings = name + properties
        return "<w:p>" + (settings.isEmpty ? "" : "<w:pPr>\(settings)</w:pPr>") + runs.map { xml(for: $0) }.joined() + "</w:p>"
    }

    private mutating func xml(for run: Run) -> String {
        var look = ""
        if run.link != nil { look += "<w:rStyle w:val=\"Hyperlink\"/>" }
        if run.isCode { look += "<w:rFonts w:ascii=\"Courier New\" w:hAnsi=\"Courier New\" w:cs=\"Courier New\"/>" }
        if run.isBold { look += "<w:b/>" }
        if run.isItalic { look += "<w:i/>" }
        if run.isStruck { look += "<w:strike/>" }
        if let color = run.color { look += "<w:color w:val=\"\(color)\"/>" }
        if run.isCode { look += "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"F0F0F2\"/>" }

        var content = "", line = ""
        func flush() {
            if !line.isEmpty { content += "<w:t xml:space=\"preserve\">\(Self.escape(line))</w:t>" }
            line = ""
        }
        for character in run.text {
            if character.isNewline {
                flush()
                content += "<w:br/>"
            } else if character == "\t" {
                flush()
                content += "<w:tab/>"
            } else {
                line.append(character)
            }
        }
        flush()
        let xml = "<w:r>" + (look.isEmpty ? "" : "<w:rPr>\(look)</w:rPr>") + content + "</w:r>"
        guard let link = run.link else { return xml }
        let number = (links.firstIndex(of: link) ?? { links.append(link); return links.count - 1 }()) + 1
        return "<w:hyperlink r:id=\"rIdLink\(number)\">\(xml)</w:hyperlink>"
    }

    // MARK: Lists

    private mutating func add(_ items: [MarkdownListItem]) {
        /// The numbering going on at each level, and the number it's at.
        var going: [Int: (id: Int, last: Int)] = [:]
        for (index, item) in items.enumerated() {
            // The space a paragraph has goes after the last.
            let spacing = index == items.count - 1 ? "<w:spacing w:after=\"140\"/>" : ""
            let level = min(max(item.level, 0), 8)
            going = going.filter { $0.key <= level }
            var id: Int?
            if let number = Self.number(of: item.marker) {
                if let current = going[level], number == current.last + 1 {
                    going[level]?.last = number
                    id = current.id
                } else {
                    numberings.append((level, number))
                    // The first is the bullets'.
                    id = numberings.count + 1
                    going[level] = (numberings.count + 1, number)
                }
            } else {
                going[level] = nil
                if "•◦▪‣–-".contains(item.marker) { id = 1 }
            }
            if let id {
                paragraph(Self.runs(of: item.text), style: "ListParagraph",
                          properties: "<w:numPr><w:ilvl w:val=\"\(level)\"/><w:numId w:val=\"\(id)\"/></w:numPr>\(spacing)")
            } else {
                // A checkbox, or a marker Word wouldn't count on from.
                paragraph([Run(text: item.marker + "\t")] + Self.runs(of: item.text), style: "ListParagraph",
                          properties: "\(spacing)<w:ind w:left=\"\(360 * (level + 1))\" w:hanging=\"360\"/>")
            }
        }
    }

    /// 3 for "3." or "3)".
    static func number(of marker: String) -> Int? {
        guard let end = marker.last, end == "." || end == ")", let number = Int(marker.dropLast()), number >= 0, number < 32_000 else { return nil }
        return number
    }

    // MARK: Tables

    private mutating func add(_ table: MarkdownTable) {
        let rows = [table.header] + table.rows
        let columns = table.header.count
        guard columns > 0 else { return }
        // Wider where there's more to read.
        let shares = (0..<columns).map { column in
            Double(min(max(rows.map { $0.indices.contains(column) ? $0[column].count : 0 }.max() ?? 0, 6), 40))
        }
        let total = shares.reduce(0, +)
        let widths = shares.map { Int(textWidth * $0 / total) }

        body += """
        <w:tbl><w:tblPr><w:tblStyle w:val="TableGrid"/><w:tblW w:w="\(widths.reduce(0, +))" w:type="dxa"/>\
        <w:tblCellMar><w:top w:w="60" w:type="dxa"/><w:left w:w="100" w:type="dxa"/><w:bottom w:w="60" w:type="dxa"/><w:right w:w="100" w:type="dxa"/></w:tblCellMar>\
        </w:tblPr><w:tblGrid>
        """
        body += widths.map { "<w:gridCol w:w=\"\($0)\"/>" }.joined() + "</w:tblGrid>"
        for (index, row) in rows.enumerated() {
            let isHeader = index == 0
            body += "<w:tr><w:trPr><w:cantSplit/>" + (isHeader ? "<w:tblHeader/>" : "") + "</w:trPr>"
            for column in 0..<columns {
                let alignment = column < table.alignments.count ? table.alignments[column] : .leading
                let side = alignment == .leading ? "" : "<w:jc w:val=\"\(alignment == .center ? "center" : "right")\"/>"
                var runs = Self.runs(of: row.indices.contains(column) ? row[column] : "")
                if isHeader { for index in runs.indices { runs[index].isBold = true } }
                body += "<w:tc><w:tcPr><w:tcW w:w=\"\(widths[column])\" w:type=\"dxa\"/>"
                    + (isHeader ? "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"F2F2F4\"/>" : "") + "</w:tcPr>"
                body += paragraphXML(runs, style: "TableText", properties: side) + "</w:tc>"
            }
            body += "</w:tr>"
        }
        // Word joins two tables with nothing between them.
        body += "</w:tbl><w:p><w:pPr><w:pStyle w:val=\"TableText\"/></w:pPr></w:p>"
    }

    // MARK: Text

    /// Code in its colours, those of the other exports.
    static func highlighted(_ code: String, language: String) -> [Run] {
        guard let grammar = SyntaxHighlighter.grammar(for: language) else { return [Run(text: code)] }
        let characters = Array(code)
        var runs: [Run] = []
        var position = 0
        for token in SyntaxHighlighter.tokens(in: characters, grammar: grammar) {
            if token.range.lowerBound > position {
                runs.append(Run(text: String(characters[position..<token.range.lowerBound])))
            }
            let color: String
            switch token.kind {
            case .keyword: color = "9B2393"
            case .string, .removed: color = "C41A16"
            case .comment: color = "6E6E73"
            case .number: color = "1C00CF"
            case .added: color = "1A7F37"
            }
            runs.append(Run(text: String(characters[token.range]), color: color))
            position = token.range.upperBound
        }
        if position < characters.count { runs.append(Run(text: String(characters[position...]))) }
        return runs
    }

    static func webLink(_ string: String) -> String? {
        guard let url = URL(string: string), let scheme = url.scheme?.lowercased(),
              ["http", "https", "mailto"].contains(scheme) else { return nil }
        return url.absoluteString
    }

    /// Escaped, without the control characters XML can't hold: one of those,
    /// copied from a terminal, and Word calls the whole file damaged.
    static func escape(_ text: String) -> String {
        var result = ""
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x26: result += "&amp;"
            case 0x3C: result += "&lt;"
            case 0x3E: result += "&gt;"
            case 0x22: result += "&quot;"
            case 0x09, 0x0A, 0x0D: result.unicodeScalars.append(scalar)
            case 0..<0x20, 0xFFFE, 0xFFFF: continue
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    // MARK: - The file

    private var margin: Double { 1440 }
    /// Between the margins, in twentieths of a point.
    private var textWidth: Double { max(Double(paper.width) * 20 - 2 * margin, 2880) }

    func data() -> Data {
        let head = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
        let office = "http://schemas.openxmlformats.org/officeDocument/2006"
        let word = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
        let package = "http://schemas.openxmlformats.org/package/2006"
        let kinds = "application/vnd.openxmlformats-officedocument.wordprocessingml"

        let document = head + """
        <w:document xmlns:w="\(word)" xmlns:r="\(office)/relationships" \
        xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" \
        xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" \
        xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture"><w:body>\(body)\
        <w:sectPr><w:pgSz w:w="\(Int(paper.width * 20))" w:h="\(Int(paper.height * 20))"/>\
        <w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440" w:header="720" w:footer="720" w:gutter="0"/></w:sectPr>\
        </w:body></w:document>
        """

        var relationships = """
        <Relationship Id="rIdStyles" Type="\(office)/relationships/styles" Target="styles.xml"/>\
        <Relationship Id="rIdNumbering" Type="\(office)/relationships/numbering" Target="numbering.xml"/>
        """
        for (index, link) in links.enumerated() {
            relationships += "<Relationship Id=\"rIdLink\(index + 1)\" Type=\"\(office)/relationships/hyperlink\" Target=\"\(Self.escape(link))\" TargetMode=\"External\"/>"
        }
        for index in pictures.indices {
            relationships += "<Relationship Id=\"rIdPicture\(index + 1)\" Type=\"\(office)/relationships/image\" Target=\"media/picture\(index + 1).jpeg\"/>"
        }

        var files: [(name: String, data: Data)] = [
            ("[Content_Types].xml", Data((head + """
            <Types xmlns="\(package)/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>\
            <Default Extension="xml" ContentType="application/xml"/><Default Extension="jpeg" ContentType="image/jpeg"/>\
            <Override PartName="/word/document.xml" ContentType="\(kinds).document.main+xml"/>\
            <Override PartName="/word/styles.xml" ContentType="\(kinds).styles+xml"/>\
            <Override PartName="/word/numbering.xml" ContentType="\(kinds).numbering+xml"/>\
            <Override PartName="/docProps/core.xml" ContentType="application/vnd.openxmlformats-package.core-properties+xml"/></Types>
            """).utf8)),
            ("_rels/.rels", Data((head + """
            <Relationships xmlns="\(package)/relationships"><Relationship Id="rId1" Type="\(office)/relationships/officeDocument" Target="word/document.xml"/>\
            <Relationship Id="rId2" Type="\(package)/relationships/metadata/core-properties" Target="docProps/core.xml"/></Relationships>
            """).utf8)),
            ("docProps/core.xml", Data((head + """
            <cp:coreProperties xmlns:cp="\(package)/metadata/core-properties" xmlns:dc="http://purl.org/dc/elements/1.1/">\
            <dc:title>\(Self.escape(title))</dc:title></cp:coreProperties>
            """).utf8)),
            ("word/document.xml", Data(document.utf8)),
            ("word/_rels/document.xml.rels", Data((head + "<Relationships xmlns=\"\(package)/relationships\">\(relationships)</Relationships>").utf8)),
            ("word/styles.xml", Data((head + "<w:styles xmlns:w=\"\(word)\">\(Self.styles)</w:styles>").utf8)),
            ("word/numbering.xml", Data((head + "<w:numbering xmlns:w=\"\(word)\">\(numbering)</w:numbering>").utf8))
        ]
        for (index, picture) in pictures.enumerated() {
            files.append(("word/media/picture\(index + 1).jpeg", picture.jpeg))
        }
        return ZipWriter.archive(files)
    }

    private var numbering: String {
        func levels(_ format: String, _ text: (Int) -> String) -> String {
            (0..<9).map { level in
                """
                <w:lvl w:ilvl="\(level)"><w:start w:val="1"/><w:numFmt w:val="\(format)"/><w:lvlText w:val="\(text(level))"/><w:lvlJc w:val="left"/>\
                <w:pPr><w:ind w:left="\(360 * (level + 1))" w:hanging="360"/></w:pPr></w:lvl>
                """
            }.joined()
        }
        let bullets = ["•", "◦", "▪"]
        var xml = "<w:abstractNum w:abstractNumId=\"0\"><w:multiLevelType w:val=\"hybridMultilevel\"/>\(levels("bullet") { bullets[$0 % 3] })</w:abstractNum>"
        xml += "<w:abstractNum w:abstractNumId=\"1\"><w:multiLevelType w:val=\"hybridMultilevel\"/>\(levels("decimal") { "%\($0 + 1)." })</w:abstractNum>"
        xml += "<w:num w:numId=\"1\"><w:abstractNumId w:val=\"0\"/></w:num>"
        for (index, list) in numberings.enumerated() {
            xml += """
            <w:num w:numId="\(index + 2)"><w:abstractNumId w:val="1"/><w:lvlOverride w:ilvl="\(list.level)">\
            <w:startOverride w:val="\(list.start)"/></w:lvlOverride></w:num>
            """
        }
        return xml
    }

    /// Fonts every Mac and PC has, so nothing is replaced on opening.
    private static let styles: String = {
        func style(_ id: String, _ name: String, paragraph: String = "", text: String = "", next: String? = nil) -> String {
            "<w:style w:type=\"paragraph\"\(id == "Normal" ? " w:default=\"1\"" : "") w:styleId=\"\(id)\"><w:name w:val=\"\(name)\"/>"
                + (id == "Normal" ? "" : "<w:basedOn w:val=\"Normal\"/>")
                + (next.map { "<w:next w:val=\"\($0)\"/>" } ?? "") + "<w:qFormat/>"
                + "<w:pPr>\(paragraph)</w:pPr><w:rPr>\(text)</w:rPr></w:style>"
        }
        var xml = """
        <w:docDefaults><w:rPrDefault><w:rPr><w:rFonts w:ascii="Arial" w:hAnsi="Arial" w:cs="Arial"/><w:sz w:val="22"/><w:szCs w:val="22"/></w:rPr></w:rPrDefault>\
        <w:pPrDefault><w:pPr><w:spacing w:after="140" w:line="276" w:lineRule="auto"/></w:pPr></w:pPrDefault></w:docDefaults>
        """
        xml += style("Normal", "Normal")
        xml += style("Title", "Title", paragraph: "<w:spacing w:after=\"240\" w:line=\"240\" w:lineRule=\"auto\"/>", text: "<w:b/><w:sz w:val=\"44\"/>", next: "Normal")
        for (index, size) in [34, 28, 25, 23, 22, 22].enumerated() {
            xml += style("Heading\(index + 1)", "heading \(index + 1)",
                         paragraph: "<w:keepNext/><w:spacing w:before=\"\(280 - index * 20)\" w:after=\"100\"/><w:outlineLvl w:val=\"\(index)\"/>",
                         text: "<w:b/><w:sz w:val=\"\(size)\"/>", next: "Normal")
        }
        xml += style("Speaker", "Speaker", paragraph: "<w:keepNext/><w:spacing w:before=\"320\" w:after=\"60\"/>",
                     text: "<w:b/><w:color w:val=\"6E6E73\"/><w:sz w:val=\"20\"/>", next: "Normal")
        xml += style("Note", "Note", text: "<w:color w:val=\"6E6E73\"/><w:sz w:val=\"19\"/>")
        xml += style("ListParagraph", "List Paragraph", paragraph: "<w:spacing w:after=\"60\"/>")
        xml += style("Quote", "Quote",
                     paragraph: "<w:pBdr><w:left w:val=\"single\" w:sz=\"18\" w:space=\"10\" w:color=\"C8C8CC\"/></w:pBdr><w:ind w:left=\"300\"/>",
                     text: "<w:color w:val=\"515154\"/>")
        xml += style("Code", "Code",
                     paragraph: "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"F5F5F7\"/><w:spacing w:line=\"252\" w:lineRule=\"auto\"/>",
                     text: "<w:rFonts w:ascii=\"Courier New\" w:hAnsi=\"Courier New\" w:cs=\"Courier New\"/><w:sz w:val=\"18\"/>")
        xml += style("TableText", "Table Text", paragraph: "<w:spacing w:after=\"0\"/>", text: "<w:sz w:val=\"20\"/>")
        xml += """
        <w:style w:type="character" w:styleId="Hyperlink"><w:name w:val="Hyperlink"/><w:rPr><w:color w:val="0563C1"/><w:u w:val="single"/></w:rPr></w:style>\
        <w:style w:type="table" w:default="1" w:styleId="TableNormal"><w:name w:val="Normal Table"/><w:tblPr><w:tblInd w:w="0" w:type="dxa"/></w:tblPr></w:style>\
        <w:style w:type="table" w:styleId="TableGrid"><w:name w:val="Table Grid"/><w:basedOn w:val="TableNormal"/><w:tblPr><w:tblBorders>
        """
        for side in ["top", "left", "bottom", "right", "insideH", "insideV"] {
            xml += "<w:\(side) w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"C8C8CC\"/>"
        }
        return xml + "</w:tblBorders></w:tblPr></w:style>"
    }()
}

/// A zip of files as they are, uncompressed: every reader of Word documents
/// takes one, and what's in them is small beside their pictures.
nonisolated enum ZipWriter {
    static func archive(_ files: [(name: String, data: Data)]) -> Data {
        var archive = Data(), directory = Data()
        func append(_ value: Int, bytes: Int, to data: inout Data) {
            for byte in 0..<bytes { data.append(UInt8(truncatingIfNeeded: value >> (8 * byte))) }
        }
        for file in files {
            let offset = archive.count
            let name = Data(file.name.utf8)
            var facts = Data()
            append(20, bytes: 2, to: &facts) // needs version 2.0
            append(0x0800, bytes: 2, to: &facts) // names in UTF-8
            append(0, bytes: 2, to: &facts) // stored
            append(0, bytes: 2, to: &facts) // no time,
            append(0x21, bytes: 2, to: &facts) // the first day there is
            append(Int(checksum(file.data)), bytes: 4, to: &facts)
            append(file.data.count, bytes: 4, to: &facts)
            append(file.data.count, bytes: 4, to: &facts)
            append(name.count, bytes: 2, to: &facts)
            append(0, bytes: 2, to: &facts)

            append(0x0403_4B50, bytes: 4, to: &archive)
            archive += facts + name + file.data

            append(0x0201_4B50, bytes: 4, to: &directory)
            append(20, bytes: 2, to: &directory)
            directory += facts
            append(0, bytes: 10, to: &directory) // no comment, disk 0, no attributes
            append(offset, bytes: 4, to: &directory)
            directory += name
        }
        let start = archive.count
        archive += directory
        append(0x0605_4B50, bytes: 4, to: &archive)
        append(0, bytes: 4, to: &archive)
        append(files.count, bytes: 2, to: &archive)
        append(files.count, bytes: 2, to: &archive)
        append(directory.count, bytes: 4, to: &archive)
        append(start, bytes: 4, to: &archive)
        append(0, bytes: 2, to: &archive)
        return archive
    }

    /// CRC-32, which a zip keeps of every file.
    static func checksum(_ data: Data) -> UInt32 {
        var sum: UInt32 = 0xFFFF_FFFF
        for byte in data { sum = table[Int((sum ^ UInt32(byte)) & 0xFF)] ^ (sum >> 8) }
        return ~sum
    }

    private static let table: [UInt32] = (0..<256).map { index in
        (0..<8).reduce(UInt32(index)) { value, _ in value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1 }
    }
}
