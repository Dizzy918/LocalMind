import Foundation

/// What a model changed in a text, as corrections to take or leave one by
/// one. Corrected in a chat, a text came back whole: finding what had been
/// changed, and undoing the one thing that was right before, was left to its
/// writer.
nonisolated enum Proofreading {
    struct Edit: Identifiable, Equatable, Sendable {
        var id = UUID()
        /// Where `old` stands in the text, in UTF-16.
        var range: NSRange
        var old: String
        var new: String
    }

    enum Kind: Sendable {
        case spelling, grammar, punctuation, capitals, spacing, wording, needless
    }

    // MARK: - What was changed

    /// The changes from `old` to `new`, with `offset` letters before `old` in
    /// the whole text. `isRewrite` takes changes close together as one: half a
    /// new sentence makes no sense.
    static func edits(from old: String, to new: String, at offset: Int = 0, isRewrite: Bool = false) -> [Edit] {
        let a = tokens(of: old), b = tokens(of: new)
        var changes: [Change] = []
        var i = 0, j = 0
        for (x, y) in DocumentComparison.matches(a, b) + [(a.count, b.count)] {
            if i < x || j < y { changes.append(Change(old: i..<x, new: j..<y)) }
            (i, j) = (x + 1, y + 1)
        }
        changes = joined(changes.map { widened($0, a, b) }, a, b, isRewrite: isRewrite)

        var starts = [0]
        for token in a { starts.append(starts[starts.count - 1] + token.utf16.count) }
        return changes.compactMap { change in
            let before = a[change.old].joined(), after = b[change.new].joined()
            guard plain(before) != plain(after), lines(before) == lines(after) else { return nil }
            let start = starts[change.old.lowerBound]
            return Edit(range: NSRange(location: offset + start, length: starts[change.old.upperBound] - start), old: before, new: after)
        }
    }

    private struct Change {
        var old: Range<Int>
        var new: Range<Int>
    }

    /// Something put in or taken out has a word beside it taken along, or
    /// there would be nothing to underline and only a comma to read.
    private static func widened(_ change: Change, _ a: [String], _ b: [String]) -> Change {
        var change = change
        let before = a[change.old].joined(), after = b[change.new].joined()
        let isMark = !before.contains(where: isWordLetter) && !after.contains(where: isWordLetter)
        guard isMark || before.isEmpty else { return change }
        func isWord(_ index: Int) -> Bool { a.indices.contains(index) && a[index].contains(where: isWordLetter) }
        func toTheLeft(_ steps: Int) {
            change.old = change.old.lowerBound - steps..<change.old.upperBound
            change.new = change.new.lowerBound - steps..<change.new.upperBound
        }
        func toTheRight(_ steps: Int) {
            change.old = change.old.lowerBound..<change.old.upperBound + steps
            change.new = change.new.lowerBound..<change.new.upperBound + steps
        }
        if isWord(change.old.lowerBound - 1) { toTheLeft(1) }
        let isSpace = (before + after).allSatisfy(\.isWhitespace)
        if isSpace, change.old.upperBound < a.count, !a[change.old.upperBound].contains(where: \.isNewline) { toTheRight(1) }
        if change.old.isEmpty, isWord(change.old.upperBound) { toTheRight(1) }
        // At the start of a line, or after a quote.
        if change.old.isEmpty, change.old.upperBound < a.count, !a[change.old.upperBound].contains(where: \.isNewline) { toTheRight(1) }
        if change.old.isEmpty, change.old.lowerBound > 0, !a[change.old.lowerBound - 1].contains(where: \.isNewline) { toTheLeft(1) }
        return change
    }

    private static func joined(_ changes: [Change], _ a: [String], _ b: [String], isRewrite: Bool) -> [Change] {
        var result: [Change] = []
        for change in changes {
            guard let last = result.last else {
                result.append(change)
                continue
            }
            let isTouching = change.old.lowerBound <= last.old.upperBound
            var isOne = isTouching
            if !isTouching {
                let between = a[last.old.upperBound..<change.old.lowerBound]
                let words = between.count { $0.contains(where: isWordLetter) }
                let hasEnd = between.contains { $0.contains(where: { $0.isNewline || ".!?。！？".contains($0) }) }
                // "teh quikc" is two misspellings, not one.
                let areWords = last.old.count == 1 && last.new.count == 1 && change.old.count == 1 && change.new.count == 1
                // "me and Anna has" to "Anna and I have": half of that is worse.
                let isMoved = !isRewrite && words <= 2 && isWordMoved(between: last, change, a, b)
                isOne = !hasEnd && (isRewrite ? words <= 2 : isMoved || between.allSatisfy { $0.allSatisfy(\.isWhitespace) } && !areWords)
            }
            if isOne {
                result[result.count - 1] = Change(
                    old: last.old.lowerBound..<max(last.old.upperBound, change.old.upperBound),
                    new: last.new.lowerBound..<max(last.new.upperBound, change.new.upperBound)
                )
            } else {
                result.append(change)
            }
        }
        return result
    }

    /// Whether a word taken out at one of them is put in at the other.
    private static func isWordMoved(between first: Change, _ second: Change, _ a: [String], _ b: [String]) -> Bool {
        func gone(_ change: Change) -> (out: Set<String>, new: Set<String>) {
            let old = Set(a[change.old].map { $0.lowercased() }.filter { $0.contains(where: isWordLetter) })
            let new = Set(b[change.new].map { $0.lowercased() }.filter { $0.contains(where: isWordLetter) })
            return (old.subtracting(new), new.subtracting(old))
        }
        let one = gone(first), other = gone(second)
        return !one.out.isDisjoint(with: other.new) || !one.new.isDisjoint(with: other.out)
    }

    private static func isWordLetter(_ character: Character) -> Bool { character.isLetter || character.isNumber }

    private static func lines(_ text: String) -> Int { text.count(where: \.isNewline) }

    /// Which kind of quotes or dashes a model writes is no correction.
    private static func plain(_ text: String) -> String {
        String(text.map { character -> Character in
            switch character {
            case "“", "”", "„", "«", "»", "‟": "\""
            case "‘", "’", "‚", "‛": "'"
            case "–", "—", "‑", "‐", "−": "-"
            case "\u{A0}", "\u{202F}": " "
            default: character
            }
        })
    }

    /// Words ("don't" is one), stretches of spaces, and marks by themselves.
    static func tokens(of text: String) -> [String] {
        let letters = Array(text)
        var tokens: [String] = []
        var index = 0
        while index < letters.count {
            let start = index
            let first = letters[index]
            index += 1
            if first.isNewline {
                // Each by itself, so that a paragraph taken out is no riddle.
            } else if first.isWhitespace {
                while index < letters.count, letters[index].isWhitespace, !letters[index].isNewline { index += 1 }
            } else if isWordLetter(first), !isWide(first) {
                while index < letters.count {
                    let isInside = "'’-".contains(letters[index]) && index + 1 < letters.count && isWordLetter(letters[index + 1])
                    guard isWordLetter(letters[index]) && !isWide(letters[index]) || isInside else { break }
                    index += 1
                }
            }
            tokens.append(String(letters[start..<index]))
        }
        return tokens
    }

    /// Chinese and Japanese put no spaces between words.
    private static func isWide(_ character: Character) -> Bool { (character.unicodeScalars.first?.value ?? 0) > 0x2E80 }

    // MARK: - What kind of change

    /// `isKnown` says whether a word is in a dictionary.
    static func kind(of edit: Edit, isKnown: (String) -> Bool) -> Kind {
        let old = edit.old.trimmingCharacters(in: .whitespaces), new = edit.new.trimmingCharacters(in: .whitespaces)
        if new.isEmpty { return .needless }
        if old.lowercased() == new.lowercased(), old != new { return .capitals }
        if old.filter({ !$0.isWhitespace }) == new.filter({ !$0.isWhitespace }) { return .spacing }
        if old.lowercased().filter(isWordLetter) == new.lowercased().filter(isWordLetter) { return .punctuation }
        let before = words(old), after = words(new)
        if before.count == 1, let word = before.first, !isKnown(word) { return .spelling }
        return before.count <= 2 && after.count <= 3 ? .grammar : .wording
    }

    private static func words(_ text: String) -> [String] { tokens(of: text).filter { $0.contains(where: isWordLetter) } }

    /// Whether `new` can be `old` corrected at all. A small model sometimes
    /// answers a text, or sends back something else.
    static func isCorrection(_ new: String, of old: String) -> Bool {
        let before = words(old.lowercased()), after = words(new.lowercased())
        guard before.count >= 6 else { return after.count <= before.count * 2 + 6 }
        let kept = DocumentComparison.matches(before, after).count
        return kept * 5 >= before.count * 2 && after.count <= before.count * 2
    }

    // MARK: - Taking them, and writing on

    /// `text` with `edit` made.
    static func applying(_ edit: Edit, to text: String) -> String {
        (text as NSString).replacingCharacters(in: edit.range, with: edit.new)
    }

    /// The others, where they stand once `edit` is made.
    static func remaining(_ edits: [Edit], after edit: Edit) -> [Edit] {
        moved(edits.filter { $0.id != edit.id }, changed: edit.range, by: (edit.new as NSString).length - edit.range.length)
    }

    /// `edits` of `old`, now that it was changed by hand into `new`. What was
    /// written over is gone.
    static func moved(_ edits: [Edit], from old: String, to new: String) -> [Edit] {
        guard !edits.isEmpty else { return [] }
        let a = Array(old.utf16), b = Array(new.utf16)
        var start = 0
        while start < a.count, start < b.count, a[start] == b[start] { start += 1 }
        var end = 0
        while end < a.count - start, end < b.count - start, a[a.count - 1 - end] == b[b.count - 1 - end] { end += 1 }
        let changed = NSRange(location: start, length: a.count - end - start)
        let text = new as NSString
        return moved(edits, changed: changed, by: b.count - a.count).filter {
            NSMaxRange($0.range) <= text.length && text.substring(with: $0.range) == $0.old
        }
    }

    private static func moved(_ edits: [Edit], changed: NSRange, by difference: Int) -> [Edit] {
        edits.compactMap { edit in
            if NSMaxRange(edit.range) <= changed.location { return edit }
            guard edit.range.location >= NSMaxRange(changed) else { return nil }
            var edit = edit
            edit.range.location += difference
            return edit
        }
    }

    // MARK: - Asking why

    static func question(about edit: Edit, in text: String) -> String {
        let whole = text as NSString
        let line = whole.lineRange(for: edit.range)
        // Not a whole page in one line.
        let start = max(line.location, edit.range.location - 300), end = min(NSMaxRange(line), NSMaxRange(edit.range) + 300)
        let around = whole.substring(with: whole.rangeOfComposedCharacterSequences(for: NSRange(location: start, length: end - start)))
        let change = edit.new.isEmpty ? "was taken out" : "was changed to \u{201C}\(edit.new)\u{201D}"
        return "In this passage, \u{201C}\(edit.old)\u{201D} \(change):\n\n<text>\n\(around.trimmingCharacters(in: .whitespacesAndNewlines))\n</text>\n\n"
            + "Say in one or two short sentences why that is better, naming the rule if there is one. Answer in the language of the passage, with nothing else."
    }

    static let example = """
    Dear Mrs Novak,

    thank you for you're letter from last week. We was very happy too hear that the the new windows arrived in good condition , and that your neighbours has asked about them.

    Unfortunatly our colleague who usualy handles orders is on holiday until monday. She will definately call you as soon as she come back. If its urgent please write to me direct.

    Kind regards
    Anna
    """
}
