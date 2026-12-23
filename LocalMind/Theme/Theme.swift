//
//  Theme.swift
//  LocalAIHelper
//
//  Created by Radoslav Slavov on 20.06.26.
//

import SwiftUI
import AppKit

/// Creates a Color that adapts to the drawing appearance. Uses
/// `bestMatch(from:)` instead of a direct name comparison so it handles
/// every dark variant macOS may report (darkAqua, accessibilityHighContrast
/// variants, etc.) — the previous `$0.name == .darkAqua` check missed those.
///
/// `lightContrast` and `darkContrast` take over when Increase Contrast is on
/// in System Settings, which used to change nothing here.
private func adaptiveColor(light: NSColor, dark: NSColor, lightContrast: NSColor? = nil, darkContrast: NSColor? = nil) -> Color {
    Color(nsColor: NSColor(name: nil) { appearance in
        let match = appearance.bestMatch(from: [.aqua, .darkAqua, .vibrantDark, .vibrantLight])
        let increased = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        switch match {
        case .darkAqua, .vibrantDark: return increased ? darkContrast ?? dark : dark
        default: return increased ? lightContrast ?? light : light
        }
    })
}

/// Central design system for LocalAIHelper
enum AppTheme {
    
    // MARK: - Colors
    
    enum Colors {
        // Backgrounds
        static let backgroundPrimary = adaptiveColor(light: .white, dark: .black)
        static let backgroundSecondary = adaptiveColor(light: NSColor(white: 0.95, alpha: 1.0), dark: NSColor(white: 0.05, alpha: 1.0))
        static let backgroundTertiary = adaptiveColor(light: NSColor(white: 0.92, alpha: 1.0), dark: NSColor(white: 0.08, alpha: 1.0))
        static let sidebarBackground = adaptiveColor(light: NSColor(white: 0.97, alpha: 1.0), dark: .black)

        // Accents
        static let accentPrimary = adaptiveColor(light: .black, dark: .white)
        /// What is written on the accent colours above and below. It was
        /// white in both themes, so in dark mode "Start Focus" and the
        /// profile letter were white on white.
        static let onAccent = adaptiveColor(light: .white, dark: .black)
        static let accentSecondary = adaptiveColor(light: NSColor(white: 0.3, alpha: 1.0), dark: NSColor(white: 0.7, alpha: 1.0))
        static let accentGreen = adaptiveColor(light: NSColor(white: 0.15, alpha: 1.0), dark: NSColor(white: 0.85, alpha: 1.0))
        static let accentOrange = adaptiveColor(light: NSColor(white: 0.4, alpha: 1.0), dark: NSColor(white: 0.6, alpha: 1.0))
        static let accentRed = adaptiveColor(light: NSColor(white: 0.41, alpha: 1.0), dark: NSColor(white: 0.58, alpha: 1.0))

        // Text. Each reads at 4.5:1 or better on every background above
        // (ThemeContrastTests); timestamps, captions and hints were as low
        // as 2.4:1 in light mode. Settings' own grey, lighter than any of
        // them in dark mode, counts too.
        static let textPrimary = adaptiveColor(light: .black, dark: .white)
        static let textSecondary = adaptiveColor(
            light: NSColor(white: 0.33, alpha: 1.0), dark: NSColor(white: 0.68, alpha: 1.0),
            lightContrast: NSColor(white: 0.2, alpha: 1.0), darkContrast: NSColor(white: 0.8, alpha: 1.0)
        )
        static let textTertiary = adaptiveColor(
            light: NSColor(white: 0.41, alpha: 1.0), dark: NSColor(white: 0.58, alpha: 1.0),
            lightContrast: NSColor(white: 0.28, alpha: 1.0), darkContrast: NSColor(white: 0.72, alpha: 1.0)
        )

        // Borders & Dividers
        static let border = adaptiveColor(
            light: NSColor(white: 0.0, alpha: 0.1), dark: NSColor(white: 1.0, alpha: 0.1),
            lightContrast: NSColor(white: 0.0, alpha: 0.5), darkContrast: NSColor(white: 1.0, alpha: 0.5)
        )
        static let divider = adaptiveColor(
            light: NSColor(white: 0.0, alpha: 0.08), dark: NSColor(white: 1.0, alpha: 0.08),
            lightContrast: NSColor(white: 0.0, alpha: 0.4), darkContrast: NSColor(white: 1.0, alpha: 0.4)
        )

        // Code blocks. Fixed black overlays read well on dark but turned the
        // light theme's header mid-gray, with gray text on it.
        static let codeBackground = adaptiveColor(light: NSColor(white: 0.0, alpha: 0.04), dark: NSColor(white: 0.0, alpha: 0.2))
        static let codeHeader = adaptiveColor(light: NSColor(white: 0.0, alpha: 0.07), dark: NSColor(white: 0.0, alpha: 0.4))

        // Interaction
        static let hover = adaptiveColor(light: NSColor(white: 0.0, alpha: 0.06), dark: NSColor(white: 1.0, alpha: 0.06))
        static let hoverSubtle = adaptiveColor(light: NSColor(white: 0.0, alpha: 0.03), dark: NSColor(white: 1.0, alpha: 0.03))

        // Gradients
        static let accentGradient = LinearGradient(
            colors: [accentPrimary, adaptiveColor(light: NSColor(white: 0.35, alpha: 1.0), dark: NSColor(white: 0.65, alpha: 1.0))],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )

