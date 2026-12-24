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
    static func results(in text: String, after earlier: [String] = [], now: Date = Date(), here: TimeZone = .current) -> [String] {
        let own = results(asked: text, now: now, here: here)
        guard own.isEmpty, let language = language(of: earlier.suffix(4)), isFewWords(text) else { return own }
        // "And in London?"
        let words = MonthNames.folded(text).split { !$0.isLetter }.map(String.init)
        let places = language == "en" ? places(in: text) : placesElsewhere(in: words, language: language)
        return places.isEmpty ? [] : answer(places, now: now, here: here)
    }

    private static func isFewWords(_ text: String) -> Bool { text.count <= 80 && text.split(whereSeparator: \.isWhitespace).count <= 6 }

    /// The language the time was last asked in, if it is what the last
    /// questions were about.
    private static func language(of earlier: ArraySlice<String>) -> String? {
        guard let last = earlier.last, last.count <= 400 else { return nil }
        if matches(asksForTime, last) { return "en" }
        let folded = MonthNames.folded(last)
        if let asked = asking.first(where: { folded.range(of: ask($0.pattern), options: .regularExpression) != nil }) { return asked.language }
        return isFewWords(last) ? language(of: earlier.dropLast()) : nil
    }

    private static func answer(_ places: [(name: String, zone: TimeZone)], now: Date, here: TimeZone) -> [String] {
        ["It is now \(time(now, in: here)) where I am"] + places.prefix(4).map { "\(time(now, in: $0.zone)) in \($0.name)" }
    }

    private static func results(asked text: String, now: Date, here: TimeZone) -> [String] {
        guard text.count <= 400 else { return [] }
        guard matches(asksForTime, text) else { return resultsElsewhere(in: text, now: now, here: here) }
        let places = places(in: text)
        guard !places.isEmpty || matches(asksForTimeNow, text) else { return [] }
        return answer(places, now: now, here: here)
    }

    // MARK: - In other languages

    /// How each asks for the time, after which come a place or nothing.
    private static let asking: [(language: String, pattern: String)] = [
        ("bg", "колко е часът|колко е часа|колко часа е"), ("ru", "который час|который сейчас час|сколько сейчас времени|какое время"),
        ("uk", "котра година|котра зараз година"), ("sr", "колико је сати"), ("hr", "koliko je sati"),
        ("de", "wie spät ist es|wie viel uhr ist es|wieviel uhr ist es"), ("fr", "quelle heure est-il|quelle heure il est|il est quelle heure"),
        ("es", "qué hora es|que hora es"), ("it", "che ore sono|che ora è|che ora e"), ("pt", "que horas são|que horas sao"),
        ("nl", "hoe laat is het"), ("pl", "która jest godzina|która godzina"), ("cs", "kolik je hodin"), ("ro", "cât este ceasul|cât e ceasul|cât e ora|ce oră este"),
        ("tr", "saat kaç"), ("sv", "vad är klockan|hur mycket är klockan"), ("da", "hvad er klokken"), ("nb", "hva er klokken|hva er klokka"),
        ("el", "τι ώρα είναι"), ("hu", "hány óra van|mennyi az idő"), ("fi", "paljonko kello on|mitä kello on"),
    ]

    private static func ask(_ pattern: String) -> String { "(?<!\\p{L})(?:" + MonthNames.folded(pattern) + ")(?!\\p{L})" }

    /// "Колко е часът в Токио?"
    private static func resultsElsewhere(in text: String, now: Date, here: TimeZone) -> [String] {
        let text = MonthNames.folded(text)
        for (language, pattern) in asking {
            // "Сколько времени" is also how long something takes.
            let bare = language == "ru" ? "|" + MonthNames.folded("сколько времени") + "(?=\\s*[?!.]*\\s*$|\\s(?:в|сейчас|на)\\s)" : ""
            guard let asked = text.range(of: ask(pattern) + bare, options: .regularExpression) else { continue }
            let rest = text.replacingCharacters(in: asked, with: " ")
            let words = rest.split { !$0.isLetter }.map(String.init)
            let places = placesElsewhere(in: words, language: language)
            // A place it doesn't know is left to the model: the time here
            // isn't the answer.
            let isHereAndNow = words.allSatisfy(nowWords.contains)
            guard !places.isEmpty || isHereAndNow else { return [] }
            return answer(places, now: now, here: here)
        }
        return []
    }

    private static let nowWords = Set([
        "сега", "сейчас", "зараз", "сада", "sada", "jetzt", "gerade", "maintenant", "ahora", "adesso", "agora", "nu", "teraz", "teď", "acum", "şimdi", "τώρα",
        "most", "nyt", "моля", "bitte", "por", "favor", "la", "здравей", "привет", "hallo",
    ].map(MonthNames.folded))

    /// The places named, by their names in that language: "Токио", and
    /// "Москве" for Москва, whose end changes in a sentence.
    private static func placesElsewhere(in words: [String], language: String) -> [(name: String, zone: TimeZone)] {
        let names = placeNames(in: language)
        let changesEnds = ["ru", "uk", "sr", "hr", "pl", "cs", "el", "hu", "fi", "tr"].contains(language)
        var found: [(name: String, zone: TimeZone)] = []
        var index = 0
        while index < words.count {
            var taken = 1
            for length in stride(from: min(3, words.count - index), through: 1, by: -1) {
                let said = words[index..<index + length].joined(separator: " ")
                var match = names[said]
                if match == nil, changesEnds, said.count >= 4 {
                    match = names.filter { name, _ in
                        name.count >= 4 && abs(name.count - said.count) <= 2 && name.commonPrefix(with: said).count >= max(4, name.count - 1)
                    }.min { $0.key < $1.key }?.value
                }
                guard let match else { continue }
                if !found.contains(where: { $0.name == match.name }) { found.append(match) }
                taken = length
                break
            }
            index += taken
        }
        return found
    }

    /// Cities, and countries that keep a single time, by the system's names
    /// for them in a language, with their English ones for the model.
    private static func placeNames(in language: String) -> [String: (name: String, zone: TimeZone)] {
        let there = Locale(identifier: language), english = Locale(identifier: "en")
        let now = Date()
        var style = Date.FormatStyle(locale: there).timeZone(.exemplarLocation)
        var result: [String: (name: String, zone: TimeZone)] = [:]
        for (name, zone) in zones where !initials.contains(name) { result[MonthNames.folded(name)] = (name.capitalized, zone) }
        for identifier in TimeZone.knownTimeZoneIdentifiers {
            guard let zone = TimeZone(identifier: identifier), let city = identifier.split(separator: "/").last, identifier.contains("/") else { continue }
            let name = city.replacingOccurrences(of: "_", with: " ")
            guard !everyday.contains(name.lowercased()) else { continue }
            style.timeZone = zone
            let local = MonthNames.folded(now.formatted(style)).split { !$0.isLetter }.joined(separator: " ")
            if local.count >= 3, result[local] == nil { result[local] = (name, zone) }
        }
        for region in Locale.Region.isoRegions {
            guard let name = english.localizedString(forRegionCode: region.identifier), let zone = zones[name.lowercased()],
                  let local = there.localizedString(forRegionCode: region.identifier) else { continue }
            result[MonthNames.folded(local).split { !$0.isLetter }.joined(separator: " ")] = (name, zone)
        }
        return result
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
