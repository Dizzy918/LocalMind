import Observation
import SwiftUI

/// The colour of buttons, selections and one's own messages.
nonisolated enum AccentChoice: String, CaseIterable, Identifiable {
    case indigo, blue, teal, green, orange, rose, purple, graphite

    var id: String { rawValue }
    var displayName: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }

    /// For light and dark windows: as text, both read at 4.5:1 or better on
    /// every background (ThemeContrastTests).
    var hex: (light: UInt32, dark: UInt32) {
        switch self {
        case .indigo: (0x4338CA, 0xA5B4FC)
        case .blue: (0x1D4ED8, 0x93C5FD)
        case .teal: (0x0F5F59, 0x5EEAD4)
        case .green: (0x166534, 0x86EFAC)
        case .orange: (0x9A3412, 0xFDBA74)
        case .rose: (0xBE123C, 0xFDA4AF)
        case .purple: (0x7E22CE, 0xD8B4FE)
        case .graphite: (0x000000, 0xFFFFFF)
        }
    }

    /// For switches and default buttons in dark windows, where macOS writes
    /// in white on it.
    var darkControl: UInt32 {
        switch self {
        case .indigo: 0x6366F1
        case .blue: 0x2F74E8
        case .teal: 0x0B857A
        case .green: 0x15803D
        case .orange: 0xC2410C
        case .rose: 0xE11D48
        case .purple: 0x9333EA
        case .graphite: 0x6E6E73
        }
    }

    /// Where a gradient from it ends: a neighbour, not a fade to grey.
    var second: (light: UInt32, dark: UInt32) {
        switch self {
        case .indigo: (0x7C3AED, 0xC4B5FD)
        case .blue: (0x0369A1, 0x67E8F9)
        case .teal: (0x166534, 0x86EFAC)
        case .green: (0x0F766E, 0x5EEAD4)
        case .orange: (0xB91C1C, 0xFCA5A5)
        case .rose: (0xA21CAF, 0xF0ABFC)
        case .purple: (0xBE185D, 0xF9A8D4)
        case .graphite: (0x595959, 0xA6A6A6)
        }
    }
}

/// The theme picked in Settings → General. `AppTheme.Colors` reads it, and
/// since it's observed, every view that uses a colour is drawn again when
/// another one is picked.
@Observable
final class ThemeChoice {
    static let shared = ThemeChoice()
    static let accentKey = "accentColor"
    static let blackKey = "usesBlackBackground"

    var accent: AccentChoice {
        didSet {
            UserDefaults.standard.set(accent.rawValue, forKey: Self.accentKey)
            palette = Palette(accent: accent, isBlack: isBlack)
        }
    }

    /// Black instead of dark grey in dark mode, as it was before 1.0.
    var isBlack: Bool {
        didSet {
            UserDefaults.standard.set(isBlack, forKey: Self.blackKey)
            palette = Palette(accent: accent, isBlack: isBlack)
        }
    }

    /// Made once for each choice, not at every look.
    private(set) var palette: Palette

    private init() {
        let accent = UserDefaults.standard.string(forKey: Self.accentKey).flatMap(AccentChoice.init) ?? .indigo
        let isBlack = UserDefaults.standard.bool(forKey: Self.blackKey)
        self.accent = accent
        self.isBlack = isBlack
        palette = Palette(accent: accent, isBlack: isBlack)
    }

    struct Palette {
        let accent, gradientEnd, control: Color
        let primary, secondary, tertiary, sidebar: Color

        init(accent: AccentChoice, isBlack: Bool) {
            self.accent = adaptiveColor(light: NSColor(hex: accent.hex.light), dark: NSColor(hex: accent.hex.dark))
            gradientEnd = adaptiveColor(light: NSColor(hex: accent.second.light), dark: NSColor(hex: accent.second.dark))
            control = adaptiveColor(light: NSColor(hex: accent.hex.light), dark: NSColor(hex: accent.darkControl))
            primary = adaptiveColor(light: .white, dark: isBlack ? .black : NSColor(hex: 0x17171A))
            secondary = adaptiveColor(light: NSColor(hex: 0xF3F3F5), dark: NSColor(hex: isBlack ? 0x0D0D0D : 0x202024))
            tertiary = adaptiveColor(light: NSColor(hex: 0xEAEAED), dark: NSColor(hex: isBlack ? 0x141414 : 0x29292E))
            sidebar = adaptiveColor(light: NSColor(hex: 0xF7F7F9), dark: isBlack ? .black : NSColor(hex: 0x111113))
        }
    }
}

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(
            srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1
        )
    }
}

/// The colours to pick from, as System Settings shows them.
struct AccentPicker: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        LabeledContent("Color") {
            HStack(spacing: AppTheme.Spacing.sm) {
                ForEach(AccentChoice.allCases) { choice in
                    let isChosen = ThemeChoice.shared.accent == choice
                    Button {
                        ThemeChoice.shared.accent = choice
                    } label: {
                        Circle()
                            .fill(Color(nsColor: NSColor(hex: colorScheme == .dark ? choice.hex.dark : choice.hex.light)))
                            .frame(width: 18, height: 18)
                            .overlay {
                                if isChosen {
                                    Circle().strokeBorder(AppTheme.Colors.textPrimary, lineWidth: 2).padding(-4)
                                }
                            }
                            .padding(4)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help(choice.displayName)
                    .accessibilityLabel(choice.displayName)
                    .accessibilityAddTraits(isChosen ? .isSelected : [])
                }
            }
        }
    }
}
