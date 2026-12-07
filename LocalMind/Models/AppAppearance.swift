//
//  AppAppearance.swift
//  LocalMind
//

import SwiftUI

/// Whether the app follows macOS or is held Light or Dark.
///
/// Stored as two keys so installs from before "Match System" existed keep
/// their choice: `matchSystemAppearance` wins when it's on, and otherwise
/// `isDarkMode` picks Light or Dark.
nonisolated enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark

    static let matchSystemKey = "matchSystemAppearance"
    static let darkModeKey = "isDarkMode"

    var id: String { rawValue }

    init(matchSystem: Bool, isDarkMode: Bool) {
        if matchSystem {
            self = .system
        } else {
            self = isDarkMode ? .dark : .light
        }
    }

    var displayName: String {
        switch self {
        case .system: return "Match System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    /// The scheme to ask SwiftUI for; nil leaves it to macOS.
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    /// The values to store for this choice. Choosing "Match System" keeps
    /// the current Light/Dark value, so it comes back if the user turns
    /// matching off again.
    func storedValues(currentDarkMode: Bool) -> (matchSystem: Bool, isDarkMode: Bool) {
        switch self {
        case .system: return (true, currentDarkMode)
        case .light: return (false, false)
        case .dark: return (false, true)
        }
    }

    /// What the quick sun/moon buttons switch to: the opposite of what's on
    /// screen. From "Match System" that means holding the other appearance.
    static func opposite(of shown: ColorScheme) -> AppAppearance {
        shown == .dark ? .light : .dark
    }
}
