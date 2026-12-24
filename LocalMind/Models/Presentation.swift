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

    static func prompt(topic: String, text: String?, count: Int) -> String {
        let subject = text.map { "from this text. Use only what it says.\n\n<text>\n\($0)\n</text>\n" } ?? "about: \(topic)\n"
        return """
        Write a presentation of \(count) slides \(subject)
        Rules:
        - One idea on each slide, and a title that says it
        - Two to five points on a slide, each under fifteen words
        - The slides follow from one another, and the last one says what to take away
        - Notes: two or three sentences to say aloud, which don't repeat the points
        - Write in the language of \(text == nil ? "the topic" : "the text")

        Format:
        # The title of the presentation
        One line under it

        ## The title of a slide
        - A point
        - Another point
        Notes: What to say
        """
    }

    private static let numbered = try? NSRegularExpression(
        pattern: #"^(?:slide|слайд|folie|diapositive|diapositiva)\s*\d{1,3}\s*(?:[:.–—-]\s*|$)"#, options: .caseInsensitive)
    private static let bullet = try? NSRegularExpression(pattern: #"^(?:[-*•–+]|\d{1,2}[.)])\s+"#)
    private static let notes = try? NSRegularExpression(
        pattern: #"^[*_]{0,3}(?:speaker(?:['’]s)?\s+)?(?:notes?|бележки|заметки|notizen|notas|note)\s*[*_]{0,3}\s*[::]\s*[*_]{0,3}\s*"#, options: .caseInsensitive)

    /// The slides in a reply, and the title it gave them.
    static func read(_ reply: String) -> (title: String?, slides: [Slide]) {
        var slides: [Slide] = []
        var title: String?
        var inNotes = false
        for line in reply.strippingThinkBlocks.components(separatedBy: .newlines) {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.isEmpty || text.hasPrefix("```") || text.count > 2 && text.allSatisfy({ "-*_=".contains($0) }) { continue }
            if let heading = heading(in: text) {
                inNotes = false
                if slides.isEmpty { title = heading }
                slides.append(Slide(title: heading))
                continue
            }
            // "Here are your slides:"
            guard !slides.isEmpty else { continue }
            let last = slides.count - 1
            if let rest = after(notes, in: text) {
                inNotes = true
                slides[last].notes = joined(slides[last].notes, plain(rest))
            } else if inNotes {
                slides[last].notes = joined(slides[last].notes, plain(after(bullet, in: text) ?? text))
            } else {
                let point = plain(after(bullet, in: text) ?? text)
                if !point.isEmpty { slides[last].points.append(point) }
            }
        }
        return (title, slides.filter { !$0.title.isEmpty || !$0.points.isEmpty })
    }

    /// "## A title", or "**Slide 3: A title**".
    private static func heading(in line: String) -> String? {
        let marks = line.prefix { $0 == "#" }.count
        var text = String(line.dropFirst(marks)).trimmingCharacters(in: .whitespaces)
        let isBold = text.hasPrefix("**") && text.hasSuffix("**") && text.count > 4
        text = plain(text)
        let named = after(numbered, in: text)
        guard marks > 0 || named != nil && (isBold || text.count < 90) else { return nil }
        guard let named else { return text }
        return named.isEmpty ? nil : named
    }

    private static func after(_ pattern: NSRegularExpression?, in text: String) -> String? {
        guard let match = pattern?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range, in: text) else { return nil }
        return String(text[range.upperBound...]).trimmingCharacters(in: .whitespaces)
    }

    private static func joined(_ first: String, _ second: String) -> String {
        first.isEmpty ? second : second.isEmpty ? first : first + " " + second
    }

    /// Without Markdown's marks, which a slide would show.
    static func plain(_ text: String) -> String {
        var text = text
        for mark in ["**", "__", "`"] where text.components(separatedBy: mark).count.isMultiple(of: 2) == false {
            text = text.replacingOccurrences(of: mark, with: "")
        }
        return text.trimmingCharacters(in: .whitespaces)
    }
}
