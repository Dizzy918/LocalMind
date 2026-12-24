//
//  ToDoList.swift
//  LocalMind
//
//  What there is to do in an answer, for the Reminders app.
//

import Foundation

nonisolated struct ToDo: Identifiable, Equatable, Sendable {
    var id = UUID()
    var title: String
    var due: DateComponents?
    var isWanted = true
}

nonisolated enum ToDoList {
    /// The to-dos in `answer`: its open checkboxes, or the list under a
    /// heading that says so, or else every list item, none of them ticked
    /// for sure to be one.
    static func find(in answer: String) -> [ToDo] {
        var boxes: [String] = [], named: [String] = [], listed: [String] = []
        var underName = false, isInCode = false
        for line in answer.components(separatedBy: .newlines) {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("```") || text.hasPrefix("~~~") { isInCode.toggle() }
            guard !isInCode, !text.isEmpty else { continue }
            guard let item = item(in: text) else {
                // A line of its own ends the list it follows.
                underName = isHeading(text) && saysToDo(text)
                continue
            }
            // Details of the to-do above them.
            let depth = line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
            switch item.box {
            case .done: continue
            case .open: boxes.append(item.text)
            case nil:
                // "**To do:**" as an item, with the to-dos under it.
                if isHeading(item.text), saysToDo(item.text), item.text.hasSuffix(":") || item.text.hasSuffix(":**") {
                    underName = true
                    continue
                }
                if underName { named.append(item.text) } else if depth < 2 { listed.append(item.text) }
            }
        }
        let found = !boxes.isEmpty ? boxes : !named.isEmpty ? named : listed
        var seen = Set<String>()
        return found.map(plain).filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }.map { ToDo(title: $0) }
    }

    private enum Box { case open, done }

    private static let marker = try? NSRegularExpression(pattern: #"^(?:[-*•+–]|\d{1,3}[.)])\s+(?:\[([ xX✓])\]\s*|(☐|□)\s*|(☑|✅|☒)\s*)?(.+)$"#)

    private static func item(in line: String) -> (text: String, box: Box?)? {
        guard let match = marker?.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let text = Range(match.range(at: 4), in: line) else { return nil }
        var box: Box?
        if let mark = Range(match.range(at: 1), in: line) { box = line[mark] == " " ? .open : .done }
        if match.range(at: 2).location != NSNotFound { box = .open }
        if match.range(at: 3).location != NSNotFound { box = .done }
        return (String(line[text]), box)
    }

    /// "## To do", "**Next steps**" or "Action items:".
    private static func isHeading(_ line: String) -> Bool {
        line.hasPrefix("#") || line.hasPrefix("**") || line.hasSuffix(":")
    }

    private static let words = [
        "to do", "to-do", "todo", "to be done", "action item", "actions", "next step", "task", "follow-up", "follow up", "checklist",
        "задач", "за правене", "следващи стъпки", "предстои", "действия", "дела", "следующие шаги",
        "aufgabe", "nächste schritte", "zu tun", "à faire", "prochaines étapes", "tâches", "por hacer", "tareas", "próximos pasos",
        "da fare", "prossimi passi", "attività", "tarefas", "próximos passos", "a fazer"
    ]

    private static func saysToDo(_ line: String) -> Bool {
        let line = line.lowercased()
        return line.count < 90 && words.contains { line.contains($0) }
    }

    /// Without Markdown's marks, and one line.
    private static func plain(_ text: String) -> String {
        var text = text.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "")
            .replacingOccurrences(of: "`", with: "")
        if let link = try? NSRegularExpression(pattern: #"\[([^\]]+)\]\([^)]*\)"#) {
            text = link.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "$1")
        }
        while let last = text.last, last == "." || last == ";" || last.isWhitespace { text.removeLast() }
        return text
    }
}
