import Foundation

/// A notebook exported from Evernote (.enex): its notes with their titles,
/// days, tags, checklists and tasks, and what's in the files attached to
/// them. Joplin, Apple Notes helpers and others write the same kind.
nonisolated enum EvernoteText {
    static func text(
        _ data: Data, readingFiles: EmailText.FileReader = { _, _ in nil }, progress: ((Double) -> Void)? = nil
    ) -> String? {
        let places = notes(in: data)
        var texts: [String] = []
        for (index, place) in places.enumerated() {
            if Task.isCancelled { return nil }
            if let text = note(place, in: data, readingFiles: readingFiles) { texts.append(text) }
            progress?(Double(index + 1) / Double(places.count))
        }
        return texts.isEmpty ? nil : texts.joined(separator: "\n\n")
    }

    // MARK: - Where things are

    private struct Place {
        var whole: Range<Int>
        /// The attached files, in base64: nearly all of the file.
        var files: [Range<Int>] = []
    }

    /// Goes from "<" to "<", of which base64 has none: a notebook with
    /// photos is hundreds of megabytes.
    private static func notes(in data: Data) -> [Place] {
        let tags = ["<note>", "</note>", "<resource>", "</resource>"].map { Array($0.utf8) }
        var result: [Place] = []
        var open: Place?
        var file: Int?
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            guard let base = bytes.baseAddress else { return }
            var index = 0
            while index < bytes.count, let found = memchr(base + index, 60, bytes.count - index) {
                let start = base.distance(to: UnsafeRawPointer(found))
                index = start + 1
                guard let tag = tags.firstIndex(where: { start + $0.count <= bytes.count && memcmp(base + start, $0, $0.count) == 0 }) else { continue }
                let end = start + tags[tag].count
                index = end
                switch tag {
                case 0: (open, file) = (Place(whole: end..<end), nil)
                case 1:
                    if var place = open {
                        place.whole = place.whole.lowerBound..<start
                        result.append(place)
                    }
                    open = nil
                case 2: file = end
                default:
                    if let start = file { open?.files.append(start..<end - tags[tag].count) }
                    file = nil
                }
            }
        }
        return result
    }

    // MARK: - A note

    private static func note(_ place: Place, in data: Data, readingFiles: EmailText.FileReader) -> String? {
        func written(_ range: Range<Int>) -> String {
            String(decoding: data[data.startIndex + range.lowerBound..<data.startIndex + range.upperBound], as: UTF8.self)
        }
        var about = ""
        var next = place.whole.lowerBound
        for file in place.files {
            about += written(next..<file.lowerBound)
            next = file.upperBound
        }
        about += written(next..<place.whole.upperBound)

        var body = ""
        if let start = about.range(of: "<content>"), let end = about.range(of: "</content>", options: .backwards), start.upperBound <= end.lowerBound {
            body = String(about[start.upperBound..<end.lowerBound])
            about.removeSubrange(start.lowerBound..<end.upperBound)
        }
        let tasks = values("task", in: about).compactMap(task)
        about = about.replacingOccurrences(of: "(?s)<task>.*?</task>", with: "", options: .regularExpression)

        let named = values("title", in: about).first.map(plain) ?? ""
        let title = named.isEmpty ? "Untitled note" : named
        let created = values("created", in: about).first.flatMap(day)
        let updated = values("updated", in: about).first.flatMap(day)
        let days = [created.map { "Created: \($0)" }, updated == created ? nil : updated.map { "Changed: \($0)" }].compactMap { $0 }
        let labels = values("tag", in: about).map(plain).filter { !$0.isEmpty }
        let attached = EmailText.files(place.files.compactMap { file(written($0)) }, readBy: readingFiles)
        let facts = [days.joined(separator: ", "), labels.isEmpty ? "" : "Tags: " + labels.joined(separator: ", ")]
            + (values("source-url", in: about).first.map { ["From: " + plain($0)] } ?? []) 
            + attached.lines.map(leavingOutUnnamed)
        let kept = facts.filter { !$0.isEmpty }

        let parts = [readable(body), tasks.isEmpty ? nil : "Tasks:\n" + tasks.joined(separator: "\n")].compactMap { $0 } + attached.texts
        guard !parts.isEmpty || !named.isEmpty else { return nil }
        // Each passage says which note it's from.
        return MailboxText.inPieces(
            parts, first: (["── \(title) ──"] + kept).joined(separator: "\n"), again: "── \(title), continued ──"
        )
    }

    /// "Attachments (not included here): picture.png, picture.png, …" says
    /// nothing about them.
    private static func leavingOutUnnamed(_ line: String) -> String {
        guard line.contains("picture."), let colon = line.range(of: ": ") else { return line }
        let names = line[colon.upperBound...].components(separatedBy: ", ")
        let pictures = names.filter { $0.hasPrefix("picture.") }.count
        let kept = names.filter { !$0.hasPrefix("picture.") } + (pictures == 0 ? [] : [pictures == 1 ? "a picture" : "\(pictures) pictures"])
        return line[..<colon.upperBound] + kept.joined(separator: ", ")
    }

    /// Its text, with the boxes of its checklists.
    private static func readable(_ content: String) -> String? {
        var html = content
        if html.contains("<![CDATA[") {
            html = html.replacingOccurrences(of: "]]]]><![CDATA[>", with: "\u{E000}")
                .replacingOccurrences(of: "<![CDATA[", with: "").replacingOccurrences(of: "]]>", with: "")
                .replacingOccurrences(of: "\u{E000}", with: "]]>")
        } else {
            html = SpreadsheetText.decodeEntities(html)
        }
        html = leavingOutTaskGroups(html)
        for (pattern, kept) in [
            (#"(?s)<\?xml.*?\?>|<!DOCTYPE[^>]*>"#, ""),
            (#"(?s)<en-crypt\b[^>]*>.*?</en-crypt\s*>"#, "[encrypted in Evernote]"),
            (#"<en-todo\b[^>]*checked="true"[^>]*>"#, "☑ "),
            (#"<en-todo\b[^>]*>"#, "☐ "),
            (#"(<li\b[^>]*--en-checked:\s*true[^>]*>\s*(?:<div\b[^>]*>)?)"#, "$1☑ "),
            (#"(<li\b[^>]*--en-checked:\s*false[^>]*>\s*(?:<div\b[^>]*>)?)"#, "$1☐ "),
            (#"</?en-(note|media)\b[^>]*>"#, "\n"),
        ] {
            html = html.replacingOccurrences(of: pattern, with: kept, options: .regularExpression)
        }
        return WebPageImporter.readableText(ofBody: html, addsTotals: true)
    }

    /// Where the tasks go is a box that says "Content not supported".
    private static func leavingOutTaskGroups(_ html: String) -> String {
        guard html.contains("--en-task-group"), let regex = try? NSRegularExpression(pattern: #"<(/?)div\b[^>]*?(/?)>"#) else { return html }
        let source = html as NSString
        var result = ""
        var next = 0
        var depth = 0
        for match in regex.matches(in: html, range: NSRange(location: 0, length: source.length)) {
            let isEnd = match.range(at: 1).length > 0, isEmpty = match.range(at: 2).length > 0
            if depth == 0 {
                guard !isEnd, !isEmpty, source.substring(with: match.range).contains("--en-task-group") else { continue }
                result += source.substring(with: NSRange(location: next, length: match.range.location - next))
                next = source.length
                depth = 1
            } else if !isEmpty {
                depth += isEnd ? -1 : 1
                if depth == 0 { next = match.range.location + match.range.length }
            }
        }
        return next < source.length ? result + source.substring(from: next) : result
    }

    private static func task(_ written: String) -> String? {
        guard let title = values("title", in: written).first.map(plain), !title.isEmpty else { return nil }
        let isDone = values("taskStatus", in: written).first == "completed"
        let due = values("dueDate", in: written).first.flatMap(day)
        return (isDone ? "☑ " : "☐ ") + title + (due.map { " (due \($0))" } ?? "")
    }

    private static func file(_ written: String) -> (name: String, data: Data?)? {
        guard let start = written.range(of: "<data"), let open = written[start.upperBound...].firstIndex(of: ">"),
              let end = written.range(of: "</data>", range: open..<written.endIndex) else { return nil }
        let rest = String(written[end.upperBound...])
        let type = values("mime", in: rest).first.map(plain) ?? ""
        var name = values("file-name", in: rest).first.map(plain) ?? ""
        let ending = ["application/pdf": "pdf", "image/png": "png", "image/jpeg": "jpg", "image/gif": "gif", "image/webp": "webp",
                      "image/heic": "heic", "text/plain": "txt", "text/csv": "csv"][type]
        if name.isEmpty {
            guard let ending else { return nil }
            name = (type.hasPrefix("image/") ? "picture." : "file.") + ending
        } else if (name as NSString).pathExtension.isEmpty, let ending {
            name += "." + ending
        }
        return (name, Data(base64Encoded: String(written[written.index(after: open)..<end.lowerBound]), options: .ignoreUnknownCharacters))
    }

    // MARK: - Pieces

    private static func values(_ tag: String, in text: String) -> [String] {
        guard text.contains("<\(tag)>"), let regex = try? NSRegularExpression(pattern: "(?s)<\(tag)>(.*?)</\(tag)>") else { return [] }
        let source = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: source.length)).map { source.substring(with: $0.range(at: 1)) }
    }

    private static func plain(_ text: String) -> String {
        SpreadsheetText.decodeEntities(text.replacingOccurrences(of: "<![CDATA[", with: "").replacingOccurrences(of: "]]>", with: ""))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// 20260302T093733Z, which is in UTC: an evening in New York is the next
    /// day there.
    static func day(_ written: String) -> String? { day(written, in: .current) }

    static func day(_ written: String, in zone: TimeZone) -> String? {
        let reader = DateFormatter()
        reader.locale = Locale(identifier: "en_US_POSIX")
        reader.timeZone = TimeZone(identifier: "UTC")
        reader.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        guard let date = reader.date(from: written.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        reader.timeZone = zone
        reader.dateFormat = "yyyy-MM-dd"
        return reader.string(from: date)
    }
}
