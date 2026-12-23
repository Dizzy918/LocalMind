//
//  RoomyButtonStyle.swift
//  LocalMind
//
//  A plain button that can be clicked anywhere on it, and a little around it.
//  With `.plain` only what is drawn takes the click: between the icon and the
//  number of the versions button, right in its middle, nothing happened. And
//  a bare 11-point icon had to be hit exactly.
//

import SwiftUI

struct RoomyButtonStyle: ButtonStyle {
    /// How far around it a click still counts. The layout doesn't change.
    static let margin: CGFloat = 4

    func makeBody(configuration: Configuration) -> some View {
        Look(configuration: configuration)
    }

    private struct Look: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
                .contentShape(Rectangle().inset(by: -RoomyButtonStyle.margin))
        }
    }
}

extension ButtonStyle where Self == RoomyButtonStyle {
    static var roomy: RoomyButtonStyle { RoomyButtonStyle() }
}
