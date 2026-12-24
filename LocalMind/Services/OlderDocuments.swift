//
//  OlderDocuments.swift
//  LocalMind
//
//  Word's format from before .docx, RTF, and pages saved from Safari. A
//  folder of old Word files used to be passed over without a word, and
//  Safari's own "Web Archive" couldn't be picked at all.
//

#if os(macOS)
import AppKit
import Foundation

nonisolated enum OlderDocuments {
    /// The text of a .doc file. Many are really something else under that
    /// name: other programs wrote RTF or HTML that Word opens all the same.
    static func wordText(_ data: Data) -> String? {
        if data.starts(with: Array("{\\rtf".utf8)) { return richText(data, type: .rtf) }
        if data.starts(with: [0xD0, 0xCF, 0x11, 0xE0]) { return richText(data, type: .docFormat) }
        let start = String(decoding: data.prefix(1024), as: UTF8.self).lowercased()
        // Never handed to NSAttributedString: it reads HTML with WebKit,
        // which only works on the main thread.
        guard start.contains("<html") || start.contains("<!doctype html") else { return nil }
        return WebPageImporter.pageText(html: WebPageImporter.decodedText(data, declaredEncoding: nil)).text
    }

    static func richText(_ data: Data, type: NSAttributedString.DocumentType) -> String? {
        guard let attributed = try? NSAttributedString(
            data: data, options: [.documentType: type], documentAttributes: nil
        ) else { return nil }
        return plain(keepingRows(of: attributed)).map(SpreadsheetText.addingFigures(toTablesIn:))
    }

    /// The text with each table row on a line, " | " between its cells. A
    /// cell is a paragraph of its own here, so "Rent" and "900" came out on
    /// two lines, with nothing to say they belong together.
    static func keepingRows(of attributed: NSAttributedString) -> String {
        let source = attributed.string as NSString
        var result = ""
        var table: NSTextTable?
        var rows: [Int: [Int: String]] = [:]
        func endTable() {
            for (_, cells) in rows.sorted(by: { $0.key < $1.key }) {
                let line = (0...(cells.keys.max() ?? 0)).map { cells[$0] ?? "" }.joined(separator: " | ")
                // What the empty cells at the end leave.
                result += line.replacingOccurrences(of: #"[\s|]+$"#, with: "", options: .regularExpression) + "\n"
            }
            rows = [:]
            table = nil
        }
        var place = 0
        while place < source.length {
            let paragraph = source.paragraphRange(for: NSRange(location: place, length: 0))
            place = NSMaxRange(paragraph)
            let style = attributed.attribute(.paragraphStyle, at: paragraph.location, effectiveRange: nil) as? NSParagraphStyle
            // The outer one, where a table is in another's cell.
            guard let cell = style?.textBlocks.lazy.compactMap({ $0 as? NSTextTableBlock }).first else {
                endTable()
                result += source.substring(with: paragraph)
                continue
            }
            if table !== cell.table { endTable() }
            table = cell.table
            let words = source.substring(with: paragraph).components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
            let before = rows[cell.startingRow]?[cell.startingColumn] ?? ""
            rows[cell.startingRow, default: [:]][cell.startingColumn] = [before, words].filter { !$0.isEmpty }.joined(separator: " ")
        }
        endTable()
        return result
    }

    /// Without the character that holds a picture's place, and with a line
    /// or page break as a new line.
    static func plain(_ text: String) -> String? {
        let plain = text.replacingOccurrences(of: "\u{FFFC}", with: "")
            .replacingOccurrences(of: #"[\x{0B}\x{0C}\x{2028}\x{2029}]"#, with: "\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return plain.isEmpty ? nil : plain
    }

    /// The page in a .webarchive, which holds it with its pictures and styles.
    static func webArchiveText(_ data: Data) -> String? {
        guard let archive = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              let page = archive["WebMainResource"] as? [String: Any],
              let contents = page["WebResourceData"] as? Data else { return nil }
        let html = WebPageImporter.decodedText(contents, declaredEncoding: page["WebResourceTextEncodingName"] as? String)
        if (page["WebResourceMIMEType"] as? String)?.lowercased() == "text/plain" { return html }
        return WebPageImporter.pageText(html: html).text
    }

    /// Every page of a TIFF, which scanners and fax machines put a whole
    /// document in. Only its first page used to be read.
    static func pages(ofImage data: Data, limit: Int = 50) -> [CGImage] {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return [] }
        return (0..<min(CGImageSourceGetCount(source), limit)).compactMap { ModelImage.upright(source, at: $0) }
    }
}
#endif
