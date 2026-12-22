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
        let serverTool = serverTool()
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, _ in
            if let serverTool { Self.startServer(with: serverTool) }
        }
    }

    /// The command that turns LM Studio's server on, if it has put it on this
    /// Mac. Opening LM Studio alone leaves its server off, and with it off
    /// there was still nothing to connect to.
    func serverTool(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL? {
        guard name == "LM Studio" else { return nil }
        return [".lmstudio/bin/lms", ".cache/lm-studio/bin/lms"]
            .map { home.appendingPathComponent($0) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// Whether opening it is all there is to do.
    var startsServing: Bool { name != "LM Studio" || serverTool() != nil }

    var openLabel: String { serverTool() == nil ? "Open \(name)" : "Start \(name)" }

    /// It waits for LM Studio itself to be up. Not for ever, in case that
    /// never happens.
    private static func startServer(with tool: URL) {
        let process = Process()
        process.executableURL = tool
        process.arguments = ["server", "start"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 120) {
            if process.isRunning { process.terminate() }
        }
    }
}

/// A button for each app that's installed; nothing when none is.
struct OpenModelAppButtons: View {
    @State private var apps: [InstalledModelApp] = []

    var body: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            ForEach(apps) { OpenModelAppButton(app: $0) }
        }
        .controlSize(.small)
        .onAppear { apps = InstalledModelApp.find() }
    }
}

/// Opens one, and says so for as long as that can take: the app opens behind
/// LocalMind, so the click seemed to have done nothing.
struct OpenModelAppButton: View {
    let app: InstalledModelApp
    @State private var isOpening = false

    var body: some View {
        Button(isOpening ? "Starting \(app.name)…" : app.openLabel) {
            app.open()
            isOpening = true
            Task {
                try? await Task.sleep(for: .seconds(20))
                isOpening = false
            }
        }
        .disabled(isOpening)
        .help(app.startsServing
              ? "Starts \(app.name). LocalMind connects once it's running."
              : "Opens LM Studio. LocalMind connects once its local server is on (Developer → Start Server).")
    }
}
