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
    /// Per-chunk term frequencies and length, in corpus order.
    private struct Entry: Sendable {
        let id: UUID
        let termFrequencies: [String: Int]
        let length: Int
    }

    private let entries: [Entry]
    /// term -> how many chunks contain it, for IDF.
    private let documentFrequencies: [String: Int]
    private let averageLength: Double

    /// Standard BM25 constants: `k1` controls term-frequency saturation, `b`
    /// how much long chunks are penalised.
    private static let k1 = 1.2
    private static let b = 0.75

    var isEmpty: Bool { entries.isEmpty }
    var count: Int { entries.count }

    init(documents: [(id: UUID, text: String)]) {
        var entries: [Entry] = []
        var documentFrequencies: [String: Int] = [:]
        var totalLength = 0

        for document in documents {
            let tokens = Self.tokenize(document.text)
            var frequencies: [String: Int] = [:]
            for token in tokens { frequencies[token, default: 0] += 1 }
            for term in frequencies.keys { documentFrequencies[term, default: 0] += 1 }
            totalLength += tokens.count
            entries.append(Entry(id: document.id, termFrequencies: frequencies, length: tokens.count))
        }

        self.entries = entries
        self.documentFrequencies = documentFrequencies
        self.averageLength = entries.isEmpty ? 0 : Double(totalLength) / Double(entries.count)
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
    static func tokenize(_ text: String) -> [String] {
        var tokens: [String] = []
        for word in text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
            guard word.contains(where: isUnspacedScript) else {
                // Accents folded here only: kana voicing marks count as
                // diacritics too, and folding them would make が match か.
                let folded = word.folding(options: .diacriticInsensitive, locale: nil)
                if folded.count > 1 { tokens.append(folded) }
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
        return tokens
    }

    /// How much of `query` is found in `text`: the share of its telling words
    /// (four letters and up, compared by how they start, so "проекта" finds
    /// "проект") that are there too. 0 unless at least two are, since one
    /// shared word says little.
    static func overlap(of query: String, with text: String) -> Double {
        // "What was that about …" is in half of all chats: words like these
        // alone used to bring back whichever used them too.
        let wanted = tellingWords(in: query, besides: commonWords)
        guard wanted.count > 1 else { return 0 }
        let present = tellingWords(in: text)
        let starts = Set(present.map { $0.prefix(4) })
        // "къщата" finds "къща": a four-letter word matches a longer one.
        let found = wanted.filter {
            present.contains($0) || ($0.count == 4 && starts.contains($0.prefix(4)))
                || ($0.count > 4 && present.contains(String($0.prefix(4))))
        }.count
        return found > 1 ? Double(found) / Double(wanted.count) : 0
    }

    private static func tellingWords(in text: String, besides ignored: Set<String> = []) -> Set<String> {
        Set(tokenize(text).compactMap { token in
            if ignored.contains(token) { return nil }
            // Pairs of characters stand in for words in these scripts.
            if token.contains(where: isUnspacedScript) { return token.count > 1 ? token : nil }
            return token.count < 4 ? nil : String(token.prefix(5))
        })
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
        "my", "me", "we", "our", "its", "if", "then", "than", "so", "please", "tell",
        "какво", "какъв", "каква", "какви", "кой", "коя", "кое", "кои", "кога", "къде", "как", "защо", "колко",
        "на", "за", "от", "до", "по", "със", "във", "при", "и", "или", "но", "че", "да", "не", "ли", "се", "си",
        "съм", "са", "сме", "сте", "е", "беше", "има", "ми", "ти", "му", "ни", "ви", "им", "той", "тя", "то", "те",
        "този", "тази", "това", "тези", "ако", "ще", "моля", "кажи",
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

    /// Whether two words look like forms of one: "договора" and "договорът",
    /// "къща" and "къщата", "Rechnung" and "Rechnungen".
    static func areForms(_ a: String, _ b: String) -> Bool {
        let shorter = min(a.count, b.count)
        guard shorter >= 4, abs(a.count - b.count) <= 4,
              a.allSatisfy(\.isLetter), b.allSatisfy(\.isLetter) else { return false }
        return a.commonPrefix(with: b).count >= max(4, shorter - 2)
    }

    /// `term` and, when `anyForm`, the corpus's other forms of it.
    private func forms(of term: String, anyForm: Bool) -> [(term: String, weight: Double)] {
        guard anyForm, term.count >= 4 else { return [(term, 1)] }
        let start = term.prefix(4)
        return [(term, 1)] + documentFrequencies.keys
            .filter { $0 != term && $0.hasPrefix(start) && Self.areForms($0, term) }
            .map { ($0, Self.otherFormWeight) }
    }

    /// BM25 score per chunk for `query`, keyed by chunk id. Chunks that match
    /// nothing are omitted rather than scored zero.
    ///
    /// `anyForm` also counts other forms of the words asked with. It's for
    /// languages the embeddings don't know, where nothing else would match
    /// "договорът" in a question to "договора" in a document.
    func scores(for query: String, anyForm: Bool = false) -> [UUID: Double] {
        guard !entries.isEmpty, averageLength > 0 else { return [:] }
        let terms = Self.searchTerms(in: query).map { forms(of: $0, anyForm: anyForm) }
        guard !terms.isEmpty else { return [:] }

        let totalDocuments = Double(entries.count)
        var results: [UUID: Double] = [:]

        for entry in entries {
            var score = 0.0
            for forms in terms {
                var best = 0.0
                for (term, weight) in forms {
                    guard let frequency = entry.termFrequencies[term] else { continue }
                    let containing = Double(documentFrequencies[term] ?? 0)
                    // Smoothed IDF; clamped at zero so a term in every chunk
                    // contributes nothing instead of going negative.
                    let idf = max(0, log((totalDocuments - containing + 0.5) / (containing + 0.5) + 1))
                    let tf = Double(frequency)
                    let norm = tf + Self.k1 * (1 - Self.b + Self.b * Double(entry.length) / averageLength)
                    best = max(best, weight * idf * (tf * (Self.k1 + 1)) / norm)
                }
                score += best
            }
            if score > 0 { results[entry.id] = score }
        }
        return results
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
}
