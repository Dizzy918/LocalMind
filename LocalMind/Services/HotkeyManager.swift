//
//  HotkeyManager.swift
//  LocalMind
//

import AppKit
import Carbon

final class HotkeyManager {
    static let shared = HotkeyManager()

    var onHotkeyPressed: (() -> Void)?

    private var hotKeyRef: EventHotKeyRef?
    private var eventHandler: EventHandlerRef?
    /// Whether the shortcut should be live. Tracked apart from `hotKeyRef`,
    /// which stays nil when macOS refused the combination: changing the
    /// shortcut after a refusal used to leave it unregistered for good.
    private var isEnabled = false

    private static let keyCodeDefaultsKey = "hotkey.keyCode"
    private static let modifiersDefaultsKey = "hotkey.modifiers"
    static let defaultKeyCode: UInt32 = 49     // Space
    static let defaultModifiers: UInt32 = UInt32(optionKey)

    private init() {}

    // A stored 0 is a real value — key code 0 is A, and an F-key needs no
    // modifiers — so absence, not zero, means "use the default". ⌥A used to
    // be saved and then read back as ⌥ Space.
    var currentKeyCode: UInt32 {
        (UserDefaults.standard.object(forKey: Self.keyCodeDefaultsKey) as? Int).map(UInt32.init) ?? Self.defaultKeyCode
    }

    var currentModifiers: UInt32 {
        (UserDefaults.standard.object(forKey: Self.modifiersDefaultsKey) as? Int).map(UInt32.init) ?? Self.defaultModifiers
    }

    /// Saves a new shortcut. Returns false when it's live but macOS wouldn't
    /// register it (another app or the system already uses it).
    @discardableResult
    func updateHotkey(keyCode: UInt32, modifiers: UInt32) -> Bool {
        UserDefaults.standard.set(Int(keyCode), forKey: Self.keyCodeDefaultsKey)
        UserDefaults.standard.set(Int(modifiers), forKey: Self.modifiersDefaultsKey)
        return isEnabled ? registerHotkey() : true
    }

    @discardableResult
    func resetHotkey() -> Bool {
        UserDefaults.standard.removeObject(forKey: Self.keyCodeDefaultsKey)
        UserDefaults.standard.removeObject(forKey: Self.modifiersDefaultsKey)
        return isEnabled ? registerHotkey() : true
    }

    func unregisterHotkey() {
        isEnabled = false
        if let existing = hotKeyRef {
            UnregisterEventHotKey(existing)
            hotKeyRef = nil
        }
    }

    /// Whether the shortcut is meant to be live but macOS refused it.
    var wasRefused: Bool { isEnabled && hotKeyRef == nil }

    /// Registers the shortcut. Returns false if macOS refused it.
    @discardableResult
    func registerHotkey() -> Bool {
        isEnabled = true
        if let existing = hotKeyRef {
            UnregisterEventHotKey(existing)
            hotKeyRef = nil
        }

        var hotKeyID = EventHotKeyID()
        hotKeyID.signature = OSType("LMND".utf8.reduce(0) { $0 << 8 + numericCast($1) })
        hotKeyID.id = 1

        if eventHandler == nil {
            var eventType = EventTypeSpec()
            eventType.eventClass = OSType(kEventClassKeyboard)
            eventType.eventKind = OSType(kEventHotKeyPressed)
            let ptr = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())
            InstallEventHandler(GetApplicationEventTarget(), { (_, _, userData) -> OSStatus in
                let mySelf = Unmanaged<HotkeyManager>.fromOpaque(userData!).takeUnretainedValue()
                mySelf.onHotkeyPressed?()
                return noErr
            }, 1, &eventType, ptr, &eventHandler)
        }

