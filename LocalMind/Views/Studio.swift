import SwiftUI

/// Everything that's made in a place of its own, one click from any chat.
/// Behind the File menu and ⌘K, most of it was never found.
struct StudioPanel: View {
    let choose: (Feature) -> Void

    private static let order = ["Today", "Notes", "Write", "Reader", "Mind Maps", "Plans", "Tables", "Mini Apps", "Podcasts", "Slides", "Reports", "Study", "Practice", "Proofread",
                                "Translate", "Compare Documents", "Meeting Notes"]

    /// `Feature.all` has what each one is and how it starts.
    static var features: [Feature] {
        let all = Feature.all
        return order.compactMap { title in all.first { $0.title == title } }
    }

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(112), spacing: AppTheme.Spacing.sm), count: 5), spacing: AppTheme.Spacing.sm) {
            ForEach(Array(Self.features.enumerated()), id: \.element.id) { index, feature in
                StudioTile(feature: feature, color: SeriesColor.at(index, colorScheme)) { choose(feature) }
            }
        }
        .padding(AppTheme.Spacing.md)
        .fixedSize()
    }

    @Environment(\.colorScheme) private var colorScheme
}

private struct StudioTile: View {
    let feature: Feature
    let color: Color
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: feature.symbol)
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(color)
                    .frame(width: 40, height: 40)
                    .background(color.opacity(isHovering ? 0.26 : 0.15), in: RoundedRectangle(cornerRadius: 11))
                Text(feature.title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(AppTheme.Colors.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(feature.shortcut ?? " ")
                    .font(.system(size: 10))
                    .foregroundStyle(AppTheme.Colors.textTertiary)
            }
            .padding(.vertical, AppTheme.Spacing.sm)
            .frame(maxWidth: .infinity)
            .background(isHovering ? AppTheme.Colors.hover : .clear, in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help(feature.text)
        .accessibilityLabel(feature.title)
    }
}

/// Shows the panel beside whatever it's put on, and starts what's chosen.
struct StudioPopover: ViewModifier {
    @Binding var isShown: Bool
    let edge: Edge
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    func body(content: Content) -> some View {
        content.popover(isPresented: $isShown, arrowEdge: edge) {
            StudioPanel { feature in
                isShown = false
                feature.begin(openWindow: openWindow, openSettings: openSettings)
            }
        }
    }
}

/// The studio among the tabs, where there may be no sidebar.
struct StudioButton: View {
    @State private var isShown = false

    var body: some View {
        HoverIconButton(systemName: "wand.and.stars", size: 13, hoverColor: AppTheme.Colors.accentPrimary, helpText: "Studio: notes, mind maps, podcasts…") {
            isShown = true
        }
        .modifier(StudioPopover(isShown: $isShown, edge: .bottom))
    }
}
