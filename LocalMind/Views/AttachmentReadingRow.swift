//
//  AttachmentReadingRow.swift
//  LocalMind
//
//  The files still being read for the message in a chat's message box, each
//  with a button to call it off. A recording or a scan takes a while.
//

import SwiftUI

/// A file, folder or page being read for the message.
struct AttachmentReading: Identifiable {
    let id: UUID
    let name: String
    let isRecording: Bool
    let isForKnowledgeBase: Bool
    let task: Task<Void, Never>
}

struct AttachmentReadingRow: View {
    let readings: [AttachmentReading]
    /// Return was pressed already: the message goes once they're read.
    let isMessageWaiting: Bool
    let callOff: (AttachmentReading) -> Void

    var body: some View {
        if !readings.isEmpty {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                ForEach(readings) { reading in
                    HStack(spacing: AppTheme.Spacing.sm) {
                        ProgressView().controlSize(.small)
                        Text(reading.isRecording ? "Listening to \(reading.name)…" : "Reading \(reading.name)…")
                            .font(AppTheme.Typography.caption)
                            .foregroundStyle(AppTheme.Colors.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button { callOff(reading) } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(AppTheme.Colors.textTertiary)
                        }
                        .buttonStyle(.plain)
                        .help("Don’t attach it")
                        .accessibilityLabel("Don’t attach \(reading.name)")
                        Spacer(minLength: 0)
                    }
                }
                if isMessageWaiting {
                    Text("Your message goes as soon as that’s done.")
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(AppTheme.Colors.textTertiary)
                }
            }
            .padding(.horizontal, AppTheme.Spacing.md)
            .padding(.top, AppTheme.Spacing.md)
        }
    }
}
