//
//  LexicalSearch.swift
//  LocalMind
//
//  Keyword scoring (BM25) and rank fusion for the knowledge base.
//
//  Pure vector search is good at paraphrase and bad at exact tokens: an error
//  code, a filename, a person's name, or an API symbol often has a weak
//  embedding signal but is unmistakable as a literal match. Blending a keyword
//  ranking with the vector ranking recovers those cases without giving up
//  semantic matching — the standard hybrid-retrieval trade.
//
//  Everything here is pure and synchronous so retrieval behaviour is testable
//  without embeddings, which aren't guaranteed to exist on a given machine.
//

import Foundation

/// BM25 over a fixed corpus of chunks, built once and reused across queries.
nonisolated struct LexicalIndex: Sendable {
    /// A chunk a word is in, by its place in `ids`, and how often.
    private struct Posting: Sendable {
        let document: Int
        let frequency: Int
    }

    private let ids: [UUID]
    /// How many words each chunk has, in the order of `ids`.
    private let lengths: [Int]
    /// Each word and the chunks it's in. Going through every chunk for every
    /// question instead took longer the more documents there were.
    private let postings: [String: [Posting]]
    /// The words that may have other forms, by the four letters they start
    /// with. Looking for those among all the words made a question to a
    /// large knowledge base wait.
    private let wordsByStart: [String: [String]]
    private let averageLength: Double

    /// Standard BM25 constants: `k1` controls term-frequency saturation, `b`
    /// how much long chunks are penalised.
    private static let k1 = 1.2
    private static let b = 0.75

    var isEmpty: Bool { ids.isEmpty }
    var count: Int { ids.count }

    init(documents: [(id: UUID, text: String)]) {
        var lengths: [Int] = []
        var postings: [String: [Posting]] = [:]
        for (place, document) in documents.enumerated() {
            let tokens = Self.tokenize(document.text)
            var frequencies: [String: Int] = [:]
            for token in tokens { frequencies[token, default: 0] += 1 }
            for (term, frequency) in frequencies {
                postings[term, default: []].append(Posting(document: place, frequency: frequency))
            }
            lengths.append(tokens.count)
        }

        self.ids = documents.map(\.id)
        self.lengths = lengths
        self.postings = postings
        self.wordsByStart = Dictionary(grouping: postings.keys.filter(Self.canHaveForms)) { String($0.prefix(4)) }
        self.averageLength = lengths.isEmpty ? 0 : Double(lengths.reduce(0, +)) / Double(lengths.count)
    }

    /// Lowercased, accent-folded alphanumeric tokens. Deliberately simple: no
    /// stemming, so an exact identifier stays exactly itself, which is the
    /// point of having a lexical leg at all.
    ///
    /// Chinese and Japanese aren't written with spaces, so a whole sentence
    /// used to be one "word" and nothing in it could match. Runs of those
    /// characters become overlapping pairs instead (the usual bigram
    /// approach), so "東京" finds "東京タワー". Thai, Lao, Khmer and Burmese
    /// have no spaces between words either, and Korean attaches particles
    /// to its words, so "서울" has to find "서울에서" ("in Seoul") the same way.
    ///
    /// Arabic writes "the" as part of the word, at its start where nothing
    /// else looks past it: "عقد" (contract) didn't find "العقد".
    ///
    /// A name from code counts as its words too: "parseCalendarFeed" was one
    /// word, which asking about the calendar feed didn't find.
    static func tokenize(_ text: String) -> [String] {
        var tokens: [String] = []
        // Words of plain Latin letters, most of most documents, are told by
        // their bytes. Asking of every character whether it's a letter, and
        // of every word whether it has accents, made the first question to a
        // large knowledge base wait for seconds.
        for piece in text.utf8.split(whereSeparator: { $0 < 0x80 && !isPlainLetterOrDigit($0) }) {
            let piece = Substring(piece)
            if piece.utf8.allSatisfy({ $0 < 0x80 }) {
                if piece.utf8.count > 1 { tokens.append(piece.lowercased()) }
                tokens += words(inCodeName: piece)
            } else {
                addTokens(ofAccented: piece, to: &tokens)
            }
        }
        return tokens
    }

    private static func isPlainLetterOrDigit(_ byte: UInt8) -> Bool {
        switch byte {
        case 48...57, 65...90, 97...122: return true
        default: return false
        }
    }

    /// The tokens of text that isn't all plain Latin letters.
    private static func addTokens(ofAccented text: Substring, to tokens: inout [String]) {
        for written in text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
            let word = written.lowercased()
            guard word.contains(where: isUnspacedScript) else {
                // Accents folded here only: kana voicing marks count as
                // diacritics too, and folding them would make が match か.
                let folded = word.folding(options: .diacriticInsensitive, locale: nil)
                if folded.count > 1 { tokens.append(withoutArabicArticle(folded)) }
                tokens += words(inCodeName: written)
                continue
            }
            var run: [Character] = []
            var other = ""
            func flushRun() {
                if run.count == 1 {
                    tokens.append(String(run))
                } else if run.count > 1 {
                    for i in 0..<(run.count - 1) { tokens.append(String(run[i...i + 1])) }
                }
                run.removeAll()
            }
            func flushOther() {
                if other.count > 1 { tokens.append(other) }
                other = ""
            }
            for character in word {
                if isUnspacedScript(character) {
                    flushOther()
                    run.append(character)
                } else {
                    flushRun()
                    other.append(character)
                }
            }
            flushRun()
            flushOther()
        }
    }

    /// The words of a name like "parseCalendarFeed" or "HTTPServer", in
    /// lowercase; none for anything else. "iPhone", "PDFs" and "mRNA" are left
    /// whole, being words of their own.
    private static func words(inCodeName name: Substring) -> [String] {
        // Nearly every word stops here.
        guard name.utf8.dropFirst(2).contains(where: { (65...90).contains($0) }),
              name.contains(where: \.isLowercase) else { return [] }
        let characters = Array(name)
        var starts = [0]
        for i in 1..<characters.count where characters[i].isUppercase {
            // At "C" in "parseCalendar", and at "S" in "HTTPServer".
            if !characters[i - 1].isUppercase || (i + 3 < characters.count && characters[i + 1...i + 3].allSatisfy(\.isLowercase)) {
                starts.append(i)
            }
        }
        guard starts.count > 1, starts[1] > 2 else { return [] }
        return zip(starts, starts.dropFirst() + [characters.count]).compactMap { start, end in
            end - start > 1 ? String(characters[start..<end]).lowercased() : nil
        }
    }

    /// `word` without the Arabic "the" it starts with, alone or after "and",
    /// "so", "with", "like" or "for". Other words are left as they are.
    private static func withoutArabicArticle(_ word: String) -> String {
        guard let first = word.unicodeScalars.first, (0x0621...0x064A).contains(first.value) else { return word }
        for article in ["وال", "فال", "بال", "كال", "ال", "لل"] where word.hasPrefix(article) {
            return word.count - article.count >= 3 ? String(word.dropFirst(article.count)) : word
        }
        return word
    }

    /// Scripts whose words can't be found by splitting at spaces.
    private static func isUnspacedScript(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first?.value else { return false }
        switch scalar {
        case 0x0E00...0x0EFF,   // Thai, Lao
             0x1000...0x109F,   // Myanmar
             0x1100...0x11FF,   // Hangul Jamo
             0x1780...0x17FF,   // Khmer
             0x3130...0x318F,   // Hangul Compatibility Jamo
             0xAC00...0xD7AF,   // Hangul syllables
             0x3040...0x30FF,   // Hiragana, Katakana
             0x3400...0x4DBF,   // CJK Extension A
             0x4E00...0x9FFF,   // CJK Unified Ideographs
             0xF900...0xFAFF,   // CJK Compatibility Ideographs
             0x20000...0x2FFFF: // CJK Extensions B and later
            return true
        default:
            return false
        }
    }

    /// The words of `query` worth looking for. "What about it?" after a
    /// longer question brought up whatever passage also said "what about",
    /// ahead of the one with the product's name in it. A question made of
    /// nothing else is still searched as it is.
    static func searchTerms(in query: String) -> Set<String> {
        let all = Set(tokenize(query))
        let telling = all.subtracting(commonWords)
        return telling.isEmpty ? all : telling
    }

    /// Words questions are built from, in English, Bulgarian and some of
    /// the languages beside them. Words that can be the subject too ("may",
    /// "will", "it" for IT), in English or another, aren't here.
    private static let commonWords = Set([
        "an", "the", "and", "or", "but", "of", "to", "in", "on", "at", "by", "for", "from", "with", "about", "as",
        "is", "are", "was", "were", "be", "been", "am", "do", "does", "did", "has", "have", "had",
        "can", "could", "should", "would", "what", "which", "who", "whom", "whose", "when", "where", "why", "how",
        "this", "that", "these", "those", "there", "here", "you", "your", "he", "she", "they", "them", "their",
        "my", "me", "we", "our", "its", "if", "then", "than", "so", "please", "tell", "thanks", "thank", "hello", "okay",
        "now", "again", "just", "also", "any", "some", "very", "want", "need", "know", "let",
        "какво", "какъв", "каква", "какви", "кой", "коя", "кое", "кои", "кога", "къде", "как", "защо", "колко",
        "на", "за", "от", "до", "по", "със", "във", "при", "и", "или", "но", "че", "да", "не", "ли", "се", "си",
        "съм", "са", "сме", "сте", "е", "беше", "има", "ми", "ти", "му", "ни", "ви", "им", "той", "тя", "то", "те",
        "този", "тази", "това", "тези", "ако", "ще", "моля", "кажи", "благодаря", "здравей",
        "сега", "пак", "отново", "много", "имам", "имаш",
        "който", "която", "което", "които", "може", "можеш", "трябва", "искам", "нещо", "беше", "бяха", "така", "също",
        "само", "още", "тук", "там", "когато", "защото", "между", "около", "през", "след", "преди", "разкажи",
        "что", "какой", "какая", "какое", "какие", "когда", "где", "почему", "сколько", "это", "этот", "эта", "эти",
        "для", "или", "можно", "нужно", "есть", "был", "была", "было", "были", "чтобы", "если",
        "wann", "warum", "welche", "welcher", "welches", "wieviel", "nicht", "eine", "einen", "einer", "einem", "haben",
        "kann", "sind", "wird", "dass", "oder", "aber", "diese", "dieser", "dieses", "und", "der", "das", "ist",
        "quel", "quelle", "quels", "quelles", "pourquoi", "combien", "dans", "avec", "cette", "sont", "des", "une",
        "cuando", "donde", "cual", "cuanto", "cuantos", "porque", "para", "este", "esto", "sobre", "tiene", "una",
        "quando", "quale", "quali", "quanto", "perche", "questo", "questa", "sono", "della", "delle"
    ].map { $0.folding(options: .diacriticInsensitive, locale: nil) }) // as the tokens are: "той" is "тои"

    /// The ids in `scores` best first, without those that come nowhere near
    /// the best. Fusing goes by rank alone, so a passage sharing one
    /// everyday word counted for nearly as much as the one with them all.
    static func ranking(of scores: [UUID: Double]) -> [UUID] {
        let floor = (scores.values.max() ?? 0) * 0.15
        return scores
            .filter { $0.value >= floor }
            // Equal scores by id: a dictionary's order changes from run to
            // run, and with it which passages a question brought up.
            .sorted { $0.value == $1.value ? $0.key.uuidString < $1.key.uuidString : $0.value > $1.value }
            .map(\.key)
    }

    /// What another form of a word counts for, next to the word itself.
    private static let otherFormWeight = 0.5

    private static func canHaveForms(_ word: String) -> Bool {
        word.count >= 4 && word.allSatisfy(\.isLetter)
    }

    /// Whether two words look like forms of one: "договора" and "договорът",
    /// "къща" and "къщата", "Rechnung" and "Rechnungen".
    static func areForms(_ a: String, _ b: String) -> Bool {
        guard canHaveForms(a), canHaveForms(b), abs(a.count - b.count) <= 4 else { return false }
        return a.commonPrefix(with: b).count >= max(4, min(a.count, b.count) - 2)
    }

    /// The corpus's other forms of `term`.
    private func otherForms(of term: String) -> [String] {
        guard Self.canHaveForms(term) else { return [] }
        return (wordsByStart[String(term.prefix(4))] ?? []).filter { $0 != term && Self.areForms($0, term) }
    }

    /// How often each chunk has `term`, by its place in `ids`. Other forms of
    /// it count too, for less: "договорът" in a question finds "договора" in
    /// a document, and "invoices" finds "invoice". They make up one word with
    /// it: weighed by itself, a form used once in the whole corpus counted
    /// as if the word were a rare one.
    private func frequencies(of term: String) -> [Int: Double] {
        var frequencies: [Int: Double] = [:]
        for posting in postings[term] ?? [] { frequencies[posting.document] = Double(posting.frequency) }
        for form in otherForms(of: term) {
            for posting in postings[form] ?? [] {
                frequencies[posting.document, default: 0] += Self.otherFormWeight * Double(posting.frequency)
            }
        }
        return frequencies
    }

    /// What finding a word says about a chunk, from how many have it.
    /// Smoothed so that one in every chunk counts for next to nothing instead
    /// of going negative.
    private func rarity(foundIn containing: Int) -> Double {
        log((Double(ids.count - containing) + 0.5) / (Double(containing) + 0.5) + 1)
    }

    /// BM25's measure of a word found `frequency` times in `document`.
    private func weight(_ frequency: Double, in document: Int) -> Double {
        let length = Double(lengths[document]) / averageLength
        return frequency * (Self.k1 + 1) / (frequency + Self.k1 * (1 - Self.b + Self.b * length))
    }

    /// BM25 score per chunk for `query`, keyed by chunk id. Chunks that match
    /// nothing are omitted rather than scored zero.
    func scores(for query: String) -> [UUID: Double] {
        guard averageLength > 0 else { return [:] }
        var scores: [Int: Double] = [:]
        // In a set order, or adding the same numbers up differently would
        // now and then swap two passages that score alike.
        for term in Self.searchTerms(in: query).sorted() {
            let found = frequencies(of: term)
            let rarity = rarity(foundIn: found.count)
            for (document, frequency) in found { scores[document, default: 0] += rarity * weight(frequency, in: document) }
        }
        return Dictionary(scores.map { (ids[$0.key], $0.value) }, uniquingKeysWith: max)
    }

    /// The same scores, for only those chunks that are about what `query`
    /// is: the ones with near half of its words, a rare word counting for
    /// more than an everyday one. For what should stay out unless it fits.
    func closeMatches(for query: String) -> [UUID: Double] {
        let terms = Set(Self.tokenize(query)).subtracting(Self.commonWords).sorted()
        guard averageLength > 0, !terms.isEmpty else { return [:] }
        var total = 0.0
        var scores: [Int: Double] = [:], shares: [Int: Double] = [:]
        var wordCounts: [Int: Int] = [:]
        // One word found is only enough when hardly anything else has it.
        var hasRareWord = Set<Int>()
        for term in terms {
            let found = frequencies(of: term)
            // A word nothing has counts as one that's in a single chunk: with
            // few of them, it would outweigh the words that are found.
            let rarity = rarity(foundIn: max(1, found.count))
            total += rarity
            for (document, frequency) in found {
                scores[document, default: 0] += rarity * weight(frequency, in: document)
                shares[document, default: 0] += rarity
                wordCounts[document, default: 0] += 1
                if found.count <= max(2, ids.count / 50) { hasRareWord.insert(document) }
            }
        }
        // Pairs of characters stand in for words where there are no spaces,
        // and most pairs of a question aren't words.
        let pairs = terms.count { $0.contains(where: Self.isUnspacedScript) }
        let needed = total * (pairs * 2 > terms.count ? 0.25 : 0.45)
        return Dictionary(scores.compactMap { document, score in
            guard shares[document, default: 0] >= needed,
                  wordCounts[document, default: 0] > 1 || hasRareWord.contains(document) else { return nil }
            return (ids[document], score)
        }, uniquingKeysWith: max)
    }
}

