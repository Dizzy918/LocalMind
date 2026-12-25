import Foundation

/// Two versions of a document, sentence by sentence: what was added, removed
/// and reworded. Worked out here, not by a model, which skips changes and
/// makes some up; a model can then say what they mean.
nonisolated struct DocumentComparison: Equatable, Sendable {
    struct Piece: Equatable, Sendable {
        enum Kind: Sendable { case same, added, removed }
        var kind: Kind
        var text: String
    }

    struct Sentence: Equatable, Sendable {
        enum Kind: Sendable { case same, added, removed, reworded }
        var kind: Kind
        var pieces: [Piece]
        /// Removed here and added elsewhere, word for word, or the other way
        /// round: said twice, it looked like two changes to what it says.
        var isMoved = false
        /// Only the number in front changed, as every clause's does after
        /// one that was put in.
        var isRenumbered = false

        var earlier: String { pieces.filter { $0.kind != .added }.map(\.text).joined() }
        var later: String { pieces.filter { $0.kind != .removed }.map(\.text).joined() }
    }

    struct Paragraph: Equatable, Sendable, Identifiable {
        var id: Int
        var sentences: [Sentence]

        var isChanged: Bool { sentences.contains { $0.kind != .same } }
    }

    private(set) var paragraphs: [Paragraph] = []

    var changes: [Sentence] { paragraphs.flatMap(\.sentences).filter { $0.kind != .same } }

    init(earlier: String, later: String) {
        let old = Self.units(of: earlier), new = Self.units(of: later)
        let oldKeys = old.map { Self.key($0.text) }, newKeys = new.map { Self.key($0.text) }
        let same = Self.matches(oldKeys, newKeys)
        var sentences: [(Sentence, startsParagraph: Bool)] = []
        var i = 0, j = 0
        for (a, b) in same + [(old.count, new.count)] {
            Self.pair(Array(old[i..<a]), Array(new[j..<b])).forEach { sentences.append($0) }
            if a < old.count { sentences.append((Sentence(kind: .same, pieces: [Piece(kind: .same, text: new[b].text)]), new[b].startsParagraph)) }
            (i, j) = (a + 1, b + 1)
        }
        Self.findMoved(&sentences)
        for (sentence, starts) in sentences {
            if starts || paragraphs.isEmpty {
                paragraphs.append(Paragraph(id: paragraphs.count, sentences: [sentence]))
            } else {
                paragraphs[paragraphs.count - 1].sentences.append(sentence)
            }
        }
    }

    // MARK: - For a model

    /// The changes as a list, in order.
    var list: String {
        var lines = changes.compactMap { change -> String? in
            if change.isRenumbered { return nil }
            switch change.kind {
            case .added: return (change.isMoved ? "MOVED, WORDS UNCHANGED: " : "ADDED: ") + change.later
            case .removed: return change.isMoved ? nil : "REMOVED: \(change.earlier)"
            default: return "CHANGED FROM: \(change.earlier)\nTO: \(change.later)"
            }
        }
        let renumbered = changes.filter(\.isRenumbered).compactMap { change -> String? in
            guard let old = Self.number(in: change.earlier), let new = Self.number(in: change.later) else { return nil }
            return "\(old) is now \(new)"
        }
        if !renumbered.isEmpty { lines.append("ONLY RENUMBERED: " + renumbered.joined(separator: ", ")) }
        return lines.joined(separator: "\n\n")
    }

    private static let leadingNumber = try! NSRegularExpression(
        pattern: #"^(?:(?:§|art(?:icle|\.)?|section|clause|чл\.?|член|artikel|artículo|articolo)\s*)?\(?(?:\d{1,3}(?:\.\d{1,3})*[.)]?|[a-zа-я][.)])(?=\s)"#, options: .caseInsensitive)

    /// "3.2" or "Art. 5." at the start of a clause.
    private static func number(in text: String) -> String? {
        leadingNumber.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
            .flatMap { Range($0.range, in: text) }.map { String(text[$0]) }
    }

    private static func isRenumbered(_ old: String, _ new: String) -> Bool {
        guard let a = number(in: old), let b = number(in: new), key(a) != key(b) else { return false }
        let rest = key(String(old.dropFirst(a.count)))
        return !rest.isEmpty && rest == key(String(new.dropFirst(b.count)))
    }

    /// Pairs what was taken out with the same put in elsewhere. A word or two,
    /// such as "Yes.", is in a text many times over and says nothing.
    private static func findMoved(_ sentences: inout [(Sentence, startsParagraph: Bool)]) {
        /// Without its number: a clause that moved has another.
        func bare(_ text: String) -> String { key(String(text.dropFirst(number(in: text)?.count ?? 0))) }
        var gone: [String: [Int]] = [:]
        for (index, entry) in sentences.enumerated() where entry.0.kind == .removed {
            let key = bare(entry.0.earlier)
            if key.count >= 15 { gone[key, default: []].append(index) }
        }
        guard !gone.isEmpty else { return }
        for index in sentences.indices where sentences[index].0.kind == .added {
            let key = bare(sentences[index].0.later)
            guard let from = gone[key]?.first else { continue }
            gone[key]?.removeFirst()
            sentences[index].0.isMoved = true
            sentences[from].0.isMoved = true
        }
    }

    static func question(earlier: String, later: String) -> String {
        "These are all the changes from \u{201C}\(earlier)\u{201D} to \u{201C}\(later)\u{201D}. What do they come to? "
            + "Start with the changes that matter most and say what each one means in practice, and for whom. "
            + "Put changes of wording alone in one line at the end."
    }

    // MARK: - Sentences

    struct Unit: Equatable, Sendable {
        var text: String
        var startsParagraph: Bool
    }

    /// The sentences of a text. A PDF breaks its lines where the page ends,
    /// elsewhere in each version, so lines are put back together first.
    static func units(of text: String) -> [Unit] {
        paragraphs(of: withoutRunningHeads(text)).flatMap { paragraph in
            sentences(of: paragraph).enumerated().map { Unit(text: $0.element, startsParagraph: $0.offset == 0) }
        }
    }

    private static let pageNumber = try! NSRegularExpression(
        pattern: #"^(?:[-–—]\s*)?(?:(?:page|стр(?:аница|\.)?|seite|página|pagina)\s*)?\d{1,4}(?:\s*(?:/|of|от|из|von|de|di|sur)\s*\d{1,4})?(?:\s*[-–—])?$"#, options: .caseInsensitive)
    private static let ownLine = try! NSRegularExpression(pattern: #"^(?:[-*•–‣◦#>|]|\(?(?:\d{1,3}|[a-zа-я]|[ivx]{1,4})(?:\.\d{1,3})*[.)]\s)|\||\t"#, options: .caseInsensitive)

    /// Without what stands at the top or foot of most pages, such as a
    /// document's name. The pages end elsewhere in the other version, so it
    /// was found in the middle of other sentences there.
    static func withoutRunningHeads(_ text: String) -> String {
        var pages = text.components(separatedBy: DocumentPages.mark).map { $0.components(separatedBy: "\n") }
        guard pages.count >= 3 else { return text }
        /// The line, and the line with each number that could be the page's
        /// given as how far it is from the page: a number that doesn't go up
        /// with the pages, such as a sum, makes a line of its own.
        func forms(_ line: String, page: Int) -> [String] {
            let line = line.lowercased().filter { !$0.isWhitespace }
            let numbers = line.matches(of: /[0-9]{1,4}/).suffix(4)
            return [line] + numbers.compactMap { match in
                Int(match.output).map { line.replacingCharacters(in: match.range, with: "#\($0 - page)") }
            }
        }
        /// The two lines at each end that say something.
        func ends(_ page: [String]) -> [Int] {
            let written = page.indices.filter { !page[$0].allSatisfy(\.isWhitespace) }
            guard written.count > 4 else { return [] }
            return Array(written.prefix(2) + written.suffix(2))
        }
        var counts: [String: Int] = [:]
        for (index, page) in pages.enumerated() {
            for form in Set(ends(page).flatMap { forms(page[$0], page: index) }) { counts[form, default: 0] += 1 }
        }
        let least = max(3, pages.count / 2)
        for index in pages.indices {
            for line in ends(pages[index]).reversed() {
                if forms(pages[index][line], page: index).contains(where: { counts[$0, default: 0] >= least }) { pages[index].remove(at: line) }
            }
        }
        return pages.map { $0.joined(separator: "\n") }.joined(separator: DocumentPages.mark)
    }

    static func paragraphs(of text: String) -> [String] {
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        func fits(_ pattern: NSRegularExpression, _ line: String) -> Bool {
            pattern.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil
        }
        let pageNumbers = barePageNumbers(in: lines)
        // How wide its lines are, if it was broken into lines at all.
        let lengths = lines.map(\.count).filter { $0 > 0 }.sorted()
        let width = lengths.isEmpty ? 0 : lengths[lengths.count * 9 / 10]
        let isWrapped = (35...130).contains(width) && lengths.filter { $0 > width * 7 / 10 }.count * 3 > lengths.count
        var result: [String] = []
        var last = "" // The line before, as it stood.
        for line in lines {
            if fits(pageNumber, line), Int(line) == nil || pageNumbers.contains(line) { continue }
            defer { last = line }
            guard !line.isEmpty else { continue }
            guard isWrapped, !last.isEmpty, !result.isEmpty, !fits(ownLine, line), !last.contains("|"),
                  last.count * 10 >= width * 7 || line.first?.isLowercase == true else {
                result.append(line)
                continue
            }
            if last.hasSuffix("-"), last.dropLast().last?.isLetter == true, line.first?.isLowercase == true {
                result[result.count - 1].removeLast()
                result[result.count - 1] += line
            } else {
                result[result.count - 1] += " " + line
            }
        }
        return result
    }

    /// The numbers alone on a line that are its pages': each is there once and
    /// follows the one before, or is the first. Every such line was left out,
    /// so a price in a table that went from 500 to 650 was no change at all.
    private static func barePageNumbers(in lines: [String]) -> Set<String> {
        var places: [Int: [Int]] = [:]
        for (place, line) in lines.enumerated() where line.count <= 4 {
            guard line.allSatisfy(\.isNumber), let number = Int(line) else { continue }
            places[number, default: []].append(place)
        }
        let once = places.filter { $0.value.count == 1 }.compactMapValues(\.first)
        return Set(once.compactMap { number, place in
            let follows = once[number - 1].map { $0 < place } ?? false
            let goesOn = once[number + 1].map { $0 > place } ?? false
            return number == 1 || follows || goesOn ? lines[place] : nil
        })
    }

    static func sentences(of paragraph: String) -> [String] {
        guard !paragraph.contains("|") else { return [paragraph] }
        let characters = Array(paragraph)
        var result: [String] = []
        var start = 0
        for index in characters.indices.dropLast() {
            let isWide = "。！？".contains(characters[index])
            guard isWide || ".!?;".contains(characters[index]) && characters[index + 1].isWhitespace else { continue }
            if characters[index] == "." {
                // "Art. 5", "Mr. Smith", "e.g. this".
                let word = characters[start..<index].reversed().prefix { !$0.isWhitespace }
                let next = characters[(index + 1)...].first { !$0.isWhitespace }
                let isShort = word.count < 4 && word.last?.isUppercase == true || word.count == 1 || word.count < 4 && index - start < 4
                if isShort || word.contains(".") || next?.isLowercase == true { continue }
            }
            result.append(String(characters[start...index]).trimmingCharacters(in: .whitespaces))
            start = index + 1
        }
        let rest = String(characters[start...]).trimmingCharacters(in: .whitespaces)
        if !rest.isEmpty { result.append(rest) }
        return result
    }

    /// What makes two sentences the same: not their spaces, nor which kind of
    /// quotes or dashes the program that saved them put in.
    static func key(_ text: String) -> String {
        var key = ""
        for character in text where !character.isWhitespace {
            switch character {
            case "“", "”", "„", "«", "»", "‟": key.append("\"")
            case "‘", "’", "‚", "‛": key.append("'")
            case "–", "—", "‑", "‐", "−": key.append("-")
            case "\u{AD}", "\u{200B}": break
            default: key.append(character)
            }
        }
        return key
    }

    // MARK: - Finding what's the same

    /// The longest run of what's the same in both, in order. Fixed first at
    /// what each has only once, so that thousands of sentences take no time.
    static func matches<Key: Hashable>(_ a: [Key], _ b: [Key]) -> [(Int, Int)] {
        var result: [(Int, Int)] = []
        func search(_ aStart: Int, _ aEnd: Int, _ bStart: Int, _ bEnd: Int) {
            var (aStart, aEnd, bStart, bEnd) = (aStart, aEnd, bStart, bEnd)
            while aStart < aEnd, bStart < bEnd, a[aStart] == b[bStart] {
                result.append((aStart, bStart))
                aStart += 1
                bStart += 1
            }
            var ending: [(Int, Int)] = []
            while aStart < aEnd, bStart < bEnd, a[aEnd - 1] == b[bEnd - 1] {
                aEnd -= 1
                bEnd -= 1
                ending.append((aEnd, bEnd))
            }
            defer { result.append(contentsOf: ending.reversed()) }
            guard aStart < aEnd, bStart < bEnd else { return }
            let anchors = anchors(aStart, aEnd, bStart, bEnd)
            guard !anchors.isEmpty else {
                if (aEnd - aStart) * (bEnd - bStart) <= 4_000_000 {
                    result.append(contentsOf: common(aStart, aEnd, bStart, bEnd))
                }
                return
            }
            var (i, j) = (aStart, bStart)
            for (x, y) in anchors {
                search(i, x, j, y)
                result.append((x, y))
                (i, j) = (x + 1, y + 1)
            }
            search(i, aEnd, j, bEnd)
        }

        /// What's once in each, as many as follow one another in both.
        func anchors(_ aStart: Int, _ aEnd: Int, _ bStart: Int, _ bEnd: Int) -> [(Int, Int)] {
            var places: [Key: (a: Int, b: Int, aCount: Int, bCount: Int)] = [:]
            for i in aStart..<aEnd {
                places[a[i], default: (i, 0, 0, 0)].aCount += 1
            }
            for j in bStart..<bEnd where places[b[j]] != nil {
                places[b[j]]!.b = j
                places[b[j]]!.bCount += 1
            }
            let once = places.values.filter { $0.aCount == 1 && $0.bCount == 1 }.sorted { $0.a < $1.a }
            // The longest that rises in `b` too.
            var tails: [Int] = [] // indices into `once`
            var before = [Int?](repeating: nil, count: once.count)
            for (index, place) in once.enumerated() {
                var low = 0, high = tails.count
                while low < high {
                    let middle = (low + high) / 2
                    if once[tails[middle]].b < place.b { low = middle + 1 } else { high = middle }
                }
                before[index] = low > 0 ? tails[low - 1] : nil
                if low == tails.count { tails.append(index) } else { tails[low] = index }
            }
            var chain: [(Int, Int)] = []
            var next = tails.last
            while let index = next {
                chain.append((once[index].a, once[index].b))
                next = before[index]
            }
            return chain.reversed()
        }

        func common(_ aStart: Int, _ aEnd: Int, _ bStart: Int, _ bEnd: Int) -> [(Int, Int)] {
            let rows = aEnd - aStart, columns = bEnd - bStart
            var lengths = [Int32](repeating: 0, count: (rows + 1) * (columns + 1))
            for i in stride(from: rows - 1, through: 0, by: -1) {
                for j in stride(from: columns - 1, through: 0, by: -1) {
                    lengths[i * (columns + 1) + j] = a[aStart + i] == b[bStart + j]
                        ? lengths[(i + 1) * (columns + 1) + j + 1] + 1
                        : max(lengths[(i + 1) * (columns + 1) + j], lengths[i * (columns + 1) + j + 1])
                }
            }
            var found: [(Int, Int)] = []
            var i = 0, j = 0
            while i < rows, j < columns {
                if a[aStart + i] == b[bStart + j] {
                    found.append((aStart + i, bStart + j))
                    i += 1
                    j += 1
                } else if lengths[(i + 1) * (columns + 1) + j] >= lengths[i * (columns + 1) + j + 1] {
                    i += 1
                } else {
                    j += 1
                }
            }
            return found
        }

        search(0, a.count, 0, b.count)
        return result
    }

    // MARK: - What isn't the same

    /// Sentences between two that match: the ones much alike are one,
    /// reworded, the others were removed or added.
    private static func pair(_ old: [Unit], _ new: [Unit]) -> [(Sentence, startsParagraph: Bool)] {
        func removed(_ unit: Unit) -> (Sentence, startsParagraph: Bool) {
            (Sentence(kind: .removed, pieces: [Piece(kind: .removed, text: unit.text)]), unit.startsParagraph)
        }
        func added(_ unit: Unit) -> (Sentence, startsParagraph: Bool) {
            (Sentence(kind: .added, pieces: [Piece(kind: .added, text: unit.text)]), unit.startsParagraph)
        }
        guard !old.isEmpty, !new.isEmpty, old.count * new.count <= 60_000 else { return old.map(removed) + new.map(added) }
        let oldWords = old.map { words(of: $0.text) }, newWords = new.map { words(of: $0.text) }
        let columns = new.count + 1
        var best = [Double](repeating: 0, count: (old.count + 1) * columns)
        var alike = [Double](repeating: 0, count: old.count * new.count)
        for i in stride(from: old.count - 1, through: 0, by: -1) {
            for j in stride(from: new.count - 1, through: 0, by: -1) {
                let likeness = likeness(oldWords[i], newWords[j])
                alike[i * new.count + j] = likeness
                best[i * columns + j] = max(
                    best[(i + 1) * columns + j], best[i * columns + j + 1],
                    likeness >= 0.45 ? likeness + best[(i + 1) * columns + j + 1] : 0
                )
            }
        }
        var result: [(Sentence, startsParagraph: Bool)] = []
        var i = 0, j = 0
        while i < old.count, j < new.count {
            let likeness = alike[i * new.count + j], value = best[i * columns + j]
            if likeness >= 0.45, value == likeness + best[(i + 1) * columns + j + 1] {
                result.append((Sentence(
                    kind: .reworded, pieces: pieces(from: old[i].text, to: new[j].text),
                    isRenumbered: isRenumbered(old[i].text, new[j].text)
                ), new[j].startsParagraph))
                i += 1
                j += 1
            } else if value == best[(i + 1) * columns + j] {
                result.append(removed(old[i]))
                i += 1
            } else {
                result.append(added(new[j]))
                j += 1
            }
        }
        return result + old[i...].map(removed) + new[j...].map(added)
    }

    private static func words(of text: String) -> [String: Int] {
        var counts: [String: Int] = [:]
        for word in text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }) { counts[String(word), default: 0] += 1 }
        return counts
    }

    private static func likeness(_ a: [String: Int], _ b: [String: Int]) -> Double {
        let total = a.values.reduce(0, +) + b.values.reduce(0, +)
        guard total > 0 else { return 0 }
        return 2 * Double(a.reduce(0) { $0 + min($1.value, b[$1.key] ?? 0) }) / Double(total)
    }

    /// Word by word. A word or two left standing between changes is taken
    /// into them: "ten days" for "one month" reads better than a patchwork.
    static func pieces(from old: String, to new: String) -> [Piece] {
        let a = tokens(of: old), b = tokens(of: new)
        var runs: [(kind: Piece.Kind, old: String, new: String)] = []
        func add(_ kind: Piece.Kind, _ oldText: String, _ newText: String) {
            guard !(oldText.isEmpty && newText.isEmpty) else { return }
            if let last = runs.last, (last.kind == .same) == (kind == .same) {
                runs[runs.count - 1].old += oldText
                runs[runs.count - 1].new += newText
            } else {
                runs.append((kind, oldText, newText))
            }
        }
        var i = 0, j = 0
        for (x, y) in matches(a.map { key($0) }, b.map { key($0) }) + [(a.count, b.count)] {
            add(.added, a[i..<x].joined(), b[j..<y].joined())
            if x < a.count { add(.same, a[x], b[y]) }
            (i, j) = (x + 1, y + 1)
        }
        var merged: [(kind: Piece.Kind, old: String, new: String)] = []
        for (index, run) in runs.enumerated() {
            let isBetween = index > 0 && index < runs.count - 1
            let bare = run.new.filter { $0.isLetter || $0.isNumber }
            let kind: Piece.Kind = run.kind == .same && isBetween && bare.count < 3 ? .added : run.kind
            if let last = merged.last, (last.kind == .same) == (kind == .same) {
                merged[merged.count - 1].old += run.old
                merged[merged.count - 1].new += run.new
            } else {
                merged.append((kind, run.old, run.new))
            }
        }
        return merged.flatMap { run -> [Piece] in
            if run.kind == .same { return [Piece(kind: .same, text: run.new)] }
            return [Piece(kind: .removed, text: run.old), Piece(kind: .added, text: run.new)].filter { !$0.text.isEmpty }
        }
    }

    /// Words with the space after them, and marks by themselves.
    private static func tokens(of text: String) -> [String] {
        var tokens: [String] = []
        for character in text {
            let isWord = character.isLetter || character.isNumber
            if let last = tokens.last?.last {
                let goesOn = character.isWhitespace || isWord && (last.isLetter || last.isNumber)
                    && !(character.unicodeScalars.first!.value > 0x2E80)
                if goesOn {
                    tokens[tokens.count - 1].append(character)
                    continue
                }
            }
            tokens.append(String(character))
        }
        return tokens
    }
}
