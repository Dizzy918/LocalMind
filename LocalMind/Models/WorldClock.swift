//
//  WorldClock.swift
//  LocalMind
//
//  "What time is it in Tokyo?" A model knows the day, from the start of the
//  chat, and no more: the time would make it read the whole chat again
//  before every answer. So the time goes with the questions that need it.
//

import Foundation

nonisolated enum WorldClock {
    /// The time here and in the places a question about the time names:
    /// "It is now 14:05 on Thursday, 24 December in Tokyo (UTC+9)".
    static func results(in text: String, now: Date = Date(), here: TimeZone = .current) -> [String] {
        guard text.count <= 400, matches(asksForTime, text) else { return [] }
        let places = places(in: text)
        guard !places.isEmpty || matches(asksForTimeNow, text) else { return [] }
        return ["It is now \(time(now, in: here)) where the user is"]
            + places.prefix(4).map { "\(time(now, in: $0.zone)) in \($0.name)" }
    }

    private static let asksForTime =
        #"\bwhat(?:['’]?s| is)? (?:the )?(?:current |local |exact )?time\b|\btime (?:is it |now |right now )?in\b|\btime (?:difference|zones?)\b|\btimezones?\b|\b(?:current|local) time\b|\bhours? (?:ahead|behind)\b|\b\d{1,2}(?::\d{2})? ?(?:am|pm)\b.* (?:in|to) "#
    private static let asksForTimeNow =
        #"\bwhat time is it(?: now| right now)?\s*[?.!]*\s*$|\bwhat(?:['’]?s| is) the (?:current |exact )?time(?: now| right now)?\s*[?.!]*\s*$|\bcurrent time\b"#

    private static func matches(_ pattern: String, _ text: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func time(_ now: Date, in zone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone
        formatter.dateFormat = "HH:mm 'on' EEEE, d MMMM"
        let minutes = abs(zone.secondsFromGMT(for: now)) / 60
        let offset = "UTC\(zone.secondsFromGMT(for: now) < 0 ? "-" : "+")\(minutes / 60)"
            + (minutes % 60 == 0 ? "" : String(format: ":%02d", minutes % 60))
        return "\(formatter.string(from: now)) (\(offset))"
    }

    // MARK: - Places

    /// The places named, in the text's order, each once.
    private static func places(in text: String) -> [(name: String, zone: TimeZone)] {
        let words = text.split { !($0.isLetter || $0 == "." || $0 == "'") }.map { $0.lowercased().filter { $0.isLetter } }.filter { !$0.isEmpty }
        var found: [(name: String, zone: TimeZone)] = []
        var index = 0
        while index < words.count {
            // The longest name first: "New York City" over "York".
            var length = min(4, words.count - index)
            while length > 0 {
                let name = words[index..<index + length].joined(separator: " ")
                if let zone = zones[name] {
                    let said = initials.contains(name) ? name.uppercased() : name.capitalized
                    if !found.contains(where: { $0.name == said }) { found.append((said, zone)) }
                    break
                }
                length -= 1
            }
            index += max(1, length)
        }
        return found
    }

    /// Cities as the system's list of time zones has them, then the ones
    /// it leaves out, and countries that keep a single time.
    private static let zones: [String: TimeZone] = {
        var result: [String: TimeZone] = [:]
        let continents: Set<Substring> = ["Africa", "America", "Asia", "Atlantic", "Australia", "Europe", "Indian", "Pacific"]
        for identifier in TimeZone.knownTimeZoneIdentifiers {
            let parts = identifier.split(separator: "/")
            guard parts.count > 1, continents.contains(parts[0]), let city = parts.last, let zone = TimeZone(identifier: identifier) else { continue }
            let name = city.replacingOccurrences(of: "_", with: " ").lowercased()
            if name.allSatisfy({ $0.isLetter || $0 == " " }), !everyday.contains(name) { result[name] = zone }
        }
        for (identifier, names) in others {
            guard let zone = TimeZone(identifier: identifier) else { continue }
            for name in names { result[name] = zone }
        }
        return result
    }()

    /// Islands and stations that are mostly met as other words: "What time
    /// should I wake up?"
    private static let everyday: Set<String> = [
        "wake", "easter", "christmas", "center", "troll", "reunion", "resolute", "midway", "enderbury", "casey", "knox", "cocos",
    ]

    private static let initials: Set<String> = [
        "uk", "uae", "nyc", "utc", "gmt", "cet", "cest", "eet", "eest", "est", "edt", "cst", "mst", "pst", "pdt", "jst",
    ]

    private static let others: [String: [String]] = [
        "America/New_York": ["new york city", "nyc", "boston", "washington", "washington dc", "miami", "atlanta", "philadelphia", "est", "edt", "eastern time"],
        "America/Chicago": ["texas", "dallas", "houston", "austin", "cst", "central time"],
        "America/Denver": ["colorado", "mst", "mountain time"],
        "America/Los_Angeles": ["california", "san francisco", "seattle", "san diego", "las vegas", "silicon valley", "pst", "pdt", "pacific time"],
        "Pacific/Honolulu": ["hawaii"],
        "America/Toronto": ["montreal", "ottawa"],
        "America/Sao_Paulo": ["rio de janeiro", "são paulo"],
        "America/Argentina/Buenos_Aires": ["argentina", "buenos aires"],
        "Europe/London": ["uk", "united kingdom", "england", "scotland", "wales", "edinburgh", "manchester"],
        "Etc/GMT": ["utc", "gmt"],
        "Europe/Dublin": ["ireland"],
        "Europe/Lisbon": ["porto"],
        "Europe/Paris": ["france", "cet", "cest"],
        "Europe/Berlin": ["germany", "munich", "hamburg", "frankfurt", "cologne"],
        "Europe/Madrid": ["barcelona"],
        "Europe/Rome": ["italy", "milan"],
        "Europe/Amsterdam": ["netherlands"],
        "Europe/Brussels": ["belgium"],
        "Europe/Zurich": ["switzerland", "geneva"],
        "Europe/Vienna": ["austria"],
        "Europe/Warsaw": ["poland", "krakow"],
        "Europe/Prague": ["czechia", "czech republic"],
        "Europe/Budapest": ["hungary"],
        "Europe/Stockholm": ["sweden"],
        "Europe/Oslo": ["norway"],
        "Europe/Copenhagen": ["denmark"],
        "Europe/Helsinki": ["finland"],
        "Europe/Athens": ["greece"],
        "Europe/Sofia": ["bulgaria", "plovdiv", "varna", "eet", "eest"],
        "Europe/Bucharest": ["romania"],
        "Europe/Belgrade": ["serbia"],
        "Europe/Istanbul": ["turkey", "türkiye", "ankara"],
        "Europe/Kiev": ["ukraine", "kyiv"],
        "Asia/Jerusalem": ["israel", "tel aviv"],
        "Africa/Cairo": ["egypt"],
        "Africa/Johannesburg": ["south africa", "cape town"],
        "Africa/Nairobi": ["kenya"],
        "Africa/Lagos": ["nigeria"],
        "Asia/Dubai": ["uae", "abu dhabi"],
        "Asia/Riyadh": ["saudi arabia"],
        "Asia/Karachi": ["pakistan"],
        "Asia/Kolkata": ["india", "delhi", "new delhi", "mumbai", "bangalore", "bengaluru", "chennai", "hyderabad", "kolkata"],
        "Asia/Dhaka": ["bangladesh"],
        "Asia/Bangkok": ["thailand"],
        "Asia/Ho_Chi_Minh": ["vietnam", "hanoi", "ho chi minh city"],
        "Asia/Shanghai": ["china", "beijing", "shenzhen"],
        "Asia/Taipei": ["taiwan"],
        "Asia/Manila": ["philippines"],
        "Asia/Seoul": ["korea", "south korea"],
        "Asia/Tokyo": ["japan", "osaka", "kyoto", "jst"],
        "Australia/Sydney": ["canberra"],
        "Pacific/Auckland": ["new zealand", "wellington"],
    ]
}
