//
//  ToolSchema.swift
//  LocalMind
//
//  Tool descriptions as local models can read them.
//

import Foundation

nonisolated enum ToolSchema {
    /// Nodes a schema may have once spelled out. Past that the references are
    /// left in, rather than fill the model's window with repetitions.
    static let largestSize = 1_500

    /// The schema with each `{"$ref": "#/$defs/Place"}` replaced by what it
    /// points to. Servers built with the usual libraries describe any nested
    /// argument that way. Ollama tells several models such an argument takes
    /// "any" type, and Apple Intelligence was asked for a line of text, so
    /// the tool was called with something its server refused.
    static func inlined(_ schema: Any) -> Any {
        guard let root = schema as? [String: Any], hasReference(root) else { return schema }
        var budget = largestSize
        guard var result = expand(root, root: root, open: [], budget: &budget) as? [String: Any] else { return schema }
        // Nothing points at them any more, unless one couldn't be followed.
        if !hasReference(result.filter { $0.key != "$defs" && $0.key != "definitions" }) {
            result["$defs"] = nil
            result["definitions"] = nil
        }
        return result
    }

    private static func hasReference(_ value: Any) -> Bool {
        if let object = value as? [String: Any] {
            return object["$ref"] is String || object.values.contains(where: hasReference)
        }
        return (value as? [Any])?.contains(where: hasReference) ?? false
    }

    /// `open` are the references being followed: a folder that holds folders
    /// would go on for ever. nil once the budget is spent.
    private static func expand(_ value: Any, root: [String: Any], open: Set<String>, budget: inout Int) -> Any? {
        budget -= 1
        guard budget > 0 else { return nil }
        if let array = value as? [Any] {
            var result: [Any] = []
            for item in array {
                guard let expanded = expand(item, root: root, open: open, budget: &budget) else { return nil }
                result.append(expanded)
            }
            return result
        }
        guard var object = value as? [String: Any] else { return value }
        // The top's definitions are taken in where they're used.
        if open.isEmpty, object["$defs"] != nil || object["definitions"] != nil, object["$ref"] == nil {
            let definitions = object.filter { $0.key == "$defs" || $0.key == "definitions" }
            for key in definitions.keys { object[key] = nil }
            guard let rest = expand(object, root: root, open: open, budget: &budget) as? [String: Any] else { return nil }
            return rest.merging(definitions) { current, _ in current }
        }
        if let reference = object["$ref"] as? String, let target = target(of: reference, in: root) {
            object["$ref"] = nil
            if open.contains(reference) {
                // As much as can be said without going round again.
                return ["type": target["type"] ?? "object"].merging(object) { _, own in own }
            }
            guard let expanded = expand(target, root: root, open: open.union([reference]), budget: &budget) as? [String: Any],
                  let own = expand(object, root: root, open: open, budget: &budget) as? [String: Any] else { return nil }
            // What's said beside the reference is about this argument.
            return expanded.merging(own) { _, own in own }
        }
        var result: [String: Any] = [:]
        for (key, item) in object {
            guard let expanded = expand(item, root: root, open: open, budget: &budget) else { return nil }
            result[key] = expanded
        }
        return result
    }

    /// What "#/$defs/Place" names; nil if it isn't in this schema.
    private static func target(of reference: String, in root: [String: Any]) -> [String: Any]? {
        guard reference.hasPrefix("#/") else { return nil }
        var current: Any = root
        for part in reference.dropFirst(2).split(separator: "/", omittingEmptySubsequences: false) {
            let name = (part.removingPercentEncoding ?? String(part))
                .replacingOccurrences(of: "~1", with: "/").replacingOccurrences(of: "~0", with: "~")
            if let object = current as? [String: Any], let next = object[name] { current = next }
            else if let array = current as? [Any], let index = Int(name), array.indices.contains(index) { current = array[index] }
            else { return nil }
        }
        return current as? [String: Any]
    }
}
