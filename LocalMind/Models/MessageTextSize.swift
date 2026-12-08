//
//  MessageTextSize.swift
//  LocalMind
//
//  How large conversations are written: View → Bigger Text (⌘+), Smaller
//  Text (⌘−) and Actual Size (⌘0), or Settings → General. macOS doesn't
//  scale an app's fixed font sizes, so there was no way to read chats larger.
//

import SwiftUI

nonisolated enum MessageTextSize {
    static let storageKey = "messageTextSize"

    /// The body text's size, in points, at Actual Size.
    static let standard: Double = 14

    /// The sizes Bigger and Smaller step through.
    static let steps: [Double] = [11, 12, 13, 14, 15, 16, 18, 20, 22, 24]

    static var smallest: Double { steps.first ?? standard }
    static var largest: Double { steps.last ?? standard }

    /// A stored size held to the sizes on offer.
    static func clamped(_ size: Double) -> Double {
        min(max(size, smallest), largest)
    }

    static func bigger(than size: Double) -> Double {
        steps.first(where: { $0 > size }) ?? largest
    }

    static func smaller(than size: Double) -> Double {
        steps.last(where: { $0 < size }) ?? smallest
    }

    /// A size made for the standard body text, grown or shrunk with it and
    /// rounded to half a point.
    static func scaled(_ points: CGFloat, to size: Double) -> CGFloat {
        (points * CGFloat(clamped(size) / standard) * 2).rounded() / 2
    }
}

private nonisolated struct MessageTextSizeKey: EnvironmentKey {
    static let defaultValue: Double = MessageTextSize.standard
}

extension EnvironmentValues {
    /// The conversation text size, in points; see `MessageTextSize`.
    nonisolated var messageTextSize: Double {
        get { self[MessageTextSizeKey.self] }
        set { self[MessageTextSizeKey.self] = newValue }
    }
}
