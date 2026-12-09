//
//  AppIconMark.swift
//  LocalMind
//

import SwiftUI

/// The app's own icon, wherever the brand appears inside the app (the empty
/// chat, the sidebar header, About, onboarding, sign-in), so they always match
/// the Dock. Rendered by scripts/make-app-icon.swift.
struct AppIconMark: View {
    /// The icon's full canvas. macOS icons keep a margin around the tile, so
    /// the visible tile is about 80% of this.
    let size: CGFloat

    var body: some View {
        Image(nsImage: NSApplication.shared.applicationIconImage)
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
