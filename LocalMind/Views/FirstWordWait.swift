//
//  FirstWordWait.swift
//  LocalMind
//
//  What an answer is waiting for before its first word. A model that has to
//  be loaded, or has a long document to read, can take a minute, and the
//  bouncing dots looked the same as when nothing was happening at all.
//

import SwiftUI

struct FirstWordWait: View {
    let generationService: ChatGenerationService
    let conversationID: UUID

    @State private var stage: Stage?

    /// Kept with the answer: this view's own count began again at 0 when
    /// another chat had been looked at.
    private var started: Date { generationService.live[conversationID]?.started ?? Date() }

    nonisolated enum Stage: Equatable {
        case preparing
        /// The server doesn't say what it's doing.
        case waiting
        case loading
        case reading

        func text(model: String?, seconds: Int) -> String {
            let name = model.map(Self.shortName) ?? "the model"
            let doing = switch self {
            case .preparing: "Getting your question ready"
            case .waiting: "Waiting for \(name)"
            case .loading: "Loading \(name)"
            case .reading: "Reading your message"
            }
            return "\(doing)… \(Self.elapsed(seconds))"
        }

        /// "google/gemma-3-12b" and "hf.co/someone/model:Q4" without where
        /// they come from.
        static func shortName(_ model: String) -> String {
            model.split(separator: "/").last.map(String.init) ?? model
        }

        static func elapsed(_ seconds: Int) -> String {
            seconds < 60 ? "\(seconds) s" : "\(seconds / 60) min \(seconds % 60) s"
        }
    }

    /// Most answers begin before there's anything to explain.
    private static let patience: Duration = .seconds(3)

    var body: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            TypingIndicator()
            if let place = generationService.live[conversationID]?.reading {
                HStack(spacing: AppTheme.Spacing.sm) {
                    ProgressView(value: Double(place.part - 1), total: Double(place.count)).frame(width: 90)
                    Text("Reading part \(place.part) of \(place.count)…").monospacedDigit()
                }
                .font(AppTheme.Typography.caption)
                .foregroundStyle(.secondary)
            } else if generationService.live[conversationID]?.writing != nil {
                Text("Planning the report…")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(.secondary)
            } else if let stage {
                TimelineView(.periodic(from: started, by: 1)) { context in
                    Text(stage.text(
                        model: generationService.live[conversationID]?.details.modelUsed,
                        seconds: max(0, Int(context.date.timeIntervalSince(started)))
                    ))
                    .monospacedDigit()
                }
                .font(AppTheme.Typography.caption)
                .foregroundStyle(.secondary)
                .transition(.opacity)
            }
        }
        .animation(AppTheme.Animations.quick, value: stage)
        .task(id: generationService.live[conversationID]?.asked == nil) { await follow() }
    }

    /// Under a report as it's written.
    struct Writing: View {
        let place: ChatGenerationService.WritingPlace

        var body: some View {
            HStack(spacing: AppTheme.Spacing.sm) {
                ProgressView(value: Double(max(place.section - 1, 0)), total: Double(max(place.count, 1))).frame(width: 90)
                Text("Writing part \(place.section) of \(place.count): \(place.title)").lineLimit(1).monospacedDigit()
            }
            .font(AppTheme.Typography.caption)
            .foregroundStyle(.secondary)
        }
    }

    private func follow() async {
        let waited = Duration.seconds(Date().timeIntervalSince(started))
        if waited < Self.patience { try? await Task.sleep(for: Self.patience - waited) }
        guard !Task.isCancelled else { return }
        guard generationService.live[conversationID]?.asked != nil else {
            stage = .preparing
            return
        }
        stage = .waiting
        // Told in a moment when it's loaded; otherwise it's being loaded.
        let loading = Task {
            try? await Task.sleep(for: .milliseconds(700))
            if !Task.isCancelled, stage == .waiting { stage = .loading }
        }
        let isLoaded = await generationService.waitUntilLoaded(conversationID)
        loading.cancel()
        guard !Task.isCancelled else { return }
        stage = isLoaded ? .reading : .waiting
    }
}
