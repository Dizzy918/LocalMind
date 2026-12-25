//
//  ToolNaming.swift
//  LocalMind
//

import Foundation

/// What small models need said when they work with tools: that they should
/// use them, and what went wrong when they call one that isn't there.
nonisolated enum ToolNaming {

    static let note = """
    You have tools for the user's own files, data and accounts. When what's needed may be there, look with the tools before asking the user, and keep going until the task is done. Answer from what you know when that is enough.
    """

    /// The call with the name of the tool that was meant: "functions.readFile"
    /// for "read_file". As it is when none is, or more than one could be.
    static func corrected(_ call: AIToolCall, among names: [String]) -> AIToolCall {
        guard !names.contains(call.name) else { return call }
        let asked = letters(call.name)
        let unprefixed = call.name.split(whereSeparator: { ".:/".contains($0) }).last.map { letters(String($0)) } ?? asked
        for wanted in [asked, unprefixed] where !wanted.isEmpty {
            let meant = names.filter { letters($0) == wanted }
            if meant.count == 1 { return AIToolCall(id: call.id, name: meant[0], arguments: call.arguments) }
        }
        return call
    }

    private static func letters(_ name: String) -> String {
        String(name.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    /// Why a call isn't run, told to the model; nil when it should be. The
    /// second of the same is let through, since a clock or a page can have
    /// changed; a model that asks a third time is going round in circles.
    static func refusal(of call: AIToolCall, times: Int, among names: [String]) -> String? {
        if !names.contains(call.name) {
            return "Error — there is no tool called “\(call.name)”. The tools are: \(names.prefix(40).joined(separator: ", "))."
        }
        guard times > 2 else { return nil }
        return "Not run again: you already called this twice with the same arguments, and the results are above. Use them, try something else, or answer with what you have."
    }
}
