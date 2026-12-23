//
//  OpenAtLogin.swift
//  LocalMind
//
//  Opening LocalMind when the Mac starts. Automations, watched folders and
//  the global shortcut only work while it runs, and after each restart they
//  waited for someone to think of opening it.
//

import AppKit
import ServiceManagement
import SwiftUI

@MainActor
enum OpenAtLogin {
    private static var observer: (any NSObjectProtocol)?

    /// Started by macOS at login, the app stays in the menu bar and the Dock:
    /// its window isn't what someone who has just logged in asked for.
    static func watchForLogin() {
        observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didFinishLaunchingNotification, object: nil, queue: nil
        ) { _ in
            MainActor.assumeIsolated {
                if isLoginLaunch(NSAppleEventManager.shared().currentAppleEvent) { closeFirstWindow() }
                observer = nil
            }
        }
    }

    /// Whether the event that opened the app says it's a login item.
    nonisolated static func isLoginLaunch(_ event: NSAppleEventDescriptor?) -> Bool {
        guard let event, event.eventID == AEEventID(kAEOpenApplication) else { return false }
        return event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem)
    }

    /// The window has to come up first: it's what sets the app going.
    private static func closeFirstWindow() {
        // Signing in needs it.
        guard UserDefaults.standard.string(forKey: "activeProfileID") != nil else { return }
        Task {
            for _ in 0..<100 {
                if AppLaunch.didRunSetup,
                   let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true && $0.isVisible }) {
                    window.close()
                    return
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }
}

/// The switch, for Settings → General and beside the automations.
struct OpenAtLoginToggle: View {
    @State private var status = SMAppService.mainApp.status
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Open LocalMind at login", isOn: Binding(
                get: { status == .enabled || status == .requiresApproval },
                set: change
            ))
            .help("Starts it in the menu bar when you log in, so automations and the global shortcut work without opening it.")
            if status == .requiresApproval {
                HStack(spacing: AppTheme.Spacing.sm) {
                    Text("macOS is holding this back until you allow it.")
                        .foregroundStyle(.secondary)
                    Button("Open Login Items…") { SMAppService.openSystemSettingsLoginItems() }
                        .buttonStyle(.link)
                }
                .font(.caption)
            } else if let problem {
                Text(problem)
                    .font(.caption)
                    .foregroundStyle(AppTheme.Colors.statusWarning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        // It can be switched off in System Settings too.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            status = SMAppService.mainApp.status
        }
    }

    private func change(to isOn: Bool) {
        problem = nil
        do {
            if isOn { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            // Refused until it's allowed in System Settings: said below.
            if SMAppService.mainApp.status != .requiresApproval { problem = error.localizedDescription }
        }
        status = SMAppService.mainApp.status
    }
}