        let status = RegisterEventHotKey(currentKeyCode, currentModifiers, hotKeyID, GetApplicationEventTarget(), 0, &hotKeyRef)
        if status != noErr { hotKeyRef = nil }
        return status == noErr
    }

    /// Whether a captured combination is fit to be a global shortcut. Without
    /// ⌘, ⌥ or ⌃ it would swallow ordinary typing in every app (⇧A is just a
    /// capital A), so only the function keys may go without one.
    nonisolated static func isUsableShortcut(keyCode: UInt32, modifiers: UInt32) -> Bool {
        let commandLike = UInt32(cmdKey) | UInt32(optionKey) | UInt32(controlKey)
        return modifiers & commandLike != 0 || functionKeyCodes.contains(Int(keyCode))
    }

    private nonisolated static let functionKeyCodes: Set<Int> = [
        122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, // F1 to F12
        105, 107, 113, 106, 64, 79, 80, 90 // F13 to F20
    ]

    /// Human-readable description of the current shortcut, e.g. "⌥ Space".
    func currentShortcutDescription() -> String {
        Self.describe(keyCode: currentKeyCode, modifiers: currentModifiers)
    }

    nonisolated static func describe(keyCode: UInt32, modifiers: UInt32) -> String {
        var parts: [String] = []
        if modifiers & UInt32(controlKey) != 0 { parts.append("⌃") }
        if modifiers & UInt32(optionKey) != 0  { parts.append("⌥") }
        if modifiers & UInt32(shiftKey) != 0   { parts.append("⇧") }
        if modifiers & UInt32(cmdKey) != 0     { parts.append("⌘") }
        parts.append(keyName(for: keyCode))
        return parts.joined(separator: " ")
    }

    nonisolated static func keyName(for keyCode: UInt32) -> String {
        switch Int(keyCode) {
        case 49: return "Space"
        case 36: return "Return"
        case 48: return "Tab"
        case 53: return "Esc"
        case 51: return "Delete"
        case 123: return "←"
        case 124: return "→"
        case 125: return "↓"
        case 126: return "↑"
        case 122: return "F1"
        case 120: return "F2"
        case 99:  return "F3"
        case 118: return "F4"
        case 96:  return "F5"
        case 97:  return "F6"
        case 98:  return "F7"
        case 100: return "F8"
        case 101: return "F9"
        case 109: return "F10"
        case 103: return "F11"
        case 111: return "F12"
        case 105: return "F13"
        case 107: return "F14"
        case 113: return "F15"
        case 106: return "F16"
        case 64:  return "F17"
        case 79:  return "F18"
        case 80:  return "F19"
        case 90:  return "F20"
        case 115: return "Home"
        case 119: return "End"
        case 116: return "Page Up"
        case 121: return "Page Down"
        case 117: return "Forward Delete"
        case 76:  return "Enter"
        default:
            // Keys are recorded by where they are, so what's on one depends on
            // the keyboard: ⌥Z on a German one was shown as ⌥Y.
            if let name = letterOrDigit(for: keyCode) { return character(on: keyCode) ?? name }
            return "Key \(keyCode)"
        }
    }

    /// What the key types on the keyboard in use, without modifiers. A layout
    /// without Latin letters (Bulgarian, Greek) gives way to the Latin one
    /// macOS uses for shortcuts. nil when macOS doesn't say.
    private nonisolated static func character(on keyCode: UInt32) -> String? {
        // The input source functions stop the app off the main thread.
        guard Thread.isMainThread,
              let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let layout = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        var deadKeys: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        let status = layout.withUnsafeBytes { bytes -> OSStatus in
            guard let start = bytes.baseAddress else { return OSStatus(paramErr) }
            return UCKeyTranslate(
                start.assumingMemoryBound(to: UCKeyboardLayout.self),
                UInt16(keyCode), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeys, characters.count, &length, &characters
            )
        }
        guard status == noErr, length > 0 else { return nil }
        let name = String(utf16CodeUnits: characters, count: length)
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
        // "ß" in capitals is "SS", which is no key.
        let capital = name.uppercased()
        return name.isEmpty ? nil : capital.count == name.count ? capital : name
    }

    private nonisolated static func letterOrDigit(for keyCode: UInt32) -> String? {
        let map: [Int: String] = [
            0: "A", 11: "B", 8: "C", 2: "D", 14: "E", 3: "F", 5: "G", 4: "H",
            34: "I", 38: "J", 40: "K", 37: "L", 46: "M", 45: "N", 31: "O", 35: "P",
            12: "Q", 15: "R", 1: "S", 17: "T", 32: "U", 9: "V", 13: "W", 7: "X",
            16: "Y", 6: "Z",
            29: "0", 18: "1", 19: "2", 20: "3", 21: "4", 23: "5", 22: "6",
            26: "7", 28: "8", 25: "9",
            50: "`", 27: "-", 24: "=", 33: "[", 30: "]", 42: "\\",
            41: ";", 39: "'", 43: ",", 47: ".", 44: "/"
        ]
        return map[Int(keyCode)]
    }
}

/// NSView that captures the next key combination the user presses and returns it.
/// Embedded inside SwiftUI via NSViewRepresentable for the shortcut recorder UI.
final class ShortcutRecorderView: NSView {
    var onCapture: ((UInt32, UInt32) -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool { true }

    /// A combination with ⌘ goes to the menus before it's a key press. One a
    /// menu uses ran its command (⌘N made a new chat) instead of being taken
    /// as the shortcut.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, event.type == .keyDown else {
            return super.performKeyEquivalent(with: event)
        }
        keyDown(with: event)
        return true
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.carbonFlags
        let keyCode = UInt32(event.keyCode)
        guard HotkeyManager.isUsableShortcut(keyCode: keyCode, modifiers: modifiers) else {
            NSSound.beep()
            return
        }
        onCapture?(keyCode, modifiers)
    }
}

private extension NSEvent.ModifierFlags {
    var carbonFlags: UInt32 {
        var flags: UInt32 = 0
        if contains(.command)  { flags |= UInt32(cmdKey) }
        if contains(.option)   { flags |= UInt32(optionKey) }
        if contains(.control)  { flags |= UInt32(controlKey) }
        if contains(.shift)    { flags |= UInt32(shiftKey) }
        return flags
    }
}
