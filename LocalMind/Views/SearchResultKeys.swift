//
//  SearchResultKeys.swift
//  LocalMind
//

import AppKit
import SwiftUI

/// ↑ and ↓ among a search's results while its field has the keyboard.
///
/// Heard before the window's own shortcuts: an open chat has both keys for
/// the messages sent in it, so the field never got them and neither did a
/// second shortcut on the same key.
struct SearchResultKeys: ViewModifier {
    /// Whether the field has the keyboard and there are results.
    let isOn: Bool
    /// -1 for ↑, 1 for ↓.
    let move: (Int) -> Void

    @State private var monitor: Any?

    func body(content: Content) -> some View {
        content
            .onChange(of: isOn, initial: true) { _, isOn in
                stop()
                if isOn { start() }
            }
            .onDisappear(perform: stop)
    }

    private func start() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Another window or a sheet can have the keyboard by now, and
            // the arrows choose among words while one is being composed.
            let keys = event.modifierFlags.intersection([.command, .option, .control, .shift])
            guard keys.isEmpty, let editor = event.window?.firstResponder as? NSTextView,
                  editor.isFieldEditor, !editor.hasMarkedText() else { return event }
            switch event.keyCode {
            case 126: move(-1)
            case 125: move(1)
            default: return event
            }
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    /// The result `step` rows from `id`, stopping at either end. With none
    /// chosen, or one that no longer matches, it counts from the first,
    /// which is the one Return opens.
    nonisolated static func result(from id: UUID?, in ids: [UUID], step: Int) -> UUID? {
        guard !ids.isEmpty else { return nil }
        let index = id.flatMap { ids.firstIndex(of: $0) } ?? 0
        return ids[min(max(index + step, 0), ids.count - 1)]
    }
}

/// The line round the result Return opens.
struct ReturnOpensOutline: ViewModifier {
    let isOn: Bool

    func body(content: Content) -> some View {
        content.overlay {
            if isOn {
                RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadiusSmall)
                    .strokeBorder(AppTheme.Colors.accentPrimary.opacity(0.6), lineWidth: 1.5)
                    .allowsHitTesting(false)
            }
        }
    }
}
