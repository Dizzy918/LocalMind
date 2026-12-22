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
        return plain(attributed.string)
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
        return (0..<min(CGImageSourceGetCount(source), limit)).compactMap { CGImageSourceCreateImageAtIndex(source, $0, nil) }
    }
}
#endif
