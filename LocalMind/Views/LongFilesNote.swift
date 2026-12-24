import SwiftUI

/// Under the files waiting in the message box when they're longer than the
/// model reads at once: have all of it read, or only what fits.
struct LongFilesNote: View {
    let warning: String
    let parts: Int
    @Binding var readsAll: Bool
    let addToDocuments: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            Label(
                readsAll
                    ? "All of it will be read, in about \(parts) parts, before the answer. That can take a few minutes."
                    : warning,
                systemImage: readsAll ? "text.book.closed" : "exclamationmark.triangle"
            )
            .foregroundStyle(AppTheme.Colors.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: AppTheme.Spacing.md) {
                Button(readsAll ? "Read Only What Fits" : "Read All of It") { readsAll.toggle() }
                if !readsAll, let addToDocuments {
                    Button("Add to Your Documents Instead", action: addToDocuments)
                }
            }
            .buttonStyle(.link)
        }
        .font(AppTheme.Typography.captionSecondary)
    }
}
