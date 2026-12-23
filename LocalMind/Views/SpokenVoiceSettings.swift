//
//  SpokenVoiceSettings.swift
//  LocalMind
//
//  Which voice reads answers aloud, and how fast. It was always the one
//  LocalMind picked, at one speed.
//

import AVFoundation
import SwiftUI

nonisolated enum SpokenVoice {
    static let voiceKey = "spokenVoiceID"
    static let rateKey = "spokenVoiceRate"
    static let standardRate = 0.5
    /// Beyond these it's a crawl, or can't be followed.
    static let rates = 0.35...0.65

    static func rate(defaults: UserDefaults = .standard) -> Float {
        guard let rate = defaults.object(forKey: rateKey) as? Double else { return Float(standardRate) }
        return Float(min(max(rate, rates.lowerBound), rates.upperBound))
    }

    /// nil when LocalMind chooses, or the voice has since been removed.
    static func chosen(defaults: UserDefaults = .standard) -> AVSpeechSynthesisVoice? {
        guard let id = defaults.string(forKey: voiceKey), !id.isEmpty else { return nil }
        return AVSpeechSynthesisVoice(identifier: id)
    }

    /// Whether a voice for `voiceLanguage` ("en-GB") reads text in `language`
    /// ("en"). An English voice doesn't read a German answer, chosen or not.
    static func reads(_ voiceLanguage: String, _ language: String) -> Bool {
        let voice = Locale.Language(identifier: voiceLanguage), text = Locale.Language(identifier: language)
        guard voice.languageCode == text.languageCode else { return false }
        // Text in zh-Hant isn't for a Mandarin voice of the mainland.
        guard let script = text.script else { return true }
        return Locale.Language(identifier: voice.maximalIdentifier).script == script
    }

    /// The voices in this Mac's languages, the best of each language first,
    /// without the joke ones.
    static func choices(languages: [String] = Locale.preferredLanguages) -> [AVSpeechSynthesisVoice] {
        let codes = languages.compactMap { Locale.Language(identifier: $0).languageCode?.identifier } + ["en"]
        let place = Dictionary(codes.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
        func rank(_ voice: AVSpeechSynthesisVoice) -> Int? {
            Locale.Language(identifier: voice.language).languageCode.flatMap { place[$0.identifier] }
        }
        return AVSpeechSynthesisVoice.speechVoices()
            .filter { rank($0) != nil && !$0.voiceTraits.contains(.isNoveltyVoice) }
            .sorted {
                let (first, second) = (rank($0) ?? 0, rank($1) ?? 0)
                if first != second { return first < second }
                if $0.quality != $1.quality { return $0.quality.rawValue > $1.quality.rawValue }
                return ($0.name, $0.language) < ($1.name, $1.language)
            }
    }

    /// "Samantha — English (United States)"
    static func name(of voice: AVSpeechSynthesisVoice) -> String {
        "\(voice.name) — \(Locale.current.localizedString(forIdentifier: voice.language) ?? voice.language)"
    }
}

struct SpokenVoiceSettings: View {
    @AppStorage(SpokenVoice.voiceKey) private var voiceID = ""
    @AppStorage(SpokenVoice.rateKey) private var rate = SpokenVoice.standardRate
    @State private var voices: [AVSpeechSynthesisVoice] = []
    @State private var synthesizer = AVSpeechSynthesizer()

    var body: some View {
        Picker("Voice", selection: $voiceID) {
            Text("Automatic").tag("")
            ForEach(voices, id: \.identifier) { voice in
                Text(SpokenVoice.name(of: voice)).tag(voice.identifier)
            }
            if !voiceID.isEmpty, !voices.contains(where: { $0.identifier == voiceID }) {
                Text(AVSpeechSynthesisVoice(identifier: voiceID).map(SpokenVoice.name) ?? "No longer installed").tag(voiceID)
            }
        }
        .help("Reads answers aloud. An answer in another language gets a voice for that one. More natural voices can be downloaded in System Settings → Accessibility.")
        // Asking for every voice takes a moment, and the tab shouldn't wait.
        .task { voices = await Task.detached { SpokenVoice.choices() }.value }

        LabeledContent("Speaking speed") {
            HStack(spacing: AppTheme.Spacing.sm) {
                Slider(value: $rate, in: SpokenVoice.rates, step: 0.025) {
                    Text("Speaking speed")
                } minimumValueLabel: {
                    Image(systemName: "tortoise").accessibilityLabel("Slower")
                } maximumValueLabel: {
                    Image(systemName: "hare").accessibilityLabel("Faster")
                }
                .labelsHidden()
                .frame(maxWidth: 220)
                Button("Play Sample", action: playSample)
                    .controlSize(.small)
            }
        }
    }

    private func playSample() {
        synthesizer.stopSpeaking(at: .immediate)
        let sample = AVSpeechUtterance(string: "This is how your answers will sound.")
        sample.rate = SpokenVoice.rate()
        sample.voice = SpokenVoice.chosen() ?? VoiceManager.voice(for: sample.speechString)
        synthesizer.speak(sample)
    }
}
