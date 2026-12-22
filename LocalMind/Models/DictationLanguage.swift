import Foundation

/// Which language dictation listens for.
///
/// It used to be `Locale.current`'s, which is the language the app is shown
/// in, not the person's: LocalMind is in English, so a Mac set to German was
/// listened to in English.
nonisolated enum DictationLanguage {
    /// A supported identifier such as "de-DE"; empty for automatic.
    static let key = "dictationLanguage"
    static let fallback = "en-US"

    /// The identifier to recognise speech in: the chosen one, or else the
    /// first of the Mac's languages that can be recognised.
    static func resolve(chosen: String, preferred: [String], supported: [String]) -> String {
        let known = supported.map(standard)
        if known.contains(standard(chosen)) { return standard(chosen) }
        for language in preferred.map(standard) {
            if let match = match(for: language, in: known) { return match }
        }
        return fallback
    }

    /// The same language in the same script, as spoken in its main country:
    /// "de-BG", German in Bulgaria, is listened to as in Germany.
    private static func match(for language: String, in known: [String]) -> String? {
        if known.contains(language) { return language }
        let wanted = fullForm(of: language)
        let candidates = known.filter {
            let other = fullForm(of: $0)
            return other.languageCode == wanted.languageCode && other.script == wanted.script
        }
        let code = wanted.languageCode?.identifier ?? ""
        let mainRegion = fullForm(of: [code, wanted.script?.identifier ?? ""].joined(separator: "-")).region
        return candidates.first { fullForm(of: $0).region == mainRegion } ?? candidates.sorted().first
    }

    /// "de" as "de-Latn-DE", with the script and country filled in.
    private static func fullForm(of identifier: String) -> Locale.Language {
        Locale.Language(identifier: Locale.Language(identifier: identifier).maximalIdentifier)
    }

    static func standard(_ identifier: String) -> String {
        identifier.replacingOccurrences(of: "_", with: "-")
    }

    /// "German (Germany)", in the app's language.
    static func name(of identifier: String) -> String {
        Locale.current.localizedString(forIdentifier: identifier) ?? identifier
    }
}
