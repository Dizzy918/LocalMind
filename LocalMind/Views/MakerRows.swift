import SwiftUI

/// Something being made by the model, the same in every window that makes
/// something: how far it is, and a way out.
struct MakingRow: View {
    let text: String
    let stop: () -> Void

    var body: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            ProgressView().controlSize(.small)
            Text(text)
                .foregroundStyle(AppTheme.Colors.textSecondary)
                .lineLimit(1)
            Spacer()
            Button("Stop", action: stop).controlSize(.small)
        }
        .font(AppTheme.Typography.callout)
    }
}

/// Why nothing came of it. Trying again asks for the same thing: what was
/// typed is gone from the field by then, and a document would have to be
/// looked for again.
struct NotMadeRow: View {
    let failure: String
    var tryAgain: (() -> Void)?

    var body: some View {
        HStack(spacing: AppTheme.Spacing.md) {
            Label(failure, systemImage: "exclamationmark.triangle")
                .font(AppTheme.Typography.caption)
                .foregroundStyle(AppTheme.Colors.statusWarning)
                .fixedSize(horizontal: false, vertical: true)
            if let tryAgain { Button("Try Again", action: tryAgain).controlSize(.small) }
        }
    }
}
