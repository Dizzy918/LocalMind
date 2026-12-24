import Foundation

/// What a new chat says first.
nonisolated enum Greeting {
    /// "Good evening, Maria". Nobody signs their first name with a number or
    /// an address, so those aren't said.
    static func text(hour: Int, name: String?) -> String {
        let greeting = switch hour {
        case 5..<12: "Good morning"
        case 12..<18: "Good afternoon"
        default: "Good evening"
        }
        guard let first = firstName(in: name) else { return greeting }
        return "\(greeting), \(first)"
    }

    static func firstName(in name: String?) -> String? {
        guard let name, !name.contains("@"),
              let first = name.split(whereSeparator: \.isWhitespace).first.map(String.init),
              first.count <= 20, first.contains(where: \.isLetter), !first.contains(where: \.isNumber),
              // "Dr. Weber" and "J. Smith" are left out rather than called "Dr.".
              !first.hasSuffix("."), !first.hasSuffix(",")
        else { return nil }
        return first
    }
}
