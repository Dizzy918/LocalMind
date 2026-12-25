//
//  Presentation.swift
//  LocalMind
//
//  Slides made by the model from a topic, a document or an answer.
//

import Foundation

nonisolated struct Slide: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var title: String
    var points: [String] = []
    /// What to say while it's on screen.
    var notes = ""
}

nonisolated struct Presentation: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var title: String
    var slides: [Slide]
    var look = Look.paper
    var profileID: UUID?
    var createdAt = Date()

    /// Colours as "RRGGBB", and fonts every Mac and PC has.
    enum Look: String, Codable, CaseIterable, Sendable {
        case paper, midnight, ocean, forest, sunrise, ink

        var name: String { rawValue.capitalized }

        var background: String {
            switch self {
            case .paper: "FFFFFF"
            case .midnight: "14142B"
            case .ocean: "0B3954"
            case .forest: "F3F1E7"
            case .sunrise: "FFF4EC"
            case .ink: "000000"
            }
        }
        var text: String {
            switch self {
            case .paper: "2B2B38"
            case .midnight: "E4E4F2"
            case .ocean: "E3F1F7"
            case .forest: "26352B"
            case .sunrise: "42281F"
            case .ink: "F2F2F2"
            }
        }
        var accent: String {
            switch self {
            case .paper: "4F46C8"
            case .midnight: "A79BFF"
            case .ocean: "5FD0E0"
            case .forest: "2F6B45"
            case .sunrise: "C2410C"
            case .ink: "FFD166"
            }
        }
        var font: String {
            switch self {
            case .paper, .midnight, .ink: "Arial"
            case .ocean: "Trebuchet MS"
            case .forest, .sunrise: "Georgia"
            }
        }
        var isDark: Bool { self == .midnight || self == .ocean || self == .ink }
    }

    enum Layout { case opening, points, statement }

    func layout(at index: Int) -> Layout {
        guard slides.indices.contains(index) else { return .points }
        if index == 0, slides[0].points.count <= 1 { return .opening }
        return slides[index].points.isEmpty ? .statement : .points
    }

    /// How large the points are, in points on a slide 960 wide: smaller the
    /// more there is to fit. PowerPoint doesn't shrink text until it's edited.
    static func pointSize(for points: [String]) -> Int {
        for size in stride(from: 28, through: 13, by: -1) {
            // Letters are about half as wide as the type is tall.
            let perLine = max(1, 832 / (Double(size) * 0.52))
            let lines = points.reduce(0.0) { $0 + max(1, (Double($1.count) / perLine).rounded(.up)) }
            let height = lines * Double(size) * 1.2 + Double(points.count - 1) * Double(size) * 0.55
            if height <= 350 { return size }
        }
        return 12
    }

    static func titleSize(for title: String, in layout: Layout) -> Int {
        switch layout {
        case .points: title.count > 60 ? 26 : title.count > 38 ? 30 : 36
        case .opening: title.count > 60 ? 38 : title.count > 30 ? 46 : 54
        case .statement: title.count > 120 ? 28 : title.count > 60 ? 36 : 44
        }
    }
}