        static let subtleGradient = LinearGradient(
            colors: [
                adaptiveColor(light: NSColor(white: 0.0, alpha: 0.04), dark: NSColor(white: 1.0, alpha: 0.06)),
                adaptiveColor(light: NSColor(white: 0.0, alpha: 0.01), dark: NSColor(white: 1.0, alpha: 0.02))
            ],
            startPoint: .top,
            endPoint: .bottom
        )

        // Status
        static let statusOnline = adaptiveColor(
            light: NSColor(srgbRed: 0, green: 0.47, blue: 0.2, alpha: 1),
            dark: NSColor(srgbRed: 0.2, green: 0.84, blue: 0.4, alpha: 1)
        )
        static let statusOffline = adaptiveColor(
            light: NSColor(srgbRed: 0.78, green: 0.13, blue: 0.13, alpha: 1),
            dark: NSColor(srgbRed: 0.95, green: 0.42, blue: 0.42, alpha: 1)
        )
        static let statusWarning = adaptiveColor(
            light: NSColor(srgbRed: 0.65, green: 0.3, blue: 0, alpha: 1),
            dark: NSColor(srgbRed: 1, green: 0.62, blue: 0.2, alpha: 1)
        )
        static let statusChecking = adaptiveColor(light: NSColor(white: 0.4, alpha: 1.0), dark: NSColor(white: 0.6, alpha: 1.0))
    }
    
    // MARK: - Typography
    
    enum Typography {
        static let largeTitle = Font.system(size: 28, weight: .bold, design: .rounded)
        static let title = Font.system(size: 20, weight: .semibold, design: .rounded)
        static let title2 = Font.system(size: 17, weight: .semibold, design: .rounded)
        static let headline = Font.system(size: 15, weight: .semibold)
        static let body = Font.system(size: 14, weight: .regular)
        static let callout = Font.system(size: 13, weight: .regular)
        static let caption = Font.system(size: 12, weight: .medium)
        static let captionSecondary = Font.system(size: 11, weight: .regular)
        static let code = Font.system(size: 13, weight: .regular, design: .monospaced)
    }
    
    // MARK: - Spacing
    
    enum Spacing {
        static let xxs: CGFloat = 2
        static let xs: CGFloat = 4
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 32
        static let xxxl: CGFloat = 48
    }
    
    // MARK: - Dimensions
    
    enum Dimensions {
        static let cornerRadiusSmall: CGFloat = 8
        static let cornerRadius: CGFloat = 12
        static let cornerRadiusLarge: CGFloat = 16
        static let cornerRadiusXL: CGFloat = 20
        
        static let sidebarWidth: CGFloat = 260
        static let sidebarMinWidth: CGFloat = 200
        static let sidebarMaxWidth: CGFloat = 320
        
        static let inputBarHeight: CGFloat = 52
        static let buttonHeight: CGFloat = 36
        static let iconSize: CGFloat = 20
        static let avatarSize: CGFloat = 32
        
        static let minWindowWidth: CGFloat = 900
        static let minWindowHeight: CGFloat = 600
    }
    
    // MARK: - Shadows
    
    enum Shadows {
        static let small = ShadowStyle(color: .black.opacity(0.15), radius: 4, x: 0, y: 2)
        static let medium = ShadowStyle(color: .black.opacity(0.2), radius: 8, x: 0, y: 4)
        static let large = ShadowStyle(color: .black.opacity(0.3), radius: 16, x: 0, y: 8)
        static let glow = ShadowStyle(color: Colors.accentPrimary.opacity(0.3), radius: 12, x: 0, y: 0)
    }
    
    // MARK: - Animation
    
    enum Animations {
        static let quick = Animation.easeOut(duration: 0.15)
        static let standard = Animation.easeInOut(duration: 0.25)
        static let smooth = Animation.easeInOut(duration: 0.35)
        static var spring: Animation { moving(.spring(response: 0.4, dampingFraction: 0.8)) }
        static var bouncy: Animation { moving(.spring(response: 0.35, dampingFraction: 0.6)) }

        /// For what slides or springs across the window. With Reduce Motion
        /// on it's simply there: the sidebar and tabs used to slide anyway.
        private static func moving(_ animation: Animation) -> Animation {
            NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? .linear(duration: 0.01) : animation
        }

        // MARK: Native-feel curves
        //
        // AppKit's own panel and sidebar reveals are critically damped — they
        // settle without overshoot. A bouncy spring on a large surface like a
        // sidebar reads as a toy; the wobble is very visible at 260pt of travel.
        // These three are tuned to match, and are deliberately separate from the
        // springs above so tightening one doesn't disturb existing callers.

        /// Sidebar drawer reveal. Critically damped — no overshoot on a surface
        /// this large.
        static var drawer: Animation { moving(.spring(response: 0.35, dampingFraction: 1.0)) }

        /// Tabs entering and leaving the strip. Slightly faster than the drawer:
        /// small surfaces read as sluggish at the same duration.
        static var tab: Animation { moving(.spring(response: 0.28, dampingFraction: 0.9)) }

        /// The active-tab highlight sliding between tabs. A touch of give here
        /// is the one place it flatters rather than distracts.
        static var tabHighlight: Animation { moving(.spring(response: 0.3, dampingFraction: 0.82)) }

        /// Crossfade when swapping the whole chat pane. Kept short — a long fade
        /// on a full-pane swap reads as lag, not polish.
        static let paneSwap = Animation.easeInOut(duration: 0.12)
    }
}

// MARK: - Shadow Helper

struct ShadowStyle {
    let color: Color
    let radius: CGFloat
    let x: CGFloat
    let y: CGFloat
}

extension View {
    func shadow(_ style: ShadowStyle) -> some View {
        self.shadow(color: style.color, radius: style.radius, x: style.x, y: style.y)
    }
}
