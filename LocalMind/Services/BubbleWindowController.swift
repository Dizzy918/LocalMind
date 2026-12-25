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
            // Not a HUD window: that is dark whatever the app is set to.
            styleMask: [.nonactivatingPanel, .resizable, .titled, .closable, .fullSizeContentView],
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
        // The bubble has a Close button of its own, beside the others. The
        // title bar over it held only a second one.
        window.isMovableByWindowBackground = true
        window.standardWindowButton(.closeButton)?.isHidden = true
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
        let content = NSHostingView(rootView: rootView)
        // The height is set by `fit`. SwiftUI sizes a window whose content
        // view is its own, whatever its options say: a title bar's height too
        // tall, and downwards, so with each line of an answer the bubble
        // sank further behind the Dock. Inside a plain view it leaves the
        // window alone.
        content.sizingOptions = []
        let container = NSView(frame: NSRect(origin: .zero, size: window?.frame.size ?? .zero))
        content.frame = container.bounds
        content.autoresizingMask = [.width, .height]
        container.addSubview(content)
        window?.contentView = container
    }

    /// Makes the window as tall as what's in it. Its bottom edge stays where
    /// it is, so the field doesn't move while an answer grows above it.
    func fit(height: CGFloat) {
        guard let window, height > 0 else { return }
        // As it is before the limits below move it.
        var frame = window.frame
        window.minSize = NSSize(width: 420, height: height)
        window.maxSize = NSSize(width: 900, height: height)
        frame.size.height = height
        // Moved near the top by hand: it grows down from there.
        if let screen = window.screen?.visibleFrame, window.isVisible {
            frame.origin.y = max(screen.minY, min(frame.origin.y, screen.maxY - frame.height))
        }
        if frame != window.frame { window.setFrame(frame, display: true) }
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
        AnswerInserter.noteApp()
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
