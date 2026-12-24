//
//  EmailText.swift
//  LocalMind
//
//  Reads an email saved as .eml — what Mail writes when a message is dragged
//  to the Finder — as its sender, recipients, date, subject and the text of
//  its body. MIME is unpacked: the plain-text version of a message is chosen
//  over its HTML twin, base64 and quoted-printable bodies are decoded in their
//  own character sets, encoded headers ("=?UTF-8?B?…?=") are read, and
//  forwarded messages and the files attached are included.
//

import Foundation
import CoreFoundation

nonisolated enum EmailText {
    /// The text of an attached file by its name and contents; nil when it
    /// can't be read.
    typealias FileReader = (_ name: String, _ data: Data) -> String?

    static func text(from data: Data, readingFiles: @escaping FileReader = { _, _ in nil }) -> String? {
        // Latin-1 maps every byte to one character, so the message can be
        // taken apart as text and each part's bytes recovered exactly.
        guard let raw = String(data: data, encoding: .isoLatin1) else { return nil }
        return text(fromRaw: raw, depth: 0, readingFiles: readingFiles)
    }

    private static func text(fromRaw raw: String, depth: Int, readingFiles: @escaping FileReader) -> String? {
        let message = Part(raw: raw)
        var lines: [String] = []
        for name in ["From", "To", "Cc", "Date", "Subject"] {
            if let value = message.header(name), !value.isEmpty {
                lines.append("\(name): \(decodedHeader(value))")
            }
        }
        let files = files(attachments(in: message, depth: depth).map { ($0.name, decodedBody(of: $0.part)) }, readBy: readingFiles)
        lines += files.lines
        let body = bodyText(of: message, depth: depth, readingFiles: readingFiles)
        guard !lines.isEmpty || body != nil else { return nil }
        let text = ([lines.joined(separator: "\n")] + [body].compactMap { $0 } + files.texts)
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
        return text.isEmpty ? nil : text
    }

    /// What to say of the files attached at the top of a message, and what's
    /// in them for the end. "The numbers are attached" left the model
    /// guessing at numbers it had never been given, so one that can't be
    /// read is named at least.
    static func files(_ attached: [(name: String, data: Data?)], readBy reader: FileReader) -> (lines: [String], texts: [String]) {
        var read: [String] = []
        var unread: [String] = []
        var texts: [String] = []
        for (name, data) in attached {
            // An email with fifty files is an archive, not a message.
            let text = texts.count < 20 ? data.flatMap { reader(name, $0) }?.trimmingCharacters(in: .whitespacesAndNewlines) : nil
            if let text, !text.isEmpty {
                read.append(name)
                texts.append("Attached file \(name):\n\(text)")
            } else {
                unread.append(name)
            }
        }
        var lines: [String] = []
        if !read.isEmpty { lines.append("Attachments: " + read.joined(separator: ", ")) }
        if !unread.isEmpty { lines.append("Attachments (not included here): " + unread.joined(separator: ", ")) }
        return (lines, texts)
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
            // A type that isn't one ("text") means plain text, by the standard.
            return (type.contains("/") ? type : "text/plain", EmailText.parameters(in: value))
        }

        var isAttachment: Bool {
            header("content-disposition")?.lowercased().hasPrefix("attachment") == true
        }
    }

    /// A header's parameters, names lowercased. A long one comes in numbered
    /// pieces and one in another alphabet percent-encoded after its character
    /// set ("filename*0*=UTF-8''%D0%9E…; filename*1*=…"): both are put
    /// together under the plain name, where such an attachment went unnamed.
    static func parameters(in headerValue: String) -> [String: String] {
        guard let regex = try? NSRegularExpression(pattern: #";\s*([A-Za-z0-9_\-*]+)\s*=\s*(?:"((?:[^"\\]|\\.)*)"|([^;\s]+))"#) else { return [:] }
        var result: [String: String] = [:]
        var pieces: [String: [(index: Int, isEncoded: Bool, value: String)]] = [:]
        for match in regex.matches(in: headerValue, range: NSRange(headerValue.startIndex..., in: headerValue)) {
            guard let nameRange = Range(match.range(at: 1), in: headerValue) else { continue }
            var value: String
            if let quoted = Range(match.range(at: 2), in: headerValue) {
                value = headerValue[quoted].replacingOccurrences(of: #"\\(["\\])"#, with: "$1", options: .regularExpression)
            } else if let plain = Range(match.range(at: 3), in: headerValue) {
                value = String(headerValue[plain])
            } else { continue }
            let name = headerValue[nameRange].lowercased()
            guard let star = name.firstIndex(of: "*") else {
                result[name] = value
                continue
            }
            let number = name[star...].filter(\.isNumber)
            pieces[String(name[..<star]), default: []].append((Int(number) ?? 0, name.hasSuffix("*"), value))
        }
        for (name, unordered) in pieces {
            var charset: String?
            var bytes = Data()
            for (position, piece) in unordered.sorted(by: { $0.index < $1.index }).enumerated() {
                var value = piece.value
                if piece.isEncoded, position == 0 {
                    let parts = value.split(separator: "'", maxSplits: 2, omittingEmptySubsequences: false)
                    if parts.count == 3 {
                        charset = parts[0].isEmpty ? nil : String(parts[0])
                        value = String(parts[2])
                    }
                }
                bytes.append(piece.isEncoded
                    ? quotedPrintable(value.replacingOccurrences(of: "=", with: "=3D").replacingOccurrences(of: "%", with: "="))
                    : value.data(using: .isoLatin1) ?? Data(value.utf8))
            }
            let value = decodedText(bytes, charset: charset)
            if !value.isEmpty { result[name] = value }
        }
        return result
    }

    /// The files attached to a message, not those of messages forwarded in
    /// it, which list their own.
    private static func attachments(in part: Part, depth: Int) -> [(name: String, part: Part)] {
        guard depth < 8 else { return [] }
        let (type, parameters) = part.contentType
        // A signed message's signature isn't a file anyone attached.
        if type.hasSuffix("-signature") { return [] }
        // A message forwarded as an attachment is read, like any other.
        if type == "message/rfc822" { return [] }
        // Mail puts a photo in the middle of the text without calling it an
        // attachment; one with an id is a logo or the like in the page.
        let isPicture = !type.hasPrefix("text/") && !type.hasPrefix("multipart/") && !type.hasPrefix("message/")
            && part.header("content-id") == nil
        if part.isAttachment || type.hasPrefix("application/") || isPicture {
            return fileName(of: part).map { [($0, part)] } ?? []
        }
        guard type.hasPrefix("multipart/"), let boundary = parameters["boundary"] else { return [] }
        return subparts(of: part.body, boundary: boundary).flatMap { attachments(in: Part(raw: $0), depth: depth + 1) }
    }

    /// The disposition's "filename", or the older "name" beside the type.
    private static func fileName(of part: Part) -> String? {
        let disposition = Self.parameters(in: part.header("content-disposition") ?? "")
        guard let name = disposition["filename"] ?? part.contentType.parameters["name"] else { return nil }
        let decoded = decodedHeader(name).trimmingCharacters(in: .whitespaces)
        return decoded.isEmpty ? nil : decoded
    }

    private static func bodyText(of part: Part, depth: Int, readingFiles: @escaping FileReader) -> String? {
        guard depth < 8 else { return nil }
        let (type, parameters) = part.contentType
        guard !part.isAttachment || type == "message/rfc822" else { return nil }

        if type.hasPrefix("multipart/") {
            guard let boundary = parameters["boundary"] else { return nil }
            let parts = subparts(of: part.body, boundary: boundary).map(Part.init(raw:))
            if type == "multipart/alternative" {
                // The same message several ways: the plain one reads best,
                // then HTML, then whatever else is there.
                let ranked = parts.filter { $0.contentType.type == "text/plain" }
                    + parts.filter { $0.contentType.type == "text/html" }
                    + parts.filter { !["text/plain", "text/html"].contains($0.contentType.type) }
                return ranked.lazy.compactMap { bodyText(of: $0, depth: depth + 1, readingFiles: readingFiles) }.first
            }
            let texts = parts.compactMap { bodyText(of: $0, depth: depth + 1, readingFiles: readingFiles) }
            return texts.isEmpty ? nil : texts.joined(separator: "\n\n")
        }

        if type == "message/rfc822" {
            guard let forwarded = decodedBody(of: part).flatMap({ String(data: $0, encoding: .isoLatin1) }),
                  let text = text(fromRaw: forwarded, depth: depth + 1, readingFiles: readingFiles) else { return nil }
            return "Forwarded message:\n" + text
        }

        // Why a message bounced is sometimes said only in the status part.
        guard ["text/plain", "text/html", "text/markdown", "message/delivery-status"].contains(type),
              let bytes = decodedBody(of: part) else { return nil }
        let decoded = decodedText(bytes, charset: parameters["charset"])
        let text = type == "text/html"
            ? pageText(decoded)
            : decoded.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let text, !text.isEmpty else { return nil }
        return text
    }

    /// The page in an .mhtml file, which is how Chrome and Edge save one: as
    /// an email with the page and its pictures in it.
    static func savedPage(in data: Data) -> String? {
        func page(in part: Part, depth: Int) -> String? {
            let (type, parameters) = part.contentType
            if type == "text/html" || type == "application/xhtml+xml" {
                return decodedBody(of: part).map { decodedText($0, charset: parameters["charset"]) }
            }
            guard depth < 8, type.hasPrefix("multipart/"), let boundary = parameters["boundary"] else { return nil }
            for inner in subparts(of: part.body, boundary: boundary) {
                if let found = page(in: Part(raw: inner), depth: depth + 1) { return found }
            }
            return nil
        }
        return String(data: data, encoding: .isoLatin1).flatMap { page(in: Part(raw: $0), depth: 0) }
    }

    static func pageText(_ html: String) -> String? {
        WebPageImporter.readableText(
            ofBody: html.replacingOccurrences(of: #"(?is)<(head|style|script)\b[^>]*>.*?</\1\s*>"#, with: " ", options: .regularExpression),
            separatesCells: false
        )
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
            return base64(part.body)
        }
        if encoding.contains("quoted-printable") {
            return quotedPrintable(part.body)
        }
        return part.body.data(using: .isoLatin1)
    }

    /// Base64 bytes, whatever is wrong around them: padding left off, or a
    /// mailing list's footer added after it, made the whole text unreadable.
    static func base64(_ text: String) -> Data? {
        if let data = Data(base64Encoded: text, options: .ignoreUnknownCharacters) { return data }
        var digits = text.utf8.prefix { $0 != UInt8(ascii: "=") }.filter {
            (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains($0) || (UInt8(ascii: "a")...UInt8(ascii: "z")).contains($0)
                || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) || $0 == UInt8(ascii: "+") || $0 == UInt8(ascii: "/")
        }
        if digits.count % 4 == 1 { digits.removeLast() }
        while digits.count % 4 != 0 { digits.append(UInt8(ascii: "=")) }
        return Data(base64Encoded: Data(digits))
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
        // Many mailers cut a long subject between the bytes of one letter, so
        // words that touch and share a character set are decoded together.
        var pending: (bytes: Data, charset: String?)?
        func flush() {
            if let ready = pending { result += decodedText(ready.bytes, charset: ready.charset) }
            pending = nil
        }
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let whole = Range(match.range, in: text),
                  let charsetRange = Range(match.range(at: 1), in: text),
                  let modeRange = Range(match.range(at: 2), in: text),
                  let payloadRange = Range(match.range(at: 3), in: text) else { continue }
            if last < whole.lowerBound {
                flush()
                result += text[last..<whole.lowerBound]
            }
            let payload = String(text[payloadRange])
            let bytes = text[modeRange].uppercased() == "B"
                ? base64(payload)
                : quotedPrintable(payload.replacingOccurrences(of: "_", with: " "))
            // "utf-8*en" carries a language after the star.
            let charset = text[charsetRange].split(separator: "*").first.map { $0.lowercased() }
            if let bytes {
                if let current = pending, current.charset == charset {
                    pending = (current.bytes + bytes, charset)
                } else {
                    flush()
                    pending = (bytes, charset)
                }
            } else {
                flush()
                result += text[whole]
            }
            last = whole.upperBound
        }
        flush()
        result += text[last...]
        return result
    }
}
