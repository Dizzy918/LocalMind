import Foundation

/// "What did Ana write last week?" and "How many emails did I get from the
/// bank in March?", asked of an exported mailbox. A search finds words, not
/// weeks, and brings four passages, which can't be counted. The emails a
/// question is about are looked up here.
nonisolated enum MailboxQuestions {
    /// What a question asks of the mailboxes among some texts, a line for
    /// each. `earlier` are the questions before it, for "And from Boris?"
    static func results(
        for question: String, after earlier: [String] = [], in texts: [String],
        today: Date = Date(), timeZone: TimeZone = .current, firstWeekday: Int = Calendar.current.firstWeekday
    ) -> [String] {
        let texts = texts.filter(hasMailbox)
        guard !texts.isEmpty, let asked = asked(question, after: earlier.suffix(4), today: today, timeZone: timeZone, firstWeekday: firstWeekday) else { return [] }
        return Array(texts.prefix(3).flatMap { results(for: asked, in: emails(in: $0)) }.prefix(6))
    }

    /// The documents with a mailbox that has something to say to a question.
    static func documents(with question: String, context: String? = nil, in chunks: [KnowledgeChunk], today: Date = Date()) -> [UUID] {
        let earlier = (context ?? "").components(separatedBy: "\n").filter { $0 != question }.suffix(4)
        guard asked(question, after: earlier, today: today, timeZone: .current, firstWeekday: Calendar.current.firstWeekday) != nil else { return [] }
        var order: [UUID] = []
        for chunk in chunks where hasMailbox(chunk.text) && !order.contains(chunk.documentID) { order.append(chunk.documentID) }
        return order.filter { id in
            let text = KnowledgeBaseStore.stitch(chunks.filter { $0.documentID == id }.map(\.text))
            return !results(for: question, after: Array(earlier), in: [text], today: today).isEmpty
        }
    }

    static func hasMailbox(_ text: String) -> Bool { text.contains(MailboxText.opening) }

    // MARK: - What's asked

    struct Asked {
        var terms: [TableQuestions.Term]
        var periods: [CalendarQuestions.Period]
        /// "Which emails …", where "What did Ana say?" may be about a talk.
        var namesEmails: Bool
        var isForLatest: Bool
    }

    /// `isOfTalk` for a chat, where "What did we talk about?" asks as well.
    static func asked(
        _ question: String, after earlier: ArraySlice<String>, today: Date, timeZone: TimeZone, firstWeekday: Int, isOfTalk: Bool = false
    ) -> Asked? {
        // "Write an email to Ana" asks for a new one.
        guard question.count <= 300, !matches(asksForNew, question) else { return nil }
        let namesEmails = matches(nouns, question) || (isOfTalk && matches(talks, question))
        let isAbout = namesEmails || matches(verbs, question)
        let isQuestion = question.contains("?") || matches(askings, question)
        let asked = Asked(
            terms: TableQuestions.terms(of: question).filter { !common.contains($0.stem) },
            periods: CalendarQuestions.periods(in: question, today: today, timeZone: timeZone, firstWeekday: firstWeekday, looksBack: true),
            namesEmails: namesEmails, isForLatest: matches(latest, question)
        )
        if isAbout, isQuestion { return asked }
        // "And from Boris?"
        guard question.split(whereSeparator: \.isWhitespace).count <= 6, isQuestion, let previous = earlier.last,
              var before = self.asked(previous, after: earlier.dropLast(), today: today, timeZone: timeZone, firstWeekday: firstWeekday, isOfTalk: isOfTalk),
              !asked.terms.isEmpty || !asked.periods.isEmpty else { return nil }
        if !asked.terms.isEmpty { before.terms = asked.terms }
        if !asked.periods.isEmpty { before.periods = asked.periods }
        // It may be about something else by now, so it has to name someone.
        if !asked.terms.isEmpty { before.namesEmails = false }
        return before
    }

    private static func results(for asked: Asked, in emails: [Email]) -> [String] {
        guard !emails.isEmpty else { return [] }
        let senders = emails.map { names(in: $0.from) }
        let receivers = emails.map { names(in: $0.to) }
        let named = asked.terms.filter { term in (senders + receivers).contains { has($0, term) } }
        guard asked.namesEmails || !named.isEmpty else { return [] }

        /// Those with the most of the names: "Ana Petrova" isn't every Ana.
        func having(_ words: [Set<String>]) -> (names: String, places: [Int]) {
            let counts = words.map { words in named.filter { has(words, $0) }.count }
            guard let most = counts.max(), most > 0 else { return ("", []) }
            let places = counts.indices.filter { counts[$0] == most }
            let said = named.filter { term in places.contains { has(words[$0], term) } }.map(\.written)
            return (said.joined(separator: most > 1 ? " " : " or "), places)
        }
        var groups: [(about: String, places: [Int])] = []
        if named.isEmpty {
            groups = [("", Array(emails.indices))]
        } else {
            for (word, found) in [("from", having(senders)), ("to", having(receivers))] where !found.places.isEmpty {
                groups.append((" \(word) \(found.names)", found.places))
            }
        }

        // What they're about. A word in most of them, or in none, tells nothing.
        let topics = asked.terms.filter { term in !named.contains { $0.stem == term.stem } }
        let texts = topics.isEmpty ? [] : emails.map { stems($0.subject + " " + $0.body) }
        let telling = topics.filter { term in
            let count = texts.filter { $0.contains(term.stem) }.count
            return count > 0 && (emails.count < 5 || count * 5 < emails.count * 2)
        }
        guard !named.isEmpty || !asked.periods.isEmpty || !telling.isEmpty || asked.isForLatest else { return [] }

        var lines: [String] = []
        for group in groups {
            var places = group.places
            var about = group.about
            let onTopic = places.filter { place in telling.allSatisfy { texts[place].contains($0.stem) } }
            if !telling.isEmpty {
                if !onTopic.isEmpty {
                    places = onTopic
                    about += " with the word\(telling.count == 1 ? "" : "s") " + telling.map { "“\($0.written)”" }.joined(separator: " and ")
                } else if named.isEmpty, asked.periods.isEmpty {
                    continue
                }
            }
            for period in asked.periods.isEmpty ? [nil] : asked.periods.map(Optional.some) {
                let found = places.filter { place in
                    guard let period else { return true }
                    return emails[place].day.map { $0 >= period.first && $0 <= period.last } ?? false
                }
                let when = period.map { " " + $0.name } ?? ""
                lines.append(said(found.map { emails[$0] }, about: about + when, isForLatest: asked.isForLatest))
            }
        }
        return lines
    }

    private static func said(_ found: [Email], about: String, isForLatest: Bool) -> String {
        guard !found.isEmpty else { return "No emails\(about)" }
        // One without a date is last.
        let newest = found.enumerated().sorted { ($0.element.day?.number ?? .min, $0.offset) > ($1.element.day?.number ?? .min, $1.offset) }.map(\.element)
        let withText = isForLatest ? 1 : newest.count <= 3 ? newest.count : 0
        let list = newest.prefix(isForLatest ? 5 : 20).enumerated().map { index, email in
            var said = "“\(email.subject.isEmpty ? "no subject" : email.subject)” from \(email.sender)"
            if let day = email.day { said += " on \(day.said)" }
            if index < withText, !email.body.isEmpty {
                let words = email.body.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                said += ", which says: " + words.prefix(500) + (words.count > 500 ? "…" : "")
            }
            return said
        }
        let rest = newest.count - list.count
        return "\(newest.count) email\(newest.count == 1 ? "" : "s")\(about)\(newest.count > 1 ? ", newest first" : ""): "
            + list.joined(separator: "; ") + (rest > 0 ? "; and \(rest) more" : "")
    }

    // MARK: - Emails

    struct Email {
        var from = ""
        var to = ""
        var subject = ""
        var day: Day?
        var body = ""

        /// "Ana Petrova", or the address where there's no name.
        var sender: String {
            let name = from.prefix { $0 != "<" }.trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
            return name.isEmpty ? from.trimmingCharacters(in: CharacterSet(charactersIn: " <>")) : name
        }
    }

    /// The emails as `MailboxText` wrote them, read back.
    static func emails(in text: String) -> [Email] {
        var result: [Email] = []
        var isInMailbox = false
        var isHeading = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("── "), line.hasSuffix(" ──") {
                // Another file of a zip archive ends it.
                isInMailbox = line.hasPrefix("── Email ") && line.dropFirst(9).first?.isNumber == true
                isHeading = isInMailbox
                if isInMailbox, !line.hasSuffix(", continued ──") || result.isEmpty { result.append(Email()) }
                continue
            }
            guard isInMailbox else { continue }
            let last = result.count - 1
            if isHeading {
                if line.hasPrefix("From: ") { result[last].from = String(line.dropFirst(6)); continue }
                if line.hasPrefix("To: ") || line.hasPrefix("Cc: ") { result[last].to += " " + line.dropFirst(4); continue }
                if line.hasPrefix("Subject: ") { result[last].subject = String(line.dropFirst(9)); continue }
                if line.hasPrefix("Date: ") { result[last].day = day(line); continue }
                if line.hasPrefix("Attachments") { continue }
                isHeading = false
            }
            result[last].body += line + "\n"
        }
        return result
    }

    /// "Date: Mon, 2 Mar 2026 10:15:00 +0200", as the sender's clock had it.
    private static func day(_ line: Substring) -> Day? {
        let parts = line.split { $0 == " " || $0 == "," || $0 == "-" }
        guard let place = parts.indices.first(where: { index in
            index + 2 < parts.count && Int(parts[index]).map { (1...31).contains($0) } == true
        }), let day = Int(parts[place]), let year = Int(parts[place + 2]), (1970...2200).contains(year),
              let month = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
                .firstIndex(of: String(parts[place + 1].lowercased().prefix(3))) else { return nil }
        return Day(year, month + 1, day)
    }

    static func stems(_ text: String) -> Set<String> { Set(TableQuestions.terms(of: text).map(\.stem)) }

    /// The words of a name, and how they're in Latin letters: "Ана" writes
    /// as Ana from most addresses.
    static func names(in text: String) -> Set<String> {
        let words = stems(text)
        return words.union(words.map(TableQuestions.inLatin))
    }

    static func has(_ names: Set<String>, _ term: TableQuestions.Term) -> Bool {
        names.contains(term.stem) || names.contains(TableQuestions.inLatin(term.stem))
    }

    // MARK: - Words

    private static func matches(_ pattern: String, _ text: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static let nouns = #"\b(?:e-?mails?|mails?|mailbox|inbox|messages?|имейл\p{L}*|мейл\p{L}*|писм[оа]\p{L}*|поща\p{L}*|съобщени\p{L}*|nachricht\p{L}*|courriels?|mél|correos?|mensajes?|mensagen?s?|messagg[io]|posta|"#
        + #"bericht(?:en|je|jes)?|wiadomoś\p{L}*|maile?i?|письм\p{L}*|сообщени\p{L}*|почт\p{L}*|лист\p{L}{0,3}|повідомлен\p{L}*)\b"#

    private static let talks = #"\b(?:chat(?:s|ted|ting)?|talk(?:s|ed|ing)?|discuss(?:ed|ion)?|conversations?|чат\p{L}*|говори\p{L}*|обсъ\p{L}+|разговор\p{L}*|gesprochen|geredet|besprochen|gespräch\p{L}*|parlé|discuté|conversation|"#
        + #"habl\p{L}+|conversación|charla\p{L}*|parlato|discusso|conversazione|fal[ao]\p{L}*|conversa\p{L}*|gepraat|besproken|gesprek\p{L}*|rozmawia\p{L}*|rozmow\p{L}*|обсужда\p{L}*|переписк\p{L}*)\b"#

    private static let verbs = #"\b(?:wrote|written|write|say|said|sent|send|tell|told|repl(?:y|ied)|answer(?:ed)?|heard? from|пис\p{L}+|написа\p{L}*|каза\p{L}*|изпрат\p{L}*|отговори\p{L}*|schrieb\p{L}*|geschrieben|gesagt|geschickt|geantwortet|"#
        + #"écri\p{L}+|envoyé\p{L}*|répondu|escrib\p{L}+|escrito|dijo|envi[óa]\p{L}*|respond\p{L}+|scri\p{L}+|detto|mandato|risposto|escreve\p{L}*|disse|respondeu|schreef|geschreven|zei|stuurde|pisa\p{L}+|napisa\p{L}+|wysła\p{L}+|"#
        + #"сказа\p{L}*|прислал\p{L}*|ответил\p{L}*|надісла\p{L}*|відпові\p{L}*)\b"#

    private static let askings = #"^\W*(?:what|which|when|who|did|has|have|how|show|list|find|any|the last|last|latest|and|какв\p{L}+|ко[йяие]\p{L}*|кога|кол\p{L}+|покажи|намери|was|welche\p{L}*|wann|wer|wie|zeig|quel\p{L}*|quand|qui|combien|montre|qué|cu\p{L}+|muestra|che|quant\p{L}+|mostra\p{L}*|wat|welke|hoeveel|toon|co|ile|pokaż|что|как\p{L}+|сколько)\b"#

    private static let asksForNew = #"^\W*(?:(?:please|can you|could you|would you|will you|help me|i (?:need|want|have) to|let(?:'|’)?s|моля|bitte|kannst du|peux-tu|puedes|puoi|можеш ли|можешь)\s+(?:to\s+|да\s+)?)*"#
        + #"(?:write|draft|compose|reply|respond|answer|send|rewrite|translate|shorten|напиши|отговори|преведи|schreib\p{L}*|antwort\p{L}*|écris|rédige|réponds|escribe|responde|redacta|scrivi|rispondi|escreva|responda|schrijf|napisz|odpisz|ответь|напишите)\b"#

    private static let latest = #"\b(?:last|latest|newest|most recent|recently|последн\p{L}+|най-нов\p{L}+|letzte\p{L}?|neueste\p{L}?|derni(?:er|ère)s?|últim[oa]s?|ultim[oaie]|laatste|nieuwste|ostatni\p{L}*|останн\p{L}+)\b"#

    /// Words that say it's an email or when, not whose or what about.
    private static let common: Set<String> = Set(TableQuestions.terms(of: """
        email mail mailbox inbox message write writes wrote written say says said send sent tell told reply replied answer answered hear heard receive received got latest newest recent recently \
        subject talk talked talking chat chatted discuss discussed conversation anyone someone something anything mention mentions mentioned regarding week weekend monday tuesday wednesday thursday friday saturday sunday also she him her his they
        имейл имейли имейла имейлите мейл мейли писмо писма поща съобщение съобщения писа писал писала пише написа написал каза изпрати отговори какво какви кои кой кога колко последно последния последният последните миналата миналия седмица месец получих има ми за от на
        mail mails nachricht nachrichten schrieb geschrieben gesagt geschickt was wann wie viele habe ich hat mir von der die das den letzte letzten letzter woche monat bekommen über
        courriel courriels message messages écrit envoyé répondu quand combien dernier dernière semaine mois reçu que qui les des sur est quel quels qu ai
        correo correos mensaje mensajes escribió escrito dijo envió último última semana mes qué cuándo cuántos recibí los las sobre del por
        messaggio messaggi scritto detto mandato ultimo ultima settimana mese che cosa quando quante quanti ricevuto gli dal della
        mensagem mensagens escreveu disse enviou recebi quantos semana mês sobre
        bericht berichten schreef geschreven zei stuurde laatste week maand wat hoeveel kreeg heb van het
        wiadomość wiadomości pisał pisała napisał napisała wysłał ostatni ostatnia tydzień miesiąc ile dostałem
        письмо письма почта сообщение сообщения писал писала написал написала сказал прислал последнее последний неделе неделю месяц что сколько получил про мне
        """).map(\.stem))
}
