//
//  ThemeContrastTests.swift
//  LocalMindTests
//
//  The app's own text colours against its own backgrounds, light and dark,
//  measured the way WCAG does: 4.5:1 is the least for text this size.
//

import AppKit
import SwiftUI
import XCTest
@testable import LocalMind

@MainActor
final class ThemeContrastTests: XCTestCase {

    private func luminance(_ color: Color, in appearance: NSAppearance) throws -> Double {
        var resolved: NSColor?
        appearance.performAsCurrentDrawingAppearance {
            resolved = NSColor(color).usingColorSpace(.sRGB)
        }
        let color = try XCTUnwrap(resolved)
        func linear(_ value: CGFloat) -> Double {
            let channel = Double(value)
            return channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        let red = 0.2126 * linear(color.redComponent)
        let green = 0.7152 * linear(color.greenComponent)
        let blue = 0.0722 * linear(color.blueComponent)
        return red + green + blue
    }

    /// With every colour that can be picked, on grey and on black.
    private func withEveryTheme(_ check: (String) throws -> Void) rethrows {
        let theme = ThemeChoice.shared
        let (accent, isBlack) = (theme.accent, theme.isBlack)
        defer { (theme.accent, theme.isBlack) = (accent, isBlack) }
        for choice in AccentChoice.allCases {
            for black in [false, true] {
                (theme.accent, theme.isBlack) = (choice, black)
                try check("\(choice.rawValue), \(black ? "black" : "grey")")
            }
        }
    }

    func testTextIsReadableOnEveryBackground() throws {
        try withEveryTheme(checkTexts)
    }

    private func checkTexts(theme: String) throws {
        typealias Colors = AppTheme.Colors
        let texts: [(String, Color)] = [
            ("primary", Colors.textPrimary), ("accent", Colors.accentPrimary), ("secondary", Colors.textSecondary), ("tertiary", Colors.textTertiary),
            ("red", Colors.accentRed), ("orange", Colors.accentOrange), ("green", Colors.accentGreen),
            ("online", Colors.statusOnline), ("offline", Colors.statusOffline), ("warning", Colors.statusWarning)
        ]
        let backgrounds: [(String, Color)] = [
            ("primary", Colors.backgroundPrimary), ("secondary", Colors.backgroundSecondary),
            ("tertiary", Colors.backgroundTertiary), ("sidebar", Colors.sidebarBackground),
            // macOS's own, behind the groups in the Settings window.
            ("settings", Color(nsColor: NSColor(name: nil) { appearance in
                NSColor(white: appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? 0.16 : 0.93, alpha: 1)
            }))
        ]
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try XCTUnwrap(NSAppearance(named: name))
            for (textName, text) in texts {
                for (backgroundName, background) in backgrounds {
                    let first = try luminance(text, in: appearance)
                    let second = try luminance(background, in: appearance)
                    let ratio = (max(first, second) + 0.05) / (min(first, second) + 0.05)
                    XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(textName) text on \(backgroundName) in \(name.rawValue), \(theme)")
                }
            }
        }
    }

    /// The selected Settings tab, switches and links take the asset
    /// catalog's accent, which was white in the light theme too.
    func testTheAccentShowsInBothThemesAndCanBeWrittenOn() throws {
        try withEveryTheme(checkAccents)
    }

    private func checkAccents(theme: String) throws {
        typealias Colors = AppTheme.Colors
        let pairs: [(String, Color, Color)] = [
            ("system accent on the window", Color("AccentColor"), Colors.backgroundPrimary),
            ("text on the accent", Colors.onAccent, Colors.accentPrimary),
            ("text on the stop button", Colors.onAccent, Colors.accentRed)
        ]
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try XCTUnwrap(NSAppearance(named: name))
            for (what, front, back) in pairs {
                let first = try luminance(front, in: appearance)
                let second = try luminance(back, in: appearance)
                let ratio = (max(first, second) + 0.05) / (min(first, second) + 0.05)
                XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(what) in \(name.rawValue), \(theme)")
            }
        }
    }

    func testTheWeekdayMenuStartsWithTheMacsOwnFirstDay() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_GB")
        calendar.firstWeekday = 2
        let mondayFirst = ScheduledRunEditorView.weekdayNames(calendar: calendar)
        XCTAssertEqual(mondayFirst.map(\.number), [2, 3, 4, 5, 6, 7, 1])
        XCTAssertEqual(mondayFirst.first?.name, "Monday")
        XCTAssertEqual(mondayFirst.last?.name, "Sunday")

        calendar.firstWeekday = 1
        XCTAssertEqual(ScheduledRunEditorView.weekdayNames(calendar: calendar).map(\.number), Array(1...7))
    }
}
