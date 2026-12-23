//
//  AttachmentReadingRow.swift
//  LocalMind
//
//  The files still being read for the message in a chat's message box, each
//  with a button to call it off. A recording or a scan takes a while.
//

import SwiftUI

/// What's being read for the message in one chat's message box. Kept apart
/// from the chat's view: a long recording takes minutes, and looking at
/// another chat meanwhile threw it away.
@MainActor @Observable
final class AttachmentReadings {
    /// A file, folder or page being read for the message.
    struct Reading: Identifiable {
        let id: UUID
        let name: String
        let isRecording: Bool
        let task: Task<Void, Never>
        /// How much of it is done, once that's known.
        var fraction: Double?

        var label: String {
            let doing = (isRecording ? "Listening to " : "Reading ") + name + "…"
            guard let fraction else { return doing }
            return doing + " " + fraction.formatted(.percent.precision(.fractionLength(0)))
        }
    }

    private(set) var waiting: [Reading] = []
    /// Read, and not with the message yet.
    private(set) var arrived: [ComposerAttachment] = []
    /// The message was sent while its files were still being read.
    var sendsWhenRead = false
    /// Goes up when one is done, whatever came of it.
    private(set) var finished = 0

    private static var chats: [UUID: AttachmentReadings] = [:]

    static func of(_ conversationID: UUID) -> AttachmentReadings {
        if let known = chats[conversationID] { return known }
        let new = AttachmentReadings()
        chats[conversationID] = new
        return new
    }

    /// Does `work`, which reads something for the message. It says whether
    /// that came through; if not, a message that was waiting for it stays in
    /// the box. It's given what to tell how far it has got, from 0 to 1.
    func read(_ name: String, isRecording: Bool = false, _ work: @escaping @MainActor (_ progress: @escaping @Sendable (Double) -> Void) async -> Bool) {
        let id = UUID()
        let task = Task { @MainActor in
            let cameThrough = await work { fraction in
                Task { @MainActor in
                    guard let index = self.waiting.firstIndex(where: { $0.id == id }) else { return }
                    self.waiting[index].fraction = max(fraction, self.waiting[index].fraction ?? 0)
                }
            }
            guard let index = waiting.firstIndex(where: { $0.id == id }) else {
                // Called off meanwhile. A chip that was on its way to the
                // knowledge base comes back.
                if !arrived.isEmpty { finished += 1 }
                return
            }
            waiting.remove(at: index)
            if !cameThrough { sendsWhenRead = false }
            finished += 1
        }
        waiting.append(Reading(id: id, name: name, isRecording: isRecording, task: task))
    }

    func add(_ attachment: ComposerAttachment) {
        arrived = ComposerAttachment.adding(attachment, to: arrived)
    }

    /// What has been read, to put with the message.
    func takeArrived() -> [ComposerAttachment] {
        defer { arrived = [] }
        return arrived
    }

    func callOff(_ reading: Reading) {
        reading.task.cancel()
        waiting.removeAll { $0.id == reading.id }
        sendsWhenRead = false
    }
}

struct AttachmentReadingRow: View {
    let readings: AttachmentReadings
    /// Something is done: time to take what arrived.
    let settle: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            if !readings.waiting.isEmpty { rows }
        }
        .onChange(of: readings.finished, initial: true) {
            // Once the chat just opened has its own draft back.
            Task { @MainActor in settle() }
        }
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            ForEach(readings.waiting) { reading in
                HStack(spacing: AppTheme.Spacing.sm) {
                    ProgressView().controlSize(.small)
                    Text(reading.label)
                        .font(AppTheme.Typography.caption.monospacedDigit())
                        .foregroundStyle(AppTheme.Colors.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button { readings.callOff(reading) } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(AppTheme.Colors.textTertiary)
                    }
                    .buttonStyle(.plain)
                    .help("Stop reading it")
                    .accessibilityLabel("Stop reading \(reading.name)")
                    Spacer(minLength: 0)
                }
            }
            if readings.sendsWhenRead {
                Text("Your message goes as soon as that’s done.")
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(AppTheme.Colors.textTertiary)
            }
        }
        .padding(.horizontal, AppTheme.Spacing.md)
        .padding(.top, AppTheme.Spacing.md)
    }
}
