//
//  MCPExitReason.swift
//  LocalMind
//
//  Why a tool server's process ended, from what it wrote on its way out.
//  The error used to be the same whatever happened, telling people to check
//  the package's name when Node.js was too old for it.
//

import Foundation

nonisolated enum MCPExitReason {
    /// The message to show for a server that exited with `status` before it
    /// answered, having written `stderr`.
    static func message(status: Int32, stderr: [String]) -> String {
        if let missing = missingPackage(in: stderr) {
            return "npm has no package called \(missing). Check its name."
        }
        if let engine = unsupportedNode(in: stderr) {
            return "This server needs Node.js \(engine.required), and this Mac has \(engine.current). "
                + "Update Node.js (nodejs.org, or `brew upgrade node`), then reconnect."
        }
        if let line = telling(stderr) {
            return "Server process exited (status \(status)): \(line)"
        }
        return "Server process exited (status \(status)) before responding. Check the package name and that the command is correct."
    }

    /// npm's warning that a package wants another version of Node.js. It
    /// starts it all the same, and what follows is any error at all.
    private static func unsupportedNode(in lines: [String]) -> (required: String, current: String)? {
        func node(_ key: String) -> String? {
            lines.lazy.filter { $0.contains("EBADENGINE") }.compactMap { line in
                line.firstMatch(of: #/(required|current): \{.*?node: '([^']+)'/#).flatMap {
                    $0.1 == key ? String($0.2) : nil
                }
            }.first
        }
        guard let required = node("required"), let current = node("current") else { return nil }
        return (required.replacingOccurrences(of: ">=", with: "").trimmingCharacters(in: .whitespaces)
                    + (required.hasPrefix(">=") ? " or newer" : ""),
                current.hasPrefix("v") ? String(current.dropFirst()) : current)
    }

    private static func missingPackage(in lines: [String]) -> String? {
        guard lines.contains(where: { $0.contains("E404") }) else { return nil }
        return lines.lazy.compactMap { line in
            line.firstMatch(of: #/404\s+'(@?[^'@]+)(@[^']*)?' is not in/#).map { String($0.1) }
        }.first
    }

    /// The line most likely to say what went wrong: the last that names an
    /// error, or else the last that isn't a program talking about itself.
    private static func telling(_ lines: [String]) -> String? {
        let candidates = lines.map { $0.trimmingCharacters(in: .whitespaces) }.filter { line in
            !line.isEmpty && !line.hasPrefix("npm warn") && !line.hasPrefix("npm notice")
                && !line.hasPrefix("at ") && !line.hasPrefix("Node.js v") && !line.contains("complete log of this run")
                && line.contains(where: \.isLetter)
        }
        let line = candidates.last { $0.contains(#/(?i)\b\w*(error|exception|fatal)\b.*:\s*\S/#) } ?? candidates.last
        return line.map { $0.count > 300 ? $0.prefix(300) + "…" : $0 }
    }
}
