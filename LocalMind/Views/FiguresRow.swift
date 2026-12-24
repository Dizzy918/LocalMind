//
//  FiguresRow.swift
//  LocalMind
//
//  Under an answer, what LocalMind worked out for it: "15% of 80 = 12". The
//  model is handed the figures and may still misquote one, and nobody could
//  tell, since only the model saw them.
//

import SwiftUI

struct FiguresRow: View {
    let figures: [String]

    @State private var isOpen = false

    var body: some View {
        if let first = figures.first {
            Button { isOpen.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "equal.circle")
                        .accessibilityHidden(true)
                    Text(first)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if figures.count > 1 {
                        Text("+\(figures.count - 1)")
                            .foregroundStyle(AppTheme.Colors.textTertiary)
                            .layoutPriority(1)
                    }
                }
                .font(.system(size: 11))
                .foregroundStyle(AppTheme.Colors.textSecondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Worked out exactly by LocalMind, for the model to answer from")
            .accessibilityLabel("Worked out exactly: \(first)" + (figures.count > 1 ? ", and \(figures.count - 1) more" : ""))
            .accessibilityHint("Shows all that was worked out")
            .popover(isPresented: $isOpen, arrowEdge: .bottom) { details }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            Text("Worked out exactly by LocalMind")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(AppTheme.Colors.textPrimary)
            ForEach(figures, id: \.self) { figure in
                Text(figure)
                    .font(.system(size: 12))
                    .foregroundStyle(AppTheme.Colors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("The model was given this to answer from. If its answer says otherwise, trust this.")
                .font(.system(size: 11))
                .foregroundStyle(AppTheme.Colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .textSelection(.enabled)
        .padding(AppTheme.Spacing.md)
        .frame(width: 340, alignment: .leading)
    }
}
