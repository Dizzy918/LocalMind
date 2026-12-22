//
//  EmailText.swift
//  LocalMind
//
//  Reads an email saved as .eml — what Mail writes when a message is dragged
//  to the Finder — as its sender, recipients, date, subject and the text of
//  its body. MIME is unpacked: the plain-text version of a message is chosen
//  over its HTML twin, base64 and quoted-printable bodies are decoded in their
//  own character sets, encoded headers ("=?UTF-8?B?…?=") are read, forwarded
//  messages are included, and attachments are named but not read.
//

import Foundation
import CoreFoundation

nonisolated enum EmailText {
    static func text(from data: Data) -> String? {
        // Latin-1 maps every byte to one character, so the message can be
        // taken apart as text and each part's bytes recovered exactly.
        guard let raw = String(data: data, encoding: .isoLatin1) else { return nil }
        return text(fromRaw: raw, depth: 0)
    }

    private static func text(fromRaw raw: String, depth: Int) -> String? {
        let message = Part(raw: raw)
        var lines: [String] = []
        for name in ["From", "To", "Cc", "Date", "Subject"] {
            if let value = message.header(name), !value.isEmpty {
                lines.append("\(name): \(decodedHeader(value))")
            }
        }
        // Named, though not read: "the numbers are attached" left the model
        // guessing at numbers it had never been given.
        let attached = attachmentNames(in: message, depth: depth)
        if !attached.isEmpty { lines.append("Attachments (not included here): " + attached.joined(separator: ", ")) }
        let body = bodyText(of: message, depth: depth)
        guard !lines.isEmpty || body != nil else { return nil }
        let text = ([lines.joined(separator: "\n")] + [body].compactMap { $0 })
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
        return text.isEmpty ? nil : text
    }

    // MARK: - Parts

    /// One MIME entity: its headers (names lowercased) and its raw body.
    nonisolated struct Part {
        let headers: [(name: String, value: String)]
        let body: String

        init(raw: String) {
            let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
            let head: Substring
            if normalized.hasPrefix("\n") {
                head = ""
                body = String(normalized.dropFirst())
            } else if let blank = normalized.range(of: "\n\n") {
                head = normalized[..<blank.lowerBound]
                body = String(normalized[blank.upperBound...])
            } else {
                head = normalized[...]
                body = ""
            }
            var headers: [(name: String, value: String)] = []
            for line in head.split(separator: "\n", omittingEmptySubsequences: false) {
                // A line starting with whitespace continues the header above.
                if let first = line.first, first == " " || first == "\t", !headers.isEmpty {
                    headers[headers.count - 1].value += " " + line.trimmingCharacters(in: .whitespaces)
                } else if let colon = line.firstIndex(of: ":") {
                    let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                    let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                    headers.append((name, value))
                }
            }
            self.headers = headers
        }

        func header(_ name: String) -> String? {
            headers.first { $0.name == name.lowercased() }?.value
        }

        /// "text/plain" and its parameters (charset, boundary), lowercased
        /// type, parameter names lowercased, values as written.
        var contentType: (type: String, parameters: [String: String]) {
            let value = header("content-type") ?? "text/plain"
            let type = value.split(separator: ";", maxSplits: 1).first
                .map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? "text/plain"
            return (type.isEmpty ? "text/plain" : type, EmailText.parameters(in: value))
        }

        var isAttachment: Bool {
            header("content-disposition")?.lowercased().hasPrefix("attachment") == true
        }
    }

    static func parameters(in headerValue: String) -> [String: String] {
        guard let regex = try? NSRegularExpression(pattern: #";\s*([A-Za-z0-9_\-*]+)\s*=\s*(?:"([^"]*)"|([^;\s]+))"#) else { return [:] }
        var result: [String: String] = [:]
        for match in regex.matches(in: headerValue, range: NSRange(headerValue.startIndex..., in: headerValue)) {
            guard let nameRange = Range(match.range(at: 1), in: headerValue) else { continue }
            let valueRange = Range(match.range(at: 2), in: headerValue) ?? Range(match.range(at: 3), in: headerValue)
            guard let valueRange else { continue }
            result[headerValue[nameRange].lowercased()] = String(headerValue[valueRange])
        }
        return result
    }

    /// The names of the files attached to a message, not those of messages
    /// forwarded in it, which list their own.
    private static func attachmentNames(in part: Part, depth: Int) -> [String] {
        guard depth < 8 else { return [] }
        let (type, parameters) = part.contentType
        // A signed message's signature isn't a file anyone attached.
        if type.hasSuffix("-signature") { return [] }
        if part.isAttachment || type.hasPrefix("application/") {
            return [fileName(of: part)].compactMap { $0 }
        }
        guard type.hasPrefix("multipart/"), let boundary = parameters["boundary"] else { return [] }
        return subparts(of: part.body, boundary: boundary).flatMap { attachmentNames(in: Part(raw: $0), depth: depth + 1) }
    }

    /// "filename", "filename*" (percent-encoded, after its character set) or
    /// the older "name" beside the type.
    private static func fileName(of part: Part) -> String? {
        let disposition = Self.parameters(in: part.header("content-disposition") ?? "")
        if let encoded = disposition["filename*"] {
            let pieces = encoded.components(separatedBy: "'")
            if pieces.count == 3, let name = pieces[2].removingPercentEncoding, !name.isEmpty { return name }
        }
        guard let name = disposition["filename"] ?? part.contentType.parameters["name"] else { return nil }
        let decoded = decodedHeader(name).trimmingCharacters(in: .whitespaces)
        return decoded.isEmpty ? nil : decoded
    }

    private static func bodyText(of part: Part, depth: Int) -> String? {
        guard depth < 8, !part.isAttachment else { return nil }
        let (type, parameters) = part.contentType

        if type.hasPrefix("multipart/") {
            guard let boundary = parameters["boundary"] else { return nil }
            let parts = subparts(of: part.body, boundary: boundary).map(Part.init(raw:))
            if type == "multipart/alternative" {
                // The same message several ways: the plain one reads best,
                // then HTML, then whatever else is there.
                let ranked = parts.filter { $0.contentType.type == "text/plain" }
                    + parts.filter { $0.contentType.type == "text/html" }
                    + parts.filter { !["text/plain", "text/html"].contains($0.contentType.type) }
                return ranked.lazy.compactMap { bodyText(of: $0, depth: depth + 1) }.first
            }
            let texts = parts.compactMap { bodyText(of: $0, depth: depth + 1) }
            return texts.isEmpty ? nil : texts.joined(separator: "\n\n")
        }

        if type == "message/rfc822" {
            guard let forwarded = decodedBody(of: part).flatMap({ String(data: $0, encoding: .isoLatin1) }),
                  let text = text(fromRaw: forwarded, depth: depth + 1) else { return nil }
            return "Forwarded message:\n" + text
        }

        guard type == "text/plain" || type == "text/html",
              let bytes = decodedBody(of: part) else { return nil }
        let decoded = decodedText(bytes, charset: parameters["charset"])
        let text = type == "text/html"
            ? WebPageImporter.readableText(
                ofBody: decoded.replacingOccurrences(of: #"(?is)<(head|style|script)\b[^>]*>.*?</\1\s*>"#, with: " ", options: .regularExpression),
                separatesCells: false
            )
            : decoded.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let text, !text.isEmpty else { return nil }
        return text
    }

    /// The bodies between `--boundary` lines, up to the closing `--boundary--`.
    static func subparts(of body: String, boundary: String) -> [String] {
        let delimiter = "--" + boundary
        var parts: [String] = []
        var current: [Substring]?
        for line in body.split(separator: "\n", omittingEmptySubsequences: false) {
            let marker = line.trimmingCharacters(in: .whitespaces)
            if marker == delimiter + "--" {
                if let current { parts.append(current.joined(separator: "\n")) }
                current = nil
                break
            }
            if marker == delimiter {
                if let current { parts.append(current.joined(separator: "\n")) }
                current = []
                continue
            }
            current?.append(line)
        }
        if let current { parts.append(current.joined(separator: "\n")) }
        return parts
    }

    // MARK: - Decoding

    private static func decodedBody(of part: Part) -> Data? {
        let encoding = part.header("content-transfer-encoding")?.lowercased() ?? ""
        if encoding.contains("base64") {
            return Data(base64Encoded: part.body, options: .ignoreUnknownCharacters)
        }
        if encoding.contains("quoted-printable") {
            return quotedPrintable(part.body)
        }
        return part.body.data(using: .isoLatin1)
    }

    /// Quoted-printable bytes: "=" at a line's end joins it to the next, and
    /// "=C3=A9" is two bytes. The text is the raw Latin-1 view of the body.
    static func quotedPrintable(_ text: String) -> Data {
        var bytes: [UInt8] = []
        let scalars = Array(text.unicodeScalars)
        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            if scalar == "=" {
                // Soft line break, with any trailing spaces before it.
                var next = index + 1
                while next < scalars.count, scalars[next] == " " || scalars[next] == "\t" { next += 1 }
                if next < scalars.count, scalars[next] == "\n" {
                    index = next + 1
                    continue
                }
                if index + 2 < scalars.count,
                   let byte = UInt8(String(scalars[index + 1]) + String(scalars[index + 2]), radix: 16) {
                    bytes.append(byte)
                    index += 3
                    continue
                }
            }
            bytes.append(UInt8(truncatingIfNeeded: scalar.value))
            index += 1
        }
        return Data(bytes)
    }

    /// The bytes as text in the part's character set; UTF-8 when it names
    /// none, with the usual fallbacks when the label is wrong.
    static func decodedText(_ bytes: Data, charset: String?) -> String {
        if let charset, let encoding = DocumentImporter.encoding(named: charset),
           let text = String(data: bytes, encoding: encoding) {
            return text
        }
        return DocumentImporter.decodeText(bytes) ?? String(decoding: bytes, as: UTF8.self)
    }

    /// A header with its encoded words ("=?UTF-8?B?…?=", "=?ISO-8859-1?Q?…?=")
    /// decoded. Raw 8-bit headers, which many mailers send in UTF-8 anyway,
    /// are read as UTF-8 when they are.
    static func decodedHeader(_ value: String) -> String {
        var text = value.data(using: .isoLatin1).flatMap { String(data: $0, encoding: .utf8) } ?? value
        // The space between two encoded words isn't part of the text.
        text = text.replacingOccurrences(of: #"\?=\s+=\?"#, with: "?==?", options: .regularExpression)
        guard let regex = try? NSRegularExpression(pattern: #"=\?([^?]+)\?([BbQq])\?([^?]*)\?="#) else { return text }
        var result = ""
        var last = text.startIndex
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let whole = Range(match.range, in: text),
                  let charsetRange = Range(match.range(at: 1), in: text),
                  let modeRange = Range(match.range(at: 2), in: text),
                  let payloadRange = Range(match.range(at: 3), in: text) else { continue }
            result += text[last..<whole.lowerBound]
            let payload = String(text[payloadRange])
            let bytes = text[modeRange].uppercased() == "B"
                ? Data(base64Encoded: payload, options: .ignoreUnknownCharacters)
                : quotedPrintable(payload.replacingOccurrences(of: "_", with: " "))
            // "utf-8*en" carries a language after the star.
            let charset = text[charsetRange].split(separator: "*").first.map(String.init)
            if let bytes {
                result += decodedText(bytes, charset: charset)
            } else {
                result += text[whole]
            }
            last = whole.upperBound
        }
        result += text[last...]
        return result
    }
}
