//
//  MCPQuestion.swift
//  LocalMind
//
//  What an MCP server asks while one of its tools runs ("elicitation" in the
//  protocol): a few fields to fill in, or a page to open. LocalMind had no way
//  to answer, so a tool that needed to know more just failed.
//

import Foundation

nonisolated struct MCPQuestion: Sendable, Equatable {
    /// One thing asked for.
    struct Field: Sendable, Equatable, Identifiable {
        enum Kind: Sendable, Equatable {
            case text(Format?, length: ClosedRange<Int>)
            case number(whole: Bool, range: ClosedRange<Double>)
            case yesOrNo
            case oneOf([Option])
            case anyOf([Option], count: ClosedRange<Int>)
        }

        let name: String
        let label: String
        let details: String?
        let kind: Kind
        let isRequired: Bool
        let start: Value

        var id: String { name }
    }

    enum Format: String, Sendable { case email, uri, date, dateTime = "date-time" }

    struct Option: Sendable, Equatable, Hashable {
        let value: String
        let title: String
    }

    /// What a field holds while it's being filled in.
    enum Value: Sendable, Equatable {
        /// Typed text, a number as typed, or the option picked; "" for nothing.
        case text(String)
        case flag(Bool)
        case picked(Set<String>)
        case day(Date?)
    }

    enum Content: Sendable, Equatable {
        case form([Field])
        case page(URL)
    }

    enum Answer: Sendable, Equatable {
        case accept([String: Value])
        case decline
        /// Closed without an answer.
        case cancel
    }

    let server: String
    let message: String
    let content: Content
    /// Whether the tool is run again once the person says they're done in the
    /// browser. The other servers wait for that themselves.
    var asksWhenDone = false

    /// A form of LocalMind's own making, for what a server's prompt needs.
    init(server: String, message: String, fields: [Field]) {
        self.server = server
        self.message = message
        content = .form(fields)
    }

    // MARK: Reading

    /// A question from the parameters of `elicitation/create`; nil when it
    /// asks for something that can't be shown. `raw` is the message as it
    /// came, which still has the fields in the order the server gave them.
    init?(server: String, params: [String: Any], raw: String = "") {
        self.server = server
        message = (params["message"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        if params["mode"] as? String == "url" {
            guard let text = params["url"] as? String, let url = URL(string: text),
                  ["https", "http"].contains(url.scheme?.lowercased()), url.host()?.isEmpty == false else { return nil }
            content = .page(url)
            return
        }
        guard params["mode"] == nil || params["mode"] as? String == "form" else { return nil }
        let schema = params["requestedSchema"] as? [String: Any] ?? [:]
        let properties = schema["properties"] as? [String: Any] ?? [:]
        let required = schema["required"] as? [String] ?? []
        var fields: [Field] = []
        for name in Self.inOrder(Array(properties.keys), required: required, raw: raw) {
            let isRequired = required.contains(name)
            if let field = Self.field(name, properties[name] as? [String: Any] ?? [:], isRequired: isRequired) {
                fields.append(field)
            } else if isRequired {
                return nil
            }
        }
        content = .form(fields)
    }

    /// The names as the server wrote them. A parsed JSON object has lost
    /// their order, and "Street" after "Country" reads oddly.
    static func inOrder(_ names: [String], required: [String], raw: String) -> [String] {
        let start = raw.range(of: "\"properties\"")?.upperBound ?? raw.endIndex
        func place(_ name: String) -> (Int, Int) {
            let written = raw.range(of: "\"\(name)\"\\s*:", options: .regularExpression, range: start..<raw.endIndex)
            return (written.map { raw.distance(from: start, to: $0.lowerBound) } ?? .max,
                    required.firstIndex(of: name) ?? .max)
        }
        let places = Dictionary(uniqueKeysWithValues: names.map { ($0, place($0)) })
        return names.sorted { first, second in
            let (a, b) = (places[first]!, places[second]!)
            return a == b ? first < second : a < b
        }
    }

    private static func field(_ name: String, _ described: [String: Any], isRequired: Bool) -> Field? {
        var schema = described
        // An optional value as Pydantic writes it: the type, or null.
        if schema["type"] == nil, let either = schema["anyOf"] as? [[String: Any]],
           let real = either.first(where: { $0["type"] != nil && $0["type"] as? String != "null" }), real["const"] == nil {
            schema.merge(real) { own, _ in own }
            schema["anyOf"] = nil
        }
        let type = schema["type"] as? String
            ?? (schema["type"] as? [String])?.first { $0 != "null" }
            ?? "string"
        let initial = schema["default"]

        let kind: Field.Kind
        let start: Value
        switch type {
        case "string":
            if let options = options(in: schema) {
                guard !options.isEmpty else { return nil }
                kind = .oneOf(options)
                let given = initial as? String
                start = .text(options.contains { $0.value == given } ? given! : "")
            } else {
                let format = (schema["format"] as? String).flatMap(Format.init)
                kind = .text(format, length: bounds(schema["minLength"], schema["maxLength"]))
                switch format {
                case .date, .dateTime: start = .day((initial as? String).flatMap(day))
                default: start = .text(initial as? String ?? "")
                }
            }
        case "number", "integer":
            let low = number(schema["minimum"]) ?? -.greatestFiniteMagnitude
            let high = number(schema["maximum"]) ?? .greatestFiniteMagnitude
            kind = .number(whole: type == "integer", range: low...max(low, high))
            start = .text(number(initial).map(written(_:)) ?? "")
        case "boolean":
            kind = .yesOrNo
            start = .flag(initial as? Bool ?? false)
        case "array":
            guard let options = (schema["items"] as? [String: Any]).flatMap(options(in:)), !options.isEmpty else { return nil }
            kind = .anyOf(options, count: bounds(schema["minItems"], schema["maxItems"]))
            start = .picked(Set(initial as? [String] ?? []).intersection(options.map(\.value)))
        default:
            return nil
        }
        let title = (schema["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return Field(
            name: name, label: title.isEmpty ? readable(name) : title,
            details: (schema["description"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            kind: kind, isRequired: isRequired, start: start
        )
    }

    private static func options(in schema: [String: Any]) -> [Option]? {
        if let values = schema["enum"] as? [Any] {
            let names = schema["enumNames"] as? [String] ?? []
            return values.enumerated().compactMap { index, value in
                (value as? String).map { Option(value: $0, title: names.count == values.count ? names[index] : $0) }
            }
        }
        guard let choices = (schema["oneOf"] ?? schema["anyOf"]) as? [[String: Any]] else { return nil }
        return choices.compactMap { choice in
            (choice["const"] as? String).map { Option(value: $0, title: choice["title"] as? String ?? $0) }
        }
    }

    private static func bounds(_ low: Any?, _ high: Any?) -> ClosedRange<Int> {
        let low = max(0, low as? Int ?? 0)
        return low...max(low, high as? Int ?? .max)
    }

    private static func number(_ value: Any?) -> Double? { value as? Double ?? (value as? Int).map(Double.init) }

    private static func written(_ number: Double) -> String {
        Int(exactly: number).map(String.init) ?? String(number)
    }

    /// "due_date" and "dueDate" as "Due date".
    static func readable(_ name: String) -> String {
        let spaced = name.replacingOccurrences(of: "([a-z0-9])([A-Z])", with: "$1 $2", options: .regularExpression)
            .replacingOccurrences(of: "[_-]+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        let words = spaced.split(separator: " ").map { $0.count > 1 && $0 == $0.uppercased() ? String($0) : $0.lowercased() }
        let text = words.joined(separator: " ")
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    // MARK: Answering

    /// What's wrong with a field as it's filled in, or nil.
    static func problem(with value: Value, in field: Field) -> String? {
        switch (field.kind, value) {
        case (.text(let format, let length), .text(let typed)):
            if typed.isEmpty { return field.isRequired ? "Needed" : nil }
            if typed.count < length.lowerBound { return "At least \(length.lowerBound) characters" }
            if typed.count > length.upperBound { return "At most \(length.upperBound) characters" }
            switch format {
            case .email:
                return typed.wholeMatch(of: #/[^\s@]+@[^\s@]+/#) == nil ? "Not an email address" : nil
            case .uri:
                return URL(string: typed)?.scheme == nil ? "Not a full address, like https://example.com" : nil
            default: return nil
            }
        case (.number(let whole, let range), .text(let typed)):
            if typed.trimmingCharacters(in: .whitespaces).isEmpty { return field.isRequired ? "Needed" : nil }
            guard let number = Self.number(typed: typed) else { return "Not a number" }
            if whole, Int(exactly: number) == nil { return "A whole number" }
            if number < range.lowerBound { return "At least \(written(range.lowerBound))" }
            if number > range.upperBound { return "At most \(written(range.upperBound))" }
            return nil
        case (.oneOf, .text(let picked)):
            return field.isRequired && picked.isEmpty ? "Needed" : nil
        case (.anyOf(_, let count), .picked(let picked)):
            if picked.isEmpty, !field.isRequired { return nil }
            if picked.count < count.lowerBound { return "Pick at least \(count.lowerBound)" }
            if picked.count > count.upperBound { return "Pick at most \(count.upperBound)" }
            return nil
        case (.text, .day(let day)):
            return field.isRequired && day == nil ? "Needed" : nil
        default:
            return nil
        }
    }

    /// A number the way it's typed where the person lives ("2,5"), or with a point.
    static func number(typed: String, locale: Locale = .current) -> Double? {
        let text = typed.trimmingCharacters(in: .whitespaces)
        if let plain = Double(text), plain.isFinite { return plain }
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .decimal
        return formatter.number(from: text)?.doubleValue
    }

    /// The answer as the protocol has it. Fields left empty are left out.
    func result(_ answer: Answer) -> [String: Any] {
        switch answer {
        case .decline: return ["action": "decline"]
        case .cancel: return ["action": "cancel"]
        case .accept(let values):
            guard case .form(let fields) = content else { return ["action": "accept"] }
            var filled: [String: Any] = [:]
            for field in fields { filled[field.name] = Self.json(values[field.name] ?? field.start, for: field) }
            return ["action": "accept", "content": filled]
        }
    }

    private static func json(_ value: Value, for field: Field) -> Any? {
        switch (field.kind, value) {
        case (.number(let whole, _), .text(let typed)):
            guard let number = Self.number(typed: typed) else { return nil }
            return whole ? Int(exactly: number) : number
        case (_, .text(let text)): return text.isEmpty ? nil : text
        case (_, .flag(let isOn)): return isOn
        case (.anyOf(let options, _), .picked(let picked)):
            // In the order they're listed, not the set's.
            return picked.isEmpty && !field.isRequired ? nil : options.map(\.value).filter(picked.contains)
        case (.text(let format, _), .day(let day?)):
            return format == .date ? dayFormat.string(from: day) : ISO8601DateFormatter().string(from: day)
        default: return nil
        }
    }

    private static var dayFormat: DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }

    private static func day(_ text: String) -> Date? {
        dayFormat.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }
}
