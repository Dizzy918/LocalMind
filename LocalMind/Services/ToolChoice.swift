//
//  ToolChoice.swift
//  LocalMind
//
//  More tools than a model has room for. A few servers describe ninety of
//  them in eleven thousand tokens: past what a model is often loaded with, so
//  every message was refused, in a new chat too. Some are described then, and
//  the others named, for the model to ask for. It asks in any language, where
//  a search for the question's words finds only English.
//

import Foundation

nonisolated struct ToolChoice: Sendable {
    /// What the model is offered.
    let offered: [AITool]
    /// The others, by name.
    let others: [String: AITool]

    static let askName = "more_tools"

    /// How much of what a model reads at once may go to describing tools.
    static func room(window: Int) -> Int { window * 35 / 100 }

    /// `first` are described before any others: those asked for, and those
    /// the chat has used. After them come some of each server's, always the
    /// same ones, so that what a model has read of a chat stays of use.
    init(_ tools: [AITool], window: Int?, first: [String] = []) {
        guard let window, ToolResultFitting.cost(of: tools) > Self.room(window: window) else {
            offered = tools
            others = [:]
            return
        }
        let names = tools.reduce(0) { $0 + TokenEstimator.estimate($1.name) + 2 }
        // The names have to fit as well.
        let room = max(Self.room(window: window) - min(names, Self.room(window: window) / 2) - 120, 0)
        let wanted = Set(first)
        var servers: [(name: String, tools: [AITool])] = []
        for tool in tools where !wanted.contains(tool.name) {
            let server = tool.name.components(separatedBy: "__")[0]
            if let index = servers.firstIndex(where: { $0.name == server }) {
                servers[index].tools.append(tool)
            } else {
                servers.append((server, [tool]))
            }
        }
        var line = first.compactMap { name in tools.first { $0.name == name } }
        for turn in 0..<(servers.map(\.tools.count).max() ?? 0) {
            line += servers.compactMap { $0.tools.indices.contains(turn) ? $0.tools[turn] : nil }
        }
        var chosen: Set<String> = []
        var spent = 0
        for tool in line where !chosen.contains(tool.name) {
            let cost = ToolResultFitting.cost(of: [tool])
            // One that's asked for is worth going over a little.
            guard spent + cost <= room || wanted.contains(tool.name) && spent < room else { continue }
            spent += cost
            chosen.insert(tool.name)
        }
        let left = tools.filter { !chosen.contains($0.name) }
        others = Dictionary(left.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        offered = tools.filter { chosen.contains($0.name) } + [Self.ask(for: left.map(\.name), room: Self.room(window: window) / 2)]
    }

    private static func ask(for names: [String], room: Int) -> AITool {
        var listed: [String] = []
        var spent = 0
        for name in names {
            spent += TokenEstimator.estimate(name) + 2
            guard spent <= room else { break }
            listed.append(name)
        }
        let rest = names.count - listed.count
        return AITool(
            id: askName, name: askName,
            description: "Gives you tools that aren't described here. When one of these would help, call this with its name first, then use it: "
                + listed.joined(separator: ", ") + (rest > 0 ? ", and \(rest) more" : ""),
            inputSchema: AnyCodable([
                "type": "object",
                "properties": ["names": ["type": "array", "items": ["type": "string"], "description": "Up to five names from the list"] as [String: Any]],
                "required": ["names"],
            ] as [String: Any])
        )
    }

    /// The tools a call to `more_tools` is for, however it was written.
    func wanted(by arguments: String) -> [String] {
        let words = Set(arguments.components(separatedBy: CharacterSet(charactersIn: "\"', []{}:\n\\")))
        return Array(others.keys.filter { words.contains($0) }.sorted().prefix(5))
    }

    /// What a call to `more_tools` is answered with. Told only that it could
    /// use them now, a model took that for the result, and made one up.
    static func given(_ tools: [AITool]) -> String {
        "These tools are ready. None has been run yet, so you know nothing from them. Call the one you need now, in your next reply:\n"
            + tools.map { "- \($0.name): \($0.description.prefix(300))" }.joined(separator: "\n")
    }

    /// The tools used so far in `messages`, the latest first.
    static func used(in messages: [ChatMessage]) -> [String] {
        var seen: Set<String> = []
        return messages.reversed().flatMap { ($0.toolRuns ?? []).reversed().map(\.name) }.filter { seen.insert($0).inserted }.prefix(6).map { $0 }
    }
}
