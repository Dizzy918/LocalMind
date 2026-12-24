//
//  WebPageImporter.swift
//  LocalMind
//
//  Adds a web page to the knowledge base: the page is downloaded once, when
//  the user asks, and only its readable text is kept on this Mac. Menus,
//  sidebars, scripts and cookie banners are left out, so retrieval finds the
//  article rather than the site's navigation.
//

import Foundation
import CoreFoundation

nonisolated enum WebPageImporter {
    /// A page ready to index: a name for the document list and citations,
    /// and its text.
    nonisolated struct Page: Equatable, Sendable {
        let name: String
        /// With `DocumentPages.mark` between a PDF's pages or a deck's
        /// slides, for the documents' passages to know theirs.
        let text: String
        /// There's hardly anything in it but scripts, which may put the rest
        /// there: a menu and "Loading…" were attached as the page.
        var isMostlyScripts = false

        /// The text for a message, saying where each page starts.
        var labelledText: String { DocumentPages.labelled(text, name: name) }
    }

    /// Shorter than this, a page with scripts may have more to show.
    static let shortText = 200

    nonisolated enum ImportError: LocalizedError, Equatable {
        case httpStatus(Int)
        case unreadable(String)
        case empty
        case tooLarge
        case insecure

        var errorDescription: String? {
            switch self {
            case .httpStatus(404):
                return "That page wasn't found (HTTP 404). Check the address."
            case .httpStatus(let status) where status == 401 || status == 403:
                return "The site didn't let LocalMind read that page (HTTP \(status)) — it may need a sign-in, or only answer browsers. Save it from your browser as a PDF and add the file instead."
            case .httpStatus(let status):
                return "The site answered with HTTP \(status). Try again later, or save the page from your browser and add the file."
            case .unreadable(let kind):
                return "LocalMind can't read \(kind) from the web. Download it and add the file instead."
            case .empty:
                return "That page has no text LocalMind could find — it may be built by scripts in the browser. Save it from your browser as a PDF and add the file instead."
            case .tooLarge:
                return "That download is too large to add (over 25 MB)."
            case .insecure:
                return "That site only answers over plain http, which macOS doesn't allow. Save the page from your browser and add the file instead."
            }
        }
    }

    static let maxBytes = 25_000_000

    /// The address typed into the prompt as a web URL: "example.com/post"
    /// gains https://, and anything that isn't an http(s) address with a
    /// host is refused rather than fetched.
    static func webAddress(from input: String) -> URL? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return nil }
        if !text.contains("://") {
            // "name@example.com" is someone's email, not a page.
            guard !text.contains("@") else { return nil }
            text = (isOnLocalNetwork(text) ? "http://" : "https://") + text
        }
        guard let url = URL(string: text),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, host.contains(".") || host == "localhost" else { return nil }
        return url
    }

    /// Whether an address typed without its scheme is on this Mac or the
    /// network around it, where servers seldom have a certificate: https
    /// was tried for "localhost:3000", and failed.
    static func isOnLocalNetwork(_ address: String) -> Bool {
        let host = address.prefix { !":/?#".contains($0) }.lowercased()
        // "mac-studio" on its own is a name only the local network knows.
        if host.hasSuffix(".local") || !host.contains(".") { return true }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false).map { UInt8($0) }
        guard parts.count == 4, let first = parts[0], let second = parts[1], parts[2] != nil, parts[3] != nil else { return false }
        return first == 127 || first == 10 || (first == 192 && second == 168) || (first == 172 && (16...31).contains(second))
    }

    /// Several addresses at once, separated by spaces, commas or new lines,
    /// with repeats dropped; nil if any of them isn't a web address.
    static func webAddresses(from input: String) -> [URL]? {
        // One address with a comma in it is still one address.
        if let single = webAddress(from: input) { return [single] }
        let pieces = input
            .components(separatedBy: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",")))
            .filter { !$0.isEmpty }
        guard !pieces.isEmpty else { return nil }
        var urls: [URL] = []
        for piece in pieces {
            guard let url = webAddress(from: piece) else { return nil }
            if !urls.contains(url) { urls.append(url) }
        }
        return urls
    }

    /// Downloads the page and pulls out its text. A plain-http address that
    /// macOS refuses is tried once over https.
    /// `marksHeadings` is for `BookText`.
    static func fetch(_ url: URL, session: URLSession = .shared, marksHeadings: Bool = false) async throws -> Page {
        var request = URLRequest(url: url, timeoutInterval: 30)
        // Some sites send an empty page or a block notice to clients that
        // don't say what they are.
        request.setValue("Mozilla/5.0 (Macintosh) LocalMind", forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml,text/plain;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        let downloaded: (Data, URLResponse)
        do {
            downloaded = try await download(request, session: session)
        } catch let error as URLError where error.code == .appTransportSecurityRequiresSecureConnection {
            guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false), parts.scheme == "http" else {
                throw ImportError.insecure
            }
            parts.scheme = "https"
            guard let secure = parts.url else { throw ImportError.insecure }
            do {
                return try await fetch(secure, session: session, marksHeadings: marksHeadings)
            } catch is URLError {
                throw ImportError.insecure
            }
        }
        let (data, response) = downloaded
        return try await Task.detached(priority: .utility) {
            try WebPageImporter.page(from: data, response: response, requestedURL: url, marksHeadings: marksHeadings)
        }.value
    }

    /// The response body, read as it arrives so an oversized download stops
    /// at the limit instead of filling memory first. An error status is
    /// reported without reading the body at all.
    static func download(_ request: URLRequest, session: URLSession) async throws -> (Data, URLResponse) {
        let (bytes, response) = try await session.bytes(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            bytes.task.cancel()
            throw ImportError.httpStatus(http.statusCode)
        }
        if response.expectedContentLength > Int64(maxBytes) {
            bytes.task.cancel()
            throw ImportError.tooLarge
        }
        var data = Data()
        if response.expectedContentLength > 0 {
            data.reserveCapacity(Int(response.expectedContentLength))
        }
        let chunkSize = 65_536
        var chunk: [UInt8] = []
        chunk.reserveCapacity(chunkSize)
        for try await byte in bytes {
            chunk.append(byte)
            guard chunk.count == chunkSize else { continue }
            data.append(contentsOf: chunk)
            chunk.removeAll(keepingCapacity: true)
            if data.count > maxBytes {
                bytes.task.cancel()
                throw ImportError.tooLarge
            }
        }
        data.append(contentsOf: chunk)
        guard data.count <= maxBytes else { throw ImportError.tooLarge }
        return (data, response)
    }

    /// The page in a downloaded response: HTML is reduced to its readable
    /// text; PDFs, Word files, plain text and the other formats the knowledge
    /// base reads go through the same importer as files do.
    static func page(from data: Data, response: URLResponse, requestedURL: URL, marksHeadings: Bool = false) throws -> Page {
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw ImportError.httpStatus(http.statusCode)
        }
        guard data.count <= maxBytes else { throw ImportError.tooLarge }
        let url = response.url ?? requestedURL
        let mimeType = response.mimeType?.lowercased() ?? ""
        let host = url.host.map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 } ?? "web page"

        if let feed = FeedText.read(data) {
            return Page(name: feed.title.map { "\($0) — \(host)" } ?? host + url.path, text: feed.text)
        }

        if mimeType.contains("html") || (mimeType.isEmpty && looksLikeHTML(data)) {
            let html = decodedText(data, declaredEncoding: response.textEncodingName)
            let content = pageText(html: html, marksHeadings: marksHeadings)
            guard let text = content.text else { throw ImportError.empty }
            let name = content.title.map { "\($0) — \(host)" } ?? host + url.path
            return Page(
                name: name, text: text,
                isMostlyScripts: text.count < shortText && html.range(of: "<script", options: .caseInsensitive) != nil
            )
        }

        guard let ext = fileExtension(for: url, mimeType: mimeType) else {
            throw ImportError.unreadable(mimeType.isEmpty ? "this kind of file" : mimeType)
        }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalMind-web-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // Named as on the site: a CSV's table is titled after its file.
        let stem = url.deletingPathExtension().lastPathComponent
        let file = folder.appendingPathComponent(stem.isEmpty || stem == "/" ? "download" : stem)
            .appendingPathExtension(ext)
        try data.write(to: file)
        guard let text = DocumentImporter.extractText(from: file, keepingPages: true),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ImportError.empty
        }
        let fileName = url.lastPathComponent
        let name = fileName.isEmpty || fileName == "/" ? host : "\(fileName) — \(host)"
        return Page(name: name, text: text)
    }

    /// What the knowledge base should treat a non-HTML download as: the
    /// address's own extension when the importer reads it, else the one its
    /// type implies.
    static func fileExtension(for url: URL, mimeType: String) -> String? {
        let own = url.pathExtension.lowercased()
        if DocumentImporter.supportedExtensions.contains(own), own != "html", own != "htm" { return own }
        let byType: [String: String] = [
            "application/pdf": "pdf",
            "text/plain": "txt",
            "text/markdown": "md",
            "text/x-markdown": "md",
            "text/csv": "csv",
            "text/tab-separated-values": "tsv",
            "application/json": "json",
            "application/xml": "xml",
            "text/xml": "xml",
            "application/rtf": "rtf",
            "text/rtf": "rtf",
            "application/epub+zip": "epub",
            "text/vtt": "vtt",
            "application/x-subrip": "srt",
            "message/rfc822": "eml",
            "multipart/related": "mhtml",
            "application/x-fictionbook+xml": "fb2",
            "application/vnd.ms-outlook": "msg",
            "application/msword": "doc",
            "application/vnd.ms-excel": "xls",
            "application/vnd.ms-powerpoint": "ppt",
            "application/vnd.apple.pages": "pages",
            "application/vnd.apple.numbers": "numbers",
            "application/vnd.apple.keynote": "key",
            "text/calendar": "ics",
            "text/vcard": "vcf",
            "text/x-vcard": "vcf",
            "application/vnd.openxmlformats-officedocument.wordprocessingml.document": "docx",
            "application/vnd.openxmlformats-officedocument.presentationml.presentation": "pptx",
            "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet": "xlsx",
            "application/vnd.oasis.opendocument.text": "odt",
            "application/vnd.oasis.opendocument.presentation": "odp",
            "application/vnd.oasis.opendocument.spreadsheet": "ods"
        ]
        if let ext = byType[mimeType] { return ext }
        // Raw files on code hosts come as text/plain or an x- type of their own.
        if mimeType.hasPrefix("text/") { return "txt" }
        return nil
    }

    private static func looksLikeHTML(_ data: Data) -> Bool {
        let head = String(decoding: data.prefix(1024), as: UTF8.self).lowercased()
        return head.contains("<html") || head.contains("<!doctype html")
    }

    /// The page's text in the encoding the server or the page declares;
    /// otherwise UTF-8, falling back to the usual 8-bit Western encoding.
    static func decodedText(_ data: Data, declaredEncoding: String?) -> String {
        let declared = declaredEncoding ?? metaCharset(in: data)
        if let declared, let encoding = DocumentImporter.encoding(named: declared),
           let text = String(data: data, encoding: encoding) {
            return text
        }
        return DocumentImporter.decodeText(data) ?? String(decoding: data, as: UTF8.self)
    }

    /// `<meta charset="…">` or the older http-equiv form, from the top of the
    /// page, where it has to be.
    private static func metaCharset(in data: Data) -> String? {
        let head = String(decoding: data.prefix(4096), as: UTF8.self)
        return firstCapture(#"(?i)<meta[^>]+charset\s*=\s*["']?([A-Za-z0-9_\-:.]+)"#, in: head)
            ?? firstCapture(#"^\s*<\?xml[^>]+encoding\s*=\s*["']([A-Za-z0-9_\-:.]+)"#, in: head)
    }

    /// The address in a link saved to the desktop: Safari's .webloc, or the
    /// .url of Windows.
    static func address(inLinkFile file: URL) -> URL? {
        let ext = file.pathExtension.lowercased()
        guard ["webloc", "url"].contains(ext), let data = try? Data(contentsOf: file), data.count < 100_000 else { return nil }
        let address = ext == "webloc"
            ? ((try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any])?["URL"] as? String
            : firstCapture(#"(?im)^URL=(\S+)"#, in: String(decoding: data, as: UTF8.self))
        return address.flatMap(URL.init(string:)).flatMap { ["http", "https"].contains($0.scheme?.lowercased()) ? $0 : nil }
    }

    /// The readable part of an HTML page and its title. The page's `<main>`
    /// or `<article>` is preferred when it has one; navigation, sidebars,
    /// forms' controls, scripts and drawings are dropped everywhere.
    static func pageText(html: String, marksHeadings: Bool = false) -> (title: String?, text: String?) {
        // The og:title usually leaves off the " | Site name" a <title> carries.
        let title = (metaContent(named: "og:title", in: html)
            ?? firstCapture(#"(?is)<title[^>]*>(.*?)</title>"#, in: html))
            .flatMap { DocumentImporter.strippingMarkup($0, paragraphBreaks: []) }
            .map { $0.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression) }

        var body = html.replacingOccurrences(of: "(?s)<!--.*?-->", with: " ", options: .regularExpression)
        body = body.replacingOccurrences(
            of: #"(?is)<(head|title|script|style|noscript|template|svg|iframe|nav|aside|button|select|dialog)\b[^>]*>.*?</\1\s*>"#,
            with: " ",
            options: .regularExpression
        )
        body = WebPageClutter.removed(from: body)
        // Some pages have an <article> only around the teasers for others;
        // the one being read was left out, and only the teasers were kept.
        let prose = WebPageClutter.proseLength(in: body)
        func holdsThePage(_ part: String) -> Bool { WebPageClutter.proseLength(in: part) * 5 >= prose }
        if let main = firstCapture(#"(?is)<main\b[^>]*>(.*)</main\s*>"#, in: body), holdsThePage(main) {
            body = main
        } else if let article = firstCapture(#"(?is)<article\b[^>]*>(.*)</article\s*>"#, in: body), holdsThePage(article) {
            body = article
        } else {
            body = body.replacingOccurrences(
                of: #"(?is)<(header|footer)\b[^>]*>.*?</\1\s*>"#,
                with: " ",
                options: .regularExpression
            )
        }
        body = body.replacingOccurrences(of: #"(?is)<footer\b[^>]*>.*?</footer\s*>"#, with: " ", options: .regularExpression)
        if marksHeadings { body = BookText.markingHeadings(body) }
        return (title, readableText(ofBody: body, addsTotals: !marksHeadings))
    }

    /// The words of an HTML body, a line for each paragraph, heading, list
    /// item and table row: a web page's, a book chapter's or an email's.
    /// `separatesCells` is off for emails, laid out with tables. With
    /// `addsTotals`, tables of figures have their exact totals.
    static func readableText(ofBody html: String, separatesCells: Bool = true, addsTotals: Bool = false) -> String? {
        var body = joiningWrappedLines(html)
        if separatesCells { body = WebTables.written(in: body) }
        // A table's cells stay apart, as they do from a spreadsheet: "Basic
        // Free 1 user" didn't say what belonged to what.
        if separatesCells {
            body = body.replacingOccurrences(of: #"(?i)</t[dh]\s*>\s*(?=<t[dh]\b)"#, with: " | ", options: .regularExpression)
        }
        // Formatting inside a line doesn't split words, as the space left by
        // other tags would: "<b>H</b>2O" is H2O, and a link before a comma
        // keeps the comma. Links side by side are separate, though.
        body = body.replacingOccurrences(of: #"(?i)</a\s*>(?=\s*<a\b)"#, with: " ", options: .regularExpression)
        body = body.replacingOccurrences(
            of: #"(?i)</?(a|abbr|b|cite|code|em|i|kbd|mark|q|s|small|strong|sub|sup|u|var)(\s[^>]*)?>"#,
            with: "",
            options: .regularExpression
        )
        // The reading printed above a Japanese or Chinese word isn't part of
        // the sentence: 智に came out as "智 ち に".
        body = body.replacingOccurrences(
            of: #"(?i)<r(?:tc?|p)\b[^>]*>[^<]*(?:<(?!/?(?:rtc?|rp|rb|ruby)\b)[^<]*)*(?:</r(?:tc?|p)\s*>)?|</?(?:ruby|rb)\b[^>]*>"#,
            with: "",
            options: .regularExpression
        )
        // A span is often there for layout, with nothing else to keep two
        // words apart, so it leaves a space, unless it's plainly in a word: a
        // large first letter, the "e" of XVIe, or text written without spaces.
        for (pattern, kept) in [
            (#"(?i)<span\b[^>]*>(\p{L})</span\s*>(?=(?-i:\p{Ll}))"#, "$1"),
            (#"(?i)(?<=\p{L})<span\b[^>]*>((?-i:\p{Ll}){1,3})</span\s*>(?!\p{L})"#, "$1"),
            (#"(?i)(?<=[\p{Han}\p{Hiragana}\p{Katakana}])</?span\b[^>]*>(?=[\p{Han}\p{Hiragana}\p{Katakana}])"#, ""),
        ] {
            body = body.replacingOccurrences(of: pattern, with: kept, options: .regularExpression)
        }
        // Block elements start and end lines; everything else is inline.
        // Both ends count: HTML lets a page leave out </p> and </li>.
        body = body.replacingOccurrences(of: #"(?i)<(br|hr)\b[^>]*>"#, with: "\n", options: .regularExpression)
        body = body.replacingOccurrences(
            of: #"(?i)</?(p|div|h[1-6]|li|tr|section|article|blockquote|pre|table|ul|ol|dl|dd|dt|figure|figcaption|header|details|summary)\b[^>]*>"#,
            with: "\n",
            options: .regularExpression
        )
        guard var text = DocumentImporter.strippingMarkup(body, paragraphBreaks: []) else { return nil }
        if addsTotals { text = SpreadsheetText.addingFigures(toTablesIn: text) }
        text = text.replacingOccurrences(of: "\n\(WebTables.end)\n\(WebTables.end)", with: "\n")
            .replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .newlines)
        return text.isEmpty ? nil : text
            .replacingOccurrences(of: "\u{E000}", with: " ")
            .replacingOccurrences(of: "\u{E001}", with: "\t")
    }

    /// Code in `<pre>` with its indentation marked, so that it outlives the
    /// tidying of spaces: Python came out with every line at the margin.
    /// The colouring around each word goes too; it left "print ( x )".
    private static func markingSpaces(in pre: String) -> String {
        let code = pre.replacingOccurrences(of: #"(?i)</?span\b[^>]*>"#, with: "", options: .regularExpression)
        guard let regex = try? NSRegularExpression(pattern: #"(?m)^[ \t]+|[ \t]{2,}"#) else { return code }
        let source = code as NSString
        var result = ""
        var end = 0
        for match in regex.matches(in: code, range: NSRange(location: 0, length: source.length)) {
            result += source.substring(with: NSRange(location: end, length: match.range.location - end))
            for character in source.substring(with: match.range) {
                result += character == "\t" ? "\u{E001}" : "\u{E000}"
            }
            end = match.range.location + match.range.length
        }
        return result + source.substring(from: end)
    }

    /// A line break in a page's source is only a space, unless it's in
    /// `<pre>`. Pages wrapped by hand came out cut mid-sentence.
    private static func joiningWrappedLines(_ html: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"(?is)<pre\b[^>]*>.*?</pre\s*>|[\r\n]+"#) else { return html }
        let source = html as NSString
        var result = ""
        var end = 0
        for match in regex.matches(in: html, range: NSRange(location: 0, length: source.length)) {
            result += source.substring(with: NSRange(location: end, length: match.range.location - end))
            let found = source.substring(with: match.range)
            result += found.hasPrefix("<") ? markingSpaces(in: found) : " "
            end = match.range.location + match.range.length
        }
        return result + source.substring(from: end)
    }

    /// The content of `<meta property="…" content="…">` (or `name=`), with
    /// the attributes in either order.
    private static func metaContent(named name: String, in html: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"(?is)<meta\b[^>]*>"#) else { return nil }
        let key = NSRegularExpression.escapedPattern(for: name)
        for match in regex.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            guard let range = Range(match.range, in: html) else { continue }
            let tag = String(html[range])
            guard tag.range(of: #"(?i)\b(property|name)\s*=\s*["']?"# + key + #"["'\s/>]"#, options: .regularExpression) != nil else {
                continue
            }
            return firstCapture(#"(?is)\bcontent\s*=\s*"([^"]*)""#, in: tag)
                ?? firstCapture(#"(?is)\bcontent\s*=\s*'([^']*)'"#, in: tag)
        }
        return nil
    }

    private static func firstCapture(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: text) else { return nil }
        let captured = text[range].trimmingCharacters(in: .whitespacesAndNewlines)
        return captured.isEmpty ? nil : captured
    }
}
