//
//  BubbleWindowController.swift
//  LocalMind
//
//  Created by Radoslav Slavov on 23.06.26.
//

import AppKit
import SwiftUI

class BubbleWindowController: NSWindowController {
    static let shared = BubbleWindowController()

    init() {
        let window = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
            styleMask: [.nonactivatingPanel, .hudWindow, .resizable, .titled, .closable],
            backing: .buffered,
            defer: false
        )

        window.isFloatingPanel = true
        window.hidesOnDeactivate = false
        window.becomesKeyOnlyIfNeeded = false
        let alwaysOnTop = UserDefaults.standard.bool(forKey: "bubbleWindowAlwaysOnTop")
        window.level = alwaysOnTop ? .floating : .normal
        // .transient + .ignoresCycle keep this out of the Cmd+Tab app switcher.
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true

        super.init(window: window)
    }

    /// Opens on the display the pointer is on, like Spotlight. `NSScreen.main`
    /// isn't necessarily the display in use when the hotkey is pressed from
    /// another app, so the bubble could appear on the other monitor.
    private func positionAtBottom() {
        let pointer = NSEvent.mouseLocation
        guard let window = window,
              let screen = NSScreen.screens.first(where: { NSMouseInRect(pointer, $0.frame, false) }) ?? NSScreen.main
        else { return }
        let screenRect = screen.visibleFrame
        let x = screenRect.midX - (window.frame.width / 2)
        let y = screenRect.minY + 80
        window.setFrameOrigin(NSPoint(x: x, y: y))
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    func setup(aiManager: AIServiceManager, dataStore: DataStore, generationService: ChatGenerationService, profileStore: ProfileStore) {
        let rootView = BubbleView(
            aiManager: aiManager,
            dataStore: dataStore,
            generationService: generationService,
            profileStore: profileStore,
            onClose: { [weak self] in
                self?.hide()
            }
        )
        window?.contentView = NSHostingView(rootView: rootView)
    }
    
    /// Hides the bubble when it's in front, summons it otherwise. This asks
    /// the window rather than keeping a flag: closing the panel with its close
    /// button or ⌘W left the flag set, so the next hotkey press did nothing.
    /// A bubble left behind another app's windows comes forward instead of
    /// disappearing.
    func toggle() {
        if let window, window.isVisible, window.isKeyWindow {
            hide()
        } else {
            show()
        }
    }

    func show() {
        if window?.isVisible != true { positionAtBottom() }
        window?.orderFrontRegardless()
        window?.makeKey()
        NotificationCenter.default.post(name: .bubbleDidShow, object: nil)
    }

    /// The chat the bubble has open, kept by its view.
    var conversationID: UUID?

    /// Whether that chat is in front of the user: open here, and not behind
    /// another app's window.
    func isShowing(_ id: UUID) -> Bool {
        guard id == conversationID, let window else { return false }
        return window.isVisible && window.occlusionState.contains(.visible)
    }

    func hide() {
        window?.orderOut(nil)
    }
    
    func updateWindowLevel() {
        let alwaysOnTop = UserDefaults.standard.bool(forKey: "bubbleWindowAlwaysOnTop")
        window?.level = alwaysOnTop ? .floating : .normal
    }
}
