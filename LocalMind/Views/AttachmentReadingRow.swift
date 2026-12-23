//
//  AttachmentReadingRow.swift
//  LocalMind
//
//  The files still being read for the message in a chat's message box, each
//  with a button to call it off. A recording or a scan takes a while.
//

import SwiftUI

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