nonisolated enum SlideWriting {
    static let instructions = "You write the slides for a talk. Reply with the slides alone, in the format asked for, and nothing else."

    static func prompt(topic: String, text: String?, count: Int, language: String? = nil) -> String {
        let subject = text.map { "from this text. Use only what it says.\n\n<text>\n\($0)\n</text>\n" } ?? "about: \(topic)\n"
        return """
        Write a presentation of \(count) slides \(subject)
        Rules:
        - One idea on each slide, and a title that says it
        - Two to five points on a slide, each under fifteen words
        - The slides follow from one another, and the last one says what to take away
        - Under each slide's points its notes: two or three sentences to say aloud, which don't repeat the points
        - \(WritingLanguage.rule(language, of: text == nil ? "the topic" : "the text", isAsked: text == nil))

        Format:
        # The title of the presentation
        One line under it

        ## The title of a slide
        - A point
        - Another point
        Notes: What to say
        """
    }

    /// What can be asked for on one slide.
    enum Change: CaseIterable, Sendable {
        case shorter, fuller, simpler, notes
        /// For one that's only a title so far, or not even that.
        case write

        /// What a slide with something on it can have changed.
        static let ofWritten: [Change] = [.shorter, .fuller, .simpler, .notes]

        var name: String {
            switch self {
            case .shorter: "Shorter"
            case .fuller: "More Detail"
            case .simpler: "Simpler Words"
            case .notes: "Write the Notes"
            case .write: "Write This Slide"
            }
        }

        fileprivate var task: String {
            switch self {
            case .shorter: "Say it in fewer words: at most three points, each under eight words. Keep what matters most."
            case .fuller: "Add what's missing: four or five points, each under fifteen words, with a reason or an example. No figures that aren't there already."
            case .simpler: "Say the same in plain words anyone understands. Keep names and numbers."
            case .notes: "Leave the title and the points as they are, and write new notes: three to five sentences to say aloud, which explain the points and don't repeat them."
            case .write: "It's new, so write it: two to five points, each under fifteen words, and notes of two or three sentences to say aloud. It follows from the slide before it and says nothing the others say."
            }
        }
    }

    static func prompt(_ change: Change, slide: Slide, in deck: Presentation, language: String? = nil) -> String {
        // Two can have the same title, or none.
        let place = deck.slides.firstIndex { $0.id == slide.id }.map { ", number \($0 + 1)" } ?? ""
        return """
        A presentation, "\(deck.title)", has these slides:
        \(deck.slides.prefix(40).enumerated().map { "\($0.offset + 1). \($0.element.title)" }.joined(separator: "\n"))

        This is one of them\(place):

        ## \(slide.title.isEmpty ? "(no title yet: give it one)" : slide.title)
        \(slide.points.filter { !$0.isEmpty }.map { "- \($0)" }.joined(separator: "\n"))
        Notes: \(slide.notes)

        Change this slide alone. \(change.task) Write in \(language ?? "its language"), and reply with the slide in the same format and nothing else.
        """
    }

    /// `slide` with what a reply changed; nil when there's nothing to use.
    /// What wasn't asked for stays as it was: small models change it too.
    static func changed(_ slide: Slide, _ change: Change, by reply: String) -> Slide? {
        let found = read(reply).slides
        var new = slide
        if change == .notes {
            // Some write the notes and nothing around them.
            let notes = found.first { !$0.notes.isEmpty }?.notes
                ?? (found.isEmpty ? after(Self.notes, in: joined(reply)) ?? joined(reply) : "")
            guard !notes.isEmpty else { return nil }
            new.notes = plain(notes)
        } else {
            guard let first = found.first(where: { !$0.points.isEmpty }) ?? found.first,
                  !first.points.isEmpty || (slide.points.isEmpty && change != .write) else { return nil }
            // A title someone gave a new slide is what it's to be about.
            if !first.title.isEmpty, change != .write || slide.title.isEmpty { new.title = first.title }
            new.points = first.points
            if !first.notes.isEmpty, change == .write ? slide.notes.isEmpty : !slide.notes.isEmpty { new.notes = first.notes }
        }
        return new
    }

    /// The slides written whole before a reply broke off: the last one may
    /// have been halfway.
    static func whole(in reply: String) -> (title: String?, slides: [Slide]) {
        var written = read(reply)
        if !written.slides.isEmpty { written.slides.removeLast() }
        return written
    }

    private static func joined(_ reply: String) -> String {
        reply.strippingThinkBlocks.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("```") }.joined(separator: " ")
    }

    private static let numbered = try! NSRegularExpression(
        pattern: #"^(?:slide|слайд|folie|diapositive|diapositiva|dia|幻灯片|スライド|슬라이드)\s*\d{1,3}\s*(?:[:\uFF1A.–—-]\s*|$)"#, options: .caseInsensitive)
    private static let bullet = try! NSRegularExpression(pattern: #"^(?:[-*•–+]|\d{1,2}[.)])\s+"#)
    /// Also in brackets, slanted or quoted.
    private static let notes = try! NSRegularExpression(
        pattern: #"^(?:[-*•>]\s+)?[(\[*_]{0,4}(?:(?:speaker|presenter)(?:['’]s)?\s+)?(?:notes?|бележки|заметки|notizen|notas|备注|メモ|ノート)\s*[*_]{0,3}\s*[:\uFF1A]\s*[*_]{0,3}\s*"#, options: .caseInsensitive)
    private static let notesHeading = try! NSRegularExpression(
        pattern: #"^(?:(?:speaker|presenter)(?:['’]s)?\s+)?(?:notes?|бележки|заметки|notizen|notas)[:\uFF1A]?$"#, options: .caseInsensitive)
    /// "Title: Bees", as the slide's or the talk's own.
    private static let titleLabel = try! NSRegularExpression(
        pattern: #"^(?:title|заглавие|заголовок|titel|titre|título|titolo|标题|標題)\s*[:\uFF1A]\s*"#, options: .caseInsensitive)
    private static let subtitleLabel = try! NSRegularExpression(
        pattern: #"^(?:sub-?title|подзаглавие|подзаголовок|untertitel|sous-titre|subtítulo|sottotitolo)\s*[:\uFF1A]\s*"#, options: .caseInsensitive)
    /// What stands over a slide's points and says nothing.
    private static let filler = try! NSRegularExpression(
        pattern: #"^(?:(?:key |main |bullet )?points|bullets|content|точки|съдържание|stichpunkte|inhalt)[:\uFF1A]?$"#, options: .caseInsensitive)

    /// The slides in a reply, and the title it gave them.
    static func read(_ reply: String) -> (title: String?, slides: [Slide]) {
        let lines = reply.strippingThinkBlocks.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        func level(_ line: String) -> Int { line.prefix { $0 == "#" }.count }
        func isBold(_ line: String) -> Bool {
            line.count > 4 && line.hasPrefix("**") && line.hasSuffix("**") && !line.dropFirst(2).dropLast(2).contains("**")
        }
        func isNumbered(_ line: String) -> Bool { after(numbered, in: plain(line.trimmingCharacters(in: ["#", " "]))) != nil }
        // Headings below those of the slides are part of one.
        let slideLevel = lines.map(level).filter { $0 > 1 }.min() ?? 1
        // Without other headings, lines all in bold are the titles.
        let hasBoldTitles = !lines.contains { level($0) > 1 || isNumbered($0) }
            && lines.count { isBold($0) && after(notes, in: $0) == nil } > 1

        var slides: [Slide] = []
        var title: String?
        var inNotes = false, needsTitle = false, isAfterRule = false
        for text in lines {
            if text.isEmpty || text.hasPrefix("```") { continue }
            if text.count > 2, text.allSatisfy({ "-*_=".contains($0) }) {
                isAfterRule = true
                continue
            }
            let level = level(text)
            let bare = plain(String(text.dropFirst(level)))
            if !slides.isEmpty, let rest = after(notes, in: text) {
                inNotes = true
                needsTitle = false
                slides[slides.count - 1].notes = joined(slides[slides.count - 1].notes, plain(rest.trimmingCharacters(in: CharacterSet(charactersIn: "*_)] "))))
                continue
            }
            if !slides.isEmpty, level > 0 || isBold(text), after(notesHeading, in: bare) != nil {
                inNotes = true
                continue
            }
            let name = after(numbered, in: bare)
            let isTitle = level > 0 ? level <= slideLevel || name != nil
                : name != nil && (isBold(text) || bare.count < 90) || hasBoldTitles && isBold(text)
            if isTitle, !(needsTitle && name == nil && level != slideLevel) {
                let heading = after(titleLabel, in: name ?? bare) ?? name ?? bare
                (inNotes, isAfterRule) = (false, false)
                // Not the number alone: that has its title on the next line.
                needsTitle = heading.isEmpty
                if slides.isEmpty, !needsTitle { title = heading }
                slides.append(Slide(title: heading))
                continue
            }
            // "Here are your slides:"
            guard !slides.isEmpty else { continue }
            let last = slides.count - 1
            if needsTitle {
                needsTitle = false
                if after(bullet, in: text) == nil, after(filler, in: bare) == nil {
                    slides[last].title = after(titleLabel, in: bare) ?? bare
                    if title == nil, last == 0 { title = slides[last].title }
                    continue
                }
            }
            if after(filler, in: plain(after(bullet, in: text) ?? bare)) != nil {
                inNotes = false
                continue
            }
            let isPoint = after(bullet, in: text) != nil
            // "Let me know if you'd like changes!", under a line of its own.
            if isAfterRule, !isPoint, level == 0, !slides[last].points.isEmpty { continue }
            let words = plain(after(bullet, in: text) ?? String(text.dropFirst(level)))
            if inNotes {
                slides[last].notes = joined(slides[last].notes, words)
            } else if !words.isEmpty {
                slides[last].points.append(after(subtitleLabel, in: words) ?? words)
            }
        }
        return (title, slides.filter { !$0.title.isEmpty || !$0.points.isEmpty })
    }

    private static func after(_ pattern: NSRegularExpression, in text: String) -> String? {
        guard let match = pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range, in: text) else { return nil }
        return String(text[range.upperBound...]).trimmingCharacters(in: .whitespaces)
    }

    private static func joined(_ first: String, _ second: String) -> String {
        first.isEmpty ? second : second.isEmpty ? first : first + " " + second
    }

    /// Without Markdown's marks, which a slide would show.
    static func plain(_ text: String) -> String { ReplyText.plain(text) }
}
