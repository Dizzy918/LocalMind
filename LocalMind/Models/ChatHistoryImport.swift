//
//  ChatHistoryImport.swift
//  LocalMind
//
//  Chats from ChatGPT and Claude, read from the file each sends when asked
//  for a copy of your data (conversations.json). Neither format is written
//  down by its maker, so everything is optional here: what isn't understood
//  is left out, and never costs the rest of the chat.
//

import Foundation

nonisolated enum ChatHistoryImport {

    /// The chats in the file, and how many entries couldn't be read. nil
    /// when it isn't an export of either service.
    static func chats(in data: Data) -> (chats: [Conversation], unreadable: Int)? {
        guard let json = try? JSONSerialization.jsonObject(with: data) else { return nil }
        let entries: [Any]
        if let list = json as? [Any] {
            entries = list
        } else if let one = json as? [String: Any] {
            entries = one["conversations"] as? [Any] ?? [one]
        } else {
            return nil
        }

        let clock = ISO8601DateFormatter()
        var chats: [Conversation] = []
        var known = 0
        for case let entry as [String: Any] in entries {
            if let mapping = entry["mapping"] as? [String: Any] {
                known += 1
                if let chat = chatGPT(entry, mapping: mapping) { chats.append(chat) }
            } else if let messages = entry["chat_messages"] as? [Any] {
                known += 1
                if let chat = claude(entry, messages: messages, clock: clock) { chats.append(chat) }
            }
        }
        guard known > 0 else { return nil }
        return (chats, entries.count - known)
    }

    /// Whether a file in an export's folder or zip holds chats. ChatGPT
    /// splits a long history: conversations-000.json, conversations-001.json.
    static func holdsChats(fileName: String) -> Bool {
        let name = fileName.lowercased()
        return name.hasPrefix("conversations") && name.hasSuffix(".json")
    }

    /// Every chat in what was picked: files, folders (Safari unpacks a
    /// download into one) or zips, from either service or LocalMind itself.
    /// `failure` says why when nothing could be read.
    static func read(_ picked: [URL]) -> (chats: [Conversation], unreadable: Int, failure: String?) {
        var files: [Data] = []
        var failure: String?
        for url in picked {
            let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isFolder {
                let inside = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil)?
                    .compactMap { $0 as? URL }.filter { holdsChats(fileName: $0.lastPathComponent) } ?? []
                files += inside.compactMap { try? Data(contentsOf: $0) }
            } else if url.pathExtension.lowercased() == "zip" {
                files += DocumentImporter.zippedFiles(in: url, named: holdsChats(fileName:))
            } else {
                do {
                    files.append(try Data(contentsOf: url))
                } catch {
                    // Said nothing before, as if the import hadn't been asked for.
                    failure = "Couldn't open the file: \(error.localizedDescription)"
                }
            }
        }

        var chats: [Conversation] = []
        var unreadable = 0
        for data in files {
            if let ours = ExportedList<Conversation>(data), !ours.items.isEmpty || self.chats(in: data) == nil {
                chats += ours.items
                unreadable += ours.unreadable
            } else if let theirs = self.chats(in: data) {
                chats += theirs.chats
                unreadable += theirs.unreadable
            } else {
                failure = failure ?? "Couldn't find any chats in that. Pick a file LocalMind exported, or the zip ChatGPT or Claude sent you."
            }
        }
        if files.isEmpty {
            failure = failure ?? "There's no conversations.json in that, where ChatGPT and Claude keep your chats."
        }
        return (chats, unreadable, chats.isEmpty ? failure : nil)
    }

    // MARK: ChatGPT

    /// Its messages are a tree, one branch for each edit and new answer. The
    /// branch on screen runs from `current_node` up through the parents.
    private static func chatGPT(_ entry: [String: Any], mapping: [String: Any]) -> Conversation? {
        var branch: [[String: Any]] = []
        var next = (entry["current_node"] as? String).flatMap { mapping[$0] == nil ? nil : $0 } ?? latestLeaf(in: mapping)
        var seen: Set<String> = []
        while let id = next, seen.insert(id).inserted, let node = mapping[id] as? [String: Any] {
            if let message = node["message"] as? [String: Any] { branch.append(message) }
            next = node["parent"] as? String
        }

        let created = seconds(entry["create_time"]) ?? seconds(entry["update_time"]) ?? Date()
        var turns: [Turn] = []
        for message in branch.reversed() {
            let role = (message["author"] as? [String: Any])?["role"] as? String
            let details = message["metadata"] as? [String: Any] ?? [:]
            guard role == "user" || role == "assistant",
                  details["is_visually_hidden_from_conversation"] as? Bool != true,
                  message["weight"] as? Double != 0,
                  let content = message["content"] as? [String: Any] else { continue }

            var turn = Turn(role: role == "user" ? .user : .assistant,
                            id: message["id"] as? String, date: seconds(message["create_time"]))
            if turn.role == .assistant {
                turn.model = details["model_slug"] as? String ?? entry["default_model_slug"] as? String ?? "ChatGPT"
            }
            let kind = content["content_type"] as? String ?? "text"
            let recipient = message["recipient"] as? String ?? "all"
            if kind == "thoughts" {
                turn.reasoning = (content["thoughts"] as? [[String: Any]] ?? [])
                    .compactMap { nonEmpty($0["content"]) ?? nonEmpty($0["summary"]) }
                    .joined(separator: "\n\n")
            } else if recipient != "all" {
                // Said to a tool, not to the person: code to run, a search.
                // A page written on the canvas goes this way too, though.
                guard recipient == "canmore.create_textdoc",
                      let page = canvasPage(textParts(of: content).joined()) else { continue }
                turn.text = page
            } else if kind == "code" {
                guard let code = nonEmpty(content["text"]) else { continue }
                turn.text = MarkdownFence.fenced(code)
            } else if kind == "text" || kind == "multimodal_text" {
                turn.text = withoutMarkers(textParts(of: content).joined(separator: "\n\n"))
                turn.missing = missingFiles(content: content, details: details)
            } else {
                continue
            }
            turns.append(turn)
        }
        return conversation(id: entry["conversation_id"] ?? entry["id"], title: entry["title"],
                            created: created, updated: seconds(entry["update_time"]), turns: turns)
    }

    private static func latestLeaf(in mapping: [String: Any]) -> String? {
        mapping.compactMap { id, node -> (id: String, date: Double)? in
            guard let node = node as? [String: Any], (node["children"] as? [Any] ?? []).isEmpty,
                  let message = node["message"] as? [String: Any] else { return nil }
            return (id, message["create_time"] as? Double ?? 0)
        }.max { ($0.date, $0.id) < ($1.date, $1.id) }?.id
    }

    /// The words among the parts; pictures and recordings are objects beside
    /// them, a recording's words in one of its own.
    private static func textParts(of content: [String: Any]) -> [String] {
        let parts = content["parts"] as? [Any] ?? [content["text"] as Any]
        return parts.compactMap { nonEmpty($0) ?? nonEmpty(($0 as? [String: Any])?["text"]) }
    }

    /// The files of a message, by name. Their contents aren't in the file.
    private static func missingFiles(content: [String: Any], details: [String: Any]) -> [String] {
        let named = (details["attachments"] as? [[String: Any]] ?? []).compactMap { nonEmpty($0["name"]) }
        guard named.isEmpty else { return named }
        let pictures = (content["parts"] as? [Any] ?? []).filter {
            ($0 as? [String: Any])?["content_type"] as? String == "image_asset_pointer"
        }.count
        return pictures == 0 ? [] : [pictures == 1 ? "a picture" : "\(pictures) pictures"]
    }

    private static func canvasPage(_ request: String) -> String? {
        guard let page = try? JSONSerialization.jsonObject(with: Data(request.utf8)) as? [String: Any],
              let text = nonEmpty(page["content"]) else { return nil }
        let isCode = (page["type"] as? String)?.hasPrefix("code") == true
        return isCode ? MarkdownFence.fenced(text) : text
    }

    /// ChatGPT marks its sources, and names it makes links of, with private
    /// characters around a code: a source goes, as it points at nothing
    /// here, and a name or link keeps its words.
    static func withoutMarkers(_ text: String) -> String {
        guard text.contains(where: { $0 == "\u{E200}" || $0 == "【" }) else { return text }
        var result = ""
        var rest = text[...]
        while let start = rest.firstIndex(of: "\u{E200}") {
            result += rest[..<start]
            guard let end = rest[start...].firstIndex(of: "\u{E201}") else {
                rest = rest[rest.index(after: start)...]
                continue
            }
            let fields = rest[rest.index(after: start)..<end].split(separator: "\u{E202}").map(String.init)
            if fields.first == "entity", fields.count > 1,
               let names = try? JSONSerialization.jsonObject(with: Data(fields[1].utf8)) as? [Any],
               names.count > 1, let name = names[1] as? String {
                result += name
            } else if fields.first == "url", fields.count > 2, fields[2].hasPrefix("http") {
                result += "[\(fields[1])](\(fields[2]))"
            }
            rest = rest[rest.index(after: end)...]
        }
        return (result + rest).replacing(#/【\d[^】\n]*†[^】\n]*】/#, with: "")
    }

    // MARK: Claude

    private static func claude(_ entry: [String: Any], messages: [Any], clock: ISO8601DateFormatter) -> Conversation? {
        let created = date(entry["created_at"], clock) ?? date(entry["updated_at"], clock) ?? Date()
        var turns: [Turn] = []
        for case let message as [String: Any] in messages {
            let isUser = message["sender"] as? String == "human"
            var turn = Turn(role: isUser ? .user : .assistant,
                            id: message["uuid"] as? String, date: date(message["created_at"], clock))
            if !isUser { turn.model = entry["model"] as? String ?? "Claude" }
            let blocks = message["content"] as? [[String: Any]] ?? []
            func joined(_ kind: String) -> String {
                blocks.filter { $0["type"] as? String == kind }.compactMap { nonEmpty($0[kind]) }.joined(separator: "\n\n")
            }
            turn.reasoning = joined("thinking")
            // Older exports have the words in `text` alone. Newer ones put a
            // note there in place of each tool, so the blocks come first.
            let text = joined("text")
            turn.text = text.isEmpty && !blocks.contains { $0["type"] as? String == "tool_use" }
                ? nonEmpty(message["text"]) ?? "" : text
            for attachment in message["attachments"] as? [[String: Any]] ?? [] {
                let name = nonEmpty(attachment["file_name"]) ?? ComposerAttachment.pastedTextName
                if let text = nonEmpty(attachment["extracted_content"]) {
                    turn.files.append(ComposerAttachment(name: name, fullText: text))
                } else {
                    turn.missing.append(name)
                }
            }
            turn.missing += (message["files"] as? [[String: Any]] ?? []).compactMap { nonEmpty($0["file_name"]) }
            turns.append(turn)
        }
        return conversation(id: entry["uuid"], title: entry["name"],
                            created: created, updated: date(entry["updated_at"], clock), turns: turns)
    }

    // MARK: Both

    private struct Turn {
        let role: MessageRole
        let id: String?
        let date: Date?
        var text = ""
        var reasoning = ""
        var model: String?
        var files: [ComposerAttachment] = []
        var missing: [String] = []

        /// The words, then the files as LocalMind sends its own.
        var content: String {
            let note = missing.isEmpty ? "" : "*[Not in the export: \(missing.joined(separator: ", "))]*"
            return ComposerAttachment.message(text: [text, note].filter { !$0.isEmpty }.joined(separator: "\n\n"),
                                              attachments: files)
        }
    }

    /// nil for a chat with nothing said in it.
    private static func conversation(id: Any?, title: Any?, created: Date, updated: Date?, turns: [Turn]) -> Conversation? {
        // An answer that used tools comes in pieces around them, and is one
        // answer here. A thought before the first words belongs to it too.
        var joined: [Turn] = []
        for turn in turns {
            guard turn.role == .assistant, let last = joined.last, last.role == .assistant else {
                joined.append(turn)
                continue
            }
            var whole = last
            whole.text = [last.text, turn.text].filter { !$0.isEmpty }.joined(separator: "\n\n")
            whole.reasoning = [last.reasoning, turn.reasoning].filter { !$0.isEmpty }.joined(separator: "\n\n")
            whole.model = turn.text.isEmpty ? last.model : turn.model
            whole.files += turn.files
            whole.missing += turn.missing
            joined[joined.count - 1] = whole
        }

        let chatID = nonEmpty(id) ?? "\(created.timeIntervalSince1970)"
        var date = created
        let messages = joined.enumerated().compactMap { index, turn -> ChatMessage? in
            date = turn.date ?? date
            let content = turn.content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !content.isEmpty else { return nil }
            var message = ChatMessage(id: stableID(turn.id ?? "\(chatID)-\(index)"), role: turn.role,
                                      content: content, timestamp: date)
            message.modelUsed = turn.model
            message.reasoning = turn.reasoning.isEmpty ? nil : turn.reasoning
            return message
        }
        guard !messages.isEmpty else { return nil }

        var chat = Conversation(id: stableID(chatID), title: nonEmpty(title) ?? firstWords(of: ComposerAttachment.split(messages[0].content)),
                                messages: messages, createdAt: created)
        chat.updatedAt = updated ?? date
        return chat
    }

    private static func firstWords(of message: (text: String, attachments: [ComposerAttachment])) -> String {
        let text = message.text.isEmpty ? message.attachments.first?.name ?? "" : message.text
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        return line.count > 50 ? String(line.prefix(50)) + "…" : line
    }

    /// The export's own id, or one made from it that comes out the same the
    /// next time: importing a newer export then updates the chats that are
    /// here instead of doubling them.
    static func stableID(_ text: String) -> UUID {
        if let id = UUID(uuidString: text) { return id }
        func hash(_ seed: UInt64) -> [UInt8] {
            let value = text.utf8.reduce(seed) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }
            return (0..<8).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }
        }
        let b = hash(0xcbf2_9ce4_8422_2325) + hash(0x9e37_79b9_7f4a_7c15)
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
                           b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }

    private static func nonEmpty(_ value: Any?) -> String? {
        guard let text = value as? String, !text.allSatisfy(\.isWhitespace) else { return nil }
        return text
    }

    private static func seconds(_ value: Any?) -> Date? {
        (value as? Double).flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }
    }

    /// "2026-08-25T07:02:28.200392Z". The formatter takes three decimals or
    /// none, so the fraction is added to the rest.
    private static func date(_ value: Any?, _ clock: ISO8601DateFormatter) -> Date? {
        guard let text = value as? String else { return nil }
        guard let dot = text.firstIndex(of: ".") else { return clock.date(from: text) }
        let digits = text[text.index(after: dot)...].prefix { $0.isNumber }
        let whole = clock.date(from: String(text[..<dot]) + String(text[digits.endIndex...]))
        return whole?.addingTimeInterval(Double("0." + digits) ?? 0)
    }
}
