//
//  BackupSettings.swift
//  LocalMind
//
//  Settings → Data: everything in one file, and back from it.
//

import SwiftUI
import UniformTypeIdentifiers

struct BackupSettings: View {
    @State private var status = ""
    @State private var isWorking = false
    @State private var opened: Backup.Opened?
    @State private var isAsking = false
    private let auto = AutoBackup.shared

    var body: some View {
        Section("Backup") {
            HStack {
                Button("Back Up Everything…", action: backUp)
                Button("Restore from Backup…", action: pickBackup)
                if isWorking { ProgressView().controlSize(.small) }
            }
            .disabled(isWorking)
            .confirmationDialog(
                opened.map { Self.question(for: $0.info) } ?? "", isPresented: $isAsking, titleVisibility: .visible, presenting: opened
            ) { opened in
                Button("Restore and Reopen", role: .destructive) { restore(opened) }
                Button("Cancel", role: .cancel) { Backup.discard(opened) }
            } message: { _ in
                Text("It replaces what\u{2019}s in LocalMind now, for every profile. That goes to the Trash, and can be restored from there the same way. Only use a backup you made yourself: it can set up tools that run on your Mac.")
            }
            if !status.isEmpty {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            automatic
            Text("One file with every profile\u{2019}s chats, documents, agents, projects, automations, memory and settings, to keep safe or to move to another Mac. API keys and sign-ins stay in this Mac\u{2019}s Keychain.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var automatic: some View {
        Toggle("Back up automatically", isOn: Binding(
            get: { auto.folder != nil },
            set: { isOn in
                if isOn { pickFolder() } else { auto.use(nil) }
            }
        ))
        if let folder = auto.folder {
            Picker("How often", selection: Binding(get: { auto.everyDays }, set: { auto.everyDays = $0 })) {
                Text("Every day").tag(1)
                Text("Every week").tag(7)
            }
            LabeledContent("Folder") {
                HStack {
                    Text((folder as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(folder)
                    Button("Choose…", action: pickFolder)
                        .accessibilityLabel("Choose the folder for backups")
                }
            }
            LabeledContent(Self.lastLine(auto.lastDate)) {
                HStack {
                    if auto.isWorking { ProgressView().controlSize(.small) }
                    Button("Back Up Now") { Task { await auto.backUp() } }
                        .disabled(auto.isWorking)
                }
            }
            if let problem = auto.problem {
                Text("The last one wasn\u{2019}t made. \(problem)")
                    .font(.caption)
                    .foregroundStyle(AppTheme.Colors.accentOrange)
            }
            Text("The latest \(AutoBackup.kept) are kept. Best on another disk, or in iCloud Drive.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    nonisolated static func lastLine(_ date: Date?) -> String {
        date.map { "Last made \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "None made yet"
    }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.message = "Choose the folder for backups, best on another disk or in iCloud Drive."
        panel.directoryURL = auto.folder.map { URL(fileURLWithPath: $0) }
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            auto.use(url.path)
            // At once: it shows whether the folder works.
            Task { await auto.backUp() }
        }
    }

    /// "Restore the backup of 14 March 2026, with 312 chats?"
    nonisolated static func question(for info: Backup.Info) -> String {
        "Restore the backup of \(info.date.formatted(date: .long, time: .shortened)), with \(info.chats.formatted()) chat\(info.chats == 1 ? "" : "s")?"
    }

    private func backUp() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.zip]
        panel.nameFieldStringValue = Backup.fileName(on: Date())
        panel.begin { response in
            guard response == .OK, let url = panel.url, let domain = Bundle.main.bundleIdentifier else { return }
            isWorking = true
            status = "Backing up…"
            Task {
                let failure = await Task.detached(priority: .userInitiated) { () -> String? in
                    // With what has just been said or added.
                    DataStore.waitForPendingSaves()
                    ChatMemoryStore.waitForPendingSaves()
                    KnowledgeBaseStore.waitForPendingSaves()
                    do {
                        try Backup.write(to: url, settings: Backup.settings(domain: domain))
                        return nil
                    } catch {
                        return error.localizedDescription
                    }
                }.value
                isWorking = false
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                status = failure.map { "Not backed up. \($0)" }
                    ?? "Saved \(url.lastPathComponent), \(Int64(size).formatted(.byteCount(style: .file)))."
            }
        }
    }

    private func pickBackup() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.zip]
        panel.canChooseDirectories = true
        panel.message = "Choose a LocalMind backup."
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            isWorking = true
            status = "Opening the backup…"
            Task {
                let result = await Task.detached(priority: .userInitiated) { Result { try Backup.open(url) } }.value
                isWorking = false
                switch result {
                case .success(let backup):
                    status = ""
                    opened = backup
                    isAsking = true
                case .failure(let error):
                    status = error.localizedDescription
                }
            }
        }
    }

    private func restore(_ backup: Backup.Opened) {
        do {
            try Backup.agree(to: backup)
            Backup.reopenApp()
        } catch {
            status = error.localizedDescription
        }
    }
}