/// Reciprocal-rank fusion of several rankings.
///
/// Fusing on *rank* rather than score is deliberate: cosine similarity lives in
/// [-1, 1] while BM25 is unbounded and corpus-dependent, so any attempt to
/// average them directly needs normalisation constants that quietly go wrong on
/// a different corpus. RRF only asks each ranking what it put first.
nonisolated enum RankFusion {
    /// Standard RRF damping constant — large enough that the top few ranks
    /// don't overwhelm agreement further down.
    static let defaultK = 60.0

    /// Fused score per id: the sum of `1 / (k + rank)` across every ranking
    /// the id appears in, so items both rankings like beat items only one does.
    static func reciprocalRank(_ rankings: [[UUID]], k: Double = defaultK) -> [UUID: Double] {
        var fused: [UUID: Double] = [:]
        for ranking in rankings {
            for (index, id) in ranking.enumerated() {
                fused[id, default: 0] += 1 / (k + Double(index + 1))
            }
        }
        return fused
    }

    /// How much the best match by meaning adds next to the best by words.
    private static let meaningWeight = 0.15

    /// Scores by words, with a nudge from a ranking by meaning that is much
    /// less sure of itself, as Apple's on-device one is. Asked the 1,190
    /// questions of XQuAD, it put the right passage first for a third of
    /// them, and words for nineteen in twenty; ranked as equals, the two
    /// together did far worse than the words alone. It decides between
    /// passages the words can't, and finds what they don't.
    static func wordsFirst(_ words: [UUID: Double], meaning: [(id: UUID, score: Double)]) -> [UUID: Double] {
        let best = words.values.max() ?? 1
        var fused = words.mapValues { $0 / best }
        let nearest = meaning.prefix(40)
        guard let highest = nearest.first?.score, let lowest = nearest.last?.score else { return fused }
        for (id, score) in nearest {
            let closeness = highest > lowest ? (score - lowest) / (highest - lowest) : 1
            fused[id, default: 0] += meaningWeight * closeness
        }
        return fused
    }
}
