import Foundation

/// "What did we talk about last week?", "How many messages did Ana send in
/// March?" and "What did Boris last say?", asked of a chat from WhatsApp or
/// Telegram. What was said on a day has no word of "last week" in it, so none
/// of it was found.
nonisolated enum ChatLogQuestions {
    static func results(
        for question: String, after earlier: [String] = [], in texts: [String],
        today: Date = Date(), timeZone: TimeZone = .current, firstWeekday: Int = Calendar.current.firstWeekday
    ) -> [String] {
        let texts = texts.filter(hasChat)
        guard !texts.isEmpty, let asked = MailboxQuestions.asked(
            question, after: earlier.suffix(4), today: today, timeZone: timeZone, firstWeekday: firstWeekday, isOfTalk: true
        ) else { return [] }
        return Array(texts.prefix(3).flatMap { results(for: asked, in: ChatLogText.messages(in: $0)) }.prefix(3))
    }

    /// The documents with a chat that has something to say to a question.
    static func documents(with question: String, context: String? = nil, in chunks: [KnowledgeChunk], today: Date = Date()) -> [UUID] {
        let earlier = (context ?? "").components(separatedBy: "\n").filter { $0 != question }.suffix(4)
        guard MailboxQuestions.asked(
            question, after: earlier, today: today, timeZone: .current, firstWeekday: Calendar.current.firstWeekday, isOfTalk: true
        ) != nil else { return [] }
        var order: [UUID] = []
        for chunk in chunks where hasChat(chunk.text) && !order.contains(chunk.documentID) { order.append(chunk.documentID) }
        return order.filter { id in
            let text = KnowledgeBaseStore.stitch(chunks.filter { $0.documentID == id }.map(\.text))
            return !results(for: question, after: Array(earlier), in: [text], today: today).isEmpty
        }
    }

    static func hasChat(_ text: String) -> Bool { text.contains(ChatLogText.opening) }

    /// What a small model has room for beside its passages.
    private static let mostCharacters = 3_000

    private static func results(for asked: MailboxQuestions.Asked, in messages: [ChatLogText.Message]) -> [String] {
        guard !messages.isEmpty else { return [] }
        let names = Dictionary(uniqueKeysWithValues: Set(messages.map(\.sender)).map { ($0, MailboxQuestions.names(in: $0)) })
        let named = asked.terms.filter { term in names.values.contains { MailboxQuestions.has($0, term) } }
        guard asked.namesEmails || !named.isEmpty, !asked.periods.isEmpty || (asked.isForLatest && !named.isEmpty) else { return [] }
        let topics = asked.terms.filter { term in !named.contains { $0.stem == term.stem } }
        // "What did Ana say about the trip last week?"
        let ofThem = named.isEmpty ? messages : messages.filter { message in named.contains { term in names[message.sender].map { MailboxQuestions.has($0, term) } ?? false } }
        let who = named.isEmpty ? "" : " from " + named.map(\.written).joined(separator: " or ")

        guard !asked.periods.isEmpty else {
            return ["The last messages\(who): " + ofThem.suffix(5).map { said($0, withDay: true) }.joined(separator: " / ")]
        }
        return asked.periods.map { period in
            let found = ofThem.filter { message in message.day.map { $0 >= period.first && $0 <= period.last } ?? false }
            guard !found.isEmpty else { return "No messages\(who) \(period.name)" }
            var shown = found
            var about = ""
            let onTopic = topics.isEmpty ? [] : found.filter { message in
                let words = MailboxQuestions.stems(message.text)
                return topics.contains { words.contains($0.stem) }
            }
            if !onTopic.isEmpty {
                shown = onTopic
                about = ", \(onTopic.count) of them with " + topics.map { "“\($0.written)”" }.joined(separator: " or ")
            }
            // The longest say the most, where there isn't room for all.
            var room = mostCharacters
            let longest = shown.indices.sorted { (shown[$0].text.count, $1) > (shown[$1].text.count, $0) }
            let kept = Set(shown.reduce(0) { $0 + $1.text.count + 40 } <= room ? Array(shown.indices) : longest.filter { index in
                room -= min(shown[index].text.count, 400) + 40
                return room > 0
            })
            let isOneDay = period.first == period.last
            let lines = shown.indices.filter(kept.contains).map { said(shown[$0], withDay: !isOneDay) }
            return "\(found.count) message\(found.count == 1 ? "" : "s")\(who) \(period.name)\(about)"
                + (kept.count < shown.count ? ", the longest of them" : "") + ": " + lines.joined(separator: " / ")
        }
    }

    private static func said(_ message: ChatLogText.Message, withDay: Bool) -> String {
        let words = message.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return (withDay ? message.day.map { "\($0.said) " } ?? "" : "") + "\(message.time) \(message.sender): "
            + words.prefix(400) + (words.count > 400 ? "…" : "")
    }
}
