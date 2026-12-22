//
//  InstalledModelApp.swift
//  LocalMind
//
//  The apps that run models, when they're on this Mac but not open. "Not
//  connected" left it to the person to work out that Ollama had to be
//  started, and first-run setup offered to download it again.
//

import AppKit
import SwiftUI

nonisolated struct InstalledModelApp: Identifiable, Equatable, Sendable {
    let name: String
    let url: URL

    var id: String { name }

    /// What to look for: by bundle id, wherever the app is kept, or failing
    /// that by its name in an Applications folder.
    static let known: [(name: String, bundleID: String)] = [
        ("Ollama", "com.electron.ollama"),
        ("LM Studio", "ai.elementlabs.lmstudio")
    ]

    /// The known apps found, in that order.
    static func find(
        withBundleID: (String) -> URL? = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) },
        in folders: [URL] = FileManager.default.urls(for: .applicationDirectory, in: [.localDomainMask, .userDomainMask])
    ) -> [InstalledModelApp] {
        var found: [InstalledModelApp] = []
        for (name, bundleID) in known {
            let named = folders
                .map { $0.appendingPathComponent("\(name).app", isDirectory: true) }
                .first { FileManager.default.fileExists(atPath: $0.path) }
            if let url = withBundleID(bundleID) ?? named {
                found.append(InstalledModelApp(name: name, url: url))
            }
        }
        return found
    }

    /// Opens it behind LocalMind, which connects once its server answers.
    @MainActor func open() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        NSWorkspace.shared.openApplication(at: url, configuration: configuration)
    }
}

/// A button for each app that's installed; nothing when none is.
struct OpenModelAppButtons: View {
    @State private var apps: [InstalledModelApp] = []

    var body: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            ForEach(apps) { app in
                Button("Open \(app.name)") { app.open() }
                    .help(app.name == "LM Studio"
                          ? "Opens LM Studio. LocalMind connects once its local server is on (Developer → Start Server)."
                          : "Opens \(app.name). LocalMind connects once it's running.")
            }
        }
        .controlSize(.small)
        .onAppear { apps = InstalledModelApp.find() }
    }
}
