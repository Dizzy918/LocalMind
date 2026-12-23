//
//  RecordingText.swift
//  LocalMind
//
//  What's said in a recording: a voice memo, a meeting, a lecture on video.
//  macOS 26 writes it down on the Mac itself, however long it is, so it can
//  be attached to a chat or searched like any other document.
//

import AVFoundation
import Foundation
import Speech

nonisolated enum RecordingText {
    static let extensions: Set<String> = [
        "m4a", "mp3", "wav", "aiff", "aif", "caf", "aac", "flac",
        "mp4", "m4v", "mov"
    ]

    static func isRecording(_ url: URL) -> Bool {
        extensions.contains(url.pathExtension.lowercased())
    }

    /// Whether this Mac can write recordings down.
    static var isAvailable: Bool {
        if #available(macOS 26, *) { return SpeechTranscriber.isAvailable }
        return false
    }

    /// Why nothing came of a recording.
    static var failureReason: String {
        isAvailable
            ? "LocalMind couldn’t make out any speech in it. It listens for the language set for dictation in Settings, and downloads that language from Apple the first time."
            : "Turning recordings into text needs macOS 26 and a Mac that can recognize speech by itself. Nothing is sent to a server for it."
    }

    /// A stretch of speech, in seconds from the start.
    struct Piece: Equatable, Sendable {
        let start: Double
        let end: Double
        let text: String
    }

    /// The pieces as paragraphs, each with the time it starts at, so an
    /// answer can say where in the recording something was said. A new one
    /// begins at a pause, or once one has gone on for a while.
    static func written(_ pieces: [Piece]) -> String {
        var paragraphs: [(start: Double, end: Double, text: String)] = []
        for piece in pieces {
            let text = piece.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            if let last = paragraphs.last, piece.start - last.end < 2, piece.start - last.start < 45 {
                paragraphs[paragraphs.count - 1].text += " " + text
                paragraphs[paragraphs.count - 1].end = piece.end
            } else {
                paragraphs.append((piece.start, piece.end, text))
            }
        }
        return paragraphs.map { "[\(clock($0.start))] \($0.text)" }.joined(separator: "\n\n")
    }

    /// "4:05", or "1:04:05" past the hour.
    static func clock(_ seconds: Double) -> String {
        let whole = seconds.isFinite ? max(0, Int(seconds)) : 0
        let (hours, minutes, rest) = (whole / 3600, whole / 60 % 60, whole % 60)
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
    }

    /// The text of the recording at `url`; nil when it can't be had.
    @concurrent
    static func text(of url: URL, progress: (@Sendable (Double) -> Void)? = nil) async -> String? {
        guard #available(macOS 26, *), SpeechTranscriber.isAvailable else { return nil }
        var soundtrack: URL?
        defer { if let soundtrack { try? FileManager.default.removeItem(at: soundtrack) } }
        do {
            let file: AVAudioFile
            if let opened = try? AVAudioFile(forReading: url) {
                file = opened
            } else {
                // A video: its sound on its own.
                let copy = try await self.soundtrack(of: url)
                soundtrack = copy
                file = try AVAudioFile(forReading: copy)
            }
            let text = written(try await pieces(in: file, progress: progress))
            return text.isEmpty || Task.isCancelled ? nil : text
        } catch {
            return nil
        }
    }

    private static func soundtrack(of video: URL) async throws -> URL {
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).m4a")
        guard let export = AVAssetExportSession(asset: AVURLAsset(url: video), presetName: AVAssetExportPresetAppleM4A) else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        do {
            try await export.export(to: copy, as: .m4a)
        } catch {
            try? FileManager.default.removeItem(at: copy)
            throw error
        }
        return copy
    }

    @available(macOS 26, *)
    private static func pieces(in file: AVAudioFile, progress: (@Sendable (Double) -> Void)?) async throws -> [Piece] {
        let length = Double(file.length) / file.processingFormat.sampleRate
        let supported = await SpeechTranscriber.supportedLocales
        let language = DictationLanguage.resolve(
            chosen: UserDefaults.standard.string(forKey: DictationLanguage.key) ?? "",
            preferred: Locale.preferredLanguages,
            supported: supported.map(\.identifier)
        )
        guard let locale = supported.first(where: { DictationLanguage.standard($0.identifier) == language }) else { return [] }
        let transcriber = SpeechTranscriber(
            locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange]
        )
        if let download = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await download.downloadAndInstall()
        }

        let analyzer = SpeechAnalyzer(modules: [transcriber])
        // Read while it's written: the results come as it goes along.
        async let heard = transcriber.results.reduce(into: [Piece]()) { pieces, result in
            pieces.append(Piece(
                start: result.range.start.seconds, end: result.range.end.seconds, text: String(result.text.characters)
            ))
            if length > 0 { progress?(min(1, result.range.end.seconds / length)) }
        }
        do {
            // Called off, it stops there: an hour's recording kept the Mac
            // busy for something nobody wanted any more.
            try await withTaskCancellationHandler {
                if let end = try await analyzer.analyzeSequence(from: file) {
                    try await analyzer.finalizeAndFinish(through: end)
                } else {
                    await analyzer.cancelAndFinishNow()
                }
            } onCancel: {
                Task { await analyzer.cancelAndFinishNow() }
            }
        } catch {
            // Or the results are waited for, for good.
            await analyzer.cancelAndFinishNow()
            throw error
        }
        return try await heard
    }
}
