//
//  Backup.swift
//  LocalMind
//
//  Everything LocalMind keeps, in one zip: every profile's chats, documents,
//  agents, projects, automations, memory and the settings. Exports carried
//  chats alone, and copying the data folder to a new Mac left the settings
//  behind, with them who was signed in, so its chats didn't show.
//
//  What's in the Keychain stays out: a backup is a file that gets copied
//  around. A restore is unpacked and checked at once, and put in place at
//  the next launch, before anything has read the old data.
//

import AppKit
import os

nonisolated enum Backup {
    /// Raised when an older LocalMind couldn't read what this one writes.
    static let format = 1

    struct Info: Codable, Equatable {
        var format = Backup.format
        var date: Date
        var chats: Int
    }

    /// A backup unpacked beside the data folder, waiting for a yes.
    struct Opened: Equatable {
        let info: Info
        let folder: URL
    }

    enum Failure: LocalizedError {
        case notABackup, tooNew, zipFailed

        var errorDescription: String? {
            switch self {
            case .notABackup: "That isn\u{2019}t a LocalMind backup. Chats exported from LocalMind or another app go in with Import Conversations."
            case .tooNew: "This backup was made by a newer LocalMind. Update LocalMind first."
            case .zipFailed: "The zip couldn\u{2019}t be written or read in full. There may not be enough free space."
            }
        }
    }

    /// When a restore was. What has come into an automation's folder before
    /// then isn't new: copied to another Mac, every file there looks it.
    static let restoredAtKey = "restoredAt"
    static let infoName = "LocalMind Backup.json"
    private static let dataName = "Data"
    private static let settingsName = "Settings.plist"
    private static let logger = Logger(subsystem: "com.localmind.app", category: "Backup")

    static var applicationSupport: URL {
        AppFolder.support
    }

    /// Where the app keeps its data, in `support`.
    private static func dataFolder(in support: URL) -> URL { support.appendingPathComponent("LocalMind", isDirectory: true) }
    /// A backup agreed to, for the next launch.
    private static func pendingFolder(in support: URL) -> URL { support.appendingPathComponent("LocalMind Restore", isDirectory: true) }
    /// What a restore replaces, on its way to the Trash. Laid out as a backup
    /// is, so it can be restored in turn.
    private static func replacedFolder(in support: URL) -> URL { support.appendingPathComponent("LocalMind before restoring", isDirectory: true) }

    /// "LocalMind Backup 2026-03-14.zip", dated in the Mac's own time zone.
    static func fileName(on date: Date, timeZone: TimeZone = .current) -> String {
        "LocalMind Backup \(date.formatted(Date.ISO8601FormatStyle(timeZone: timeZone).year().month().day())).zip"
    }

    // MARK: Settings

    /// Settings that belong to the Mac, not to the person: where windows
    /// were, what macOS and the updater keep, and MCP sign-ins, whose other
    /// half is in the Keychain.
    static func staysOnThisMac(_ key: String) -> Bool {
        ["NS", "SU", "Apple", "com.apple", "mcpOAuthClient."].contains { key.hasPrefix($0) }
            || key == "mainWindowFrame" || key.hasSuffix(".unreadable")
    }

    static func settings(in defaults: UserDefaults = .standard, domain: String) -> [String: Any] {
        (defaults.persistentDomain(forName: domain) ?? [:]).filter { !staysOnThisMac($0.key) }
    }

    private static func putBack(_ settings: [String: Any], in defaults: UserDefaults, domain: String) {
        let own = (defaults.persistentDomain(forName: domain) ?? [:]).filter { staysOnThisMac($0.key) }
        defaults.setPersistentDomain(settings.filter { !staysOnThisMac($0.key) }.merging(own) { $1 }, forName: domain)
    }

    // MARK: Making one

    /// Writes everything in `support`'s data folder and the settings to a zip.
    static func write(to destination: URL, from support: URL = applicationSupport, settings: [String: Any], date: Date = Date()) throws {
        let files = FileManager.default
        let work = files.temporaryDirectory.appendingPathComponent("LocalMind-backup-\(UUID().uuidString)", isDirectory: true)
        defer { try? files.removeItem(at: work) }
        let root = work.appendingPathComponent("LocalMind Backup", isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        // A copy first, which takes no time or space on the Mac's own disk:
        // the app goes on saving while a big library is being packed.
        try files.copyItem(at: dataFolder(in: support), to: root.appendingPathComponent(dataName))
        try describe(root, settings: settings, date: date)

        let zip = work.appendingPathComponent("backup.zip")
        try ditto(["-c", "-k", "--norsrc", "--noextattr", "--keepParent", root.path, zip.path])
        // Over an earlier backup only once this one is whole beside it.
        let beside = destination.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).zip")
        do {
            try files.moveItem(at: zip, to: beside)
            if files.fileExists(atPath: destination.path) {
                _ = try files.replaceItemAt(destination, withItemAt: beside)
            } else {
                try files.moveItem(at: beside, to: destination)
            }
        } catch {
            try? files.removeItem(at: beside)
            throw error
        }
    }

    /// Adds the settings and what the backup is to the data already there.
    private static func describe(_ root: URL, settings: [String: Any], date: Date) throws {
        try PropertyListSerialization.data(fromPropertyList: settings, format: .xml, options: 0)
            .write(to: root.appendingPathComponent(settingsName))
        let chats = (try? FileManager.default.contentsOfDirectory(
            atPath: root.appendingPathComponent(dataName).appendingPathComponent("conversations").path)) ?? []
        let info = Info(date: date, chats: chats.filter { !$0.hasPrefix(".") }.count)
        try JSONEncoder().encode(info).write(to: root.appendingPathComponent(infoName))
    }

    private static func ditto(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Failure.zipFailed }
    }

    // MARK: Restoring one

    /// Unpacks a backup beside the data folder and checks it. Changes nothing
    /// until `agree(to:)` and a launch. A folder does too: Safari unpacks
    /// zips it downloads.
    static func open(_ picked: URL, in support: URL = applicationSupport) throws -> Opened {
        let files = FileManager.default
        try files.createDirectory(at: support, withIntermediateDirectories: true)
        clearUnanswered(in: support)
        let unpacked = support.appendingPathComponent("LocalMind Restore \(UUID().uuidString)", isDirectory: true)
        do {
            let isFolder = (try? picked.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isFolder {
                // Before copying what may be any folder at all.
                guard let root = root(in: picked) else { throw Failure.notABackup }
                try files.createDirectory(at: unpacked, withIntermediateDirectories: true)
                for name in [infoName, settingsName, dataName] {
                    try files.copyItem(at: root.appendingPathComponent(name), to: unpacked.appendingPathComponent(name))
                }
            } else {
                do {
                    try ditto(["-x", "-k", picked.path, unpacked.path])
                } catch {
                    // Not a zip at all, or one cut short.
                    throw root(in: unpacked) == nil ? Failure.notABackup : error
                }
            }
            guard let root = root(in: unpacked),
                  let info = try? JSONDecoder().decode(Info.self, from: Data(contentsOf: root.appendingPathComponent(infoName))) else {
                throw Failure.notABackup
            }
            guard info.format <= format else { throw Failure.tooNew }
            guard settings(from: root) != nil,
                  (try? files.contentsOfDirectory(atPath: root.appendingPathComponent(dataName).path)) != nil else {
                throw Failure.notABackup
            }
            guard root.standardizedFileURL != unpacked.standardizedFileURL else { return Opened(info: info, folder: unpacked) }
            let folder = support.appendingPathComponent("LocalMind Restore \(UUID().uuidString)", isDirectory: true)
            try files.moveItem(at: root, to: folder)
            try? files.removeItem(at: unpacked)
            return Opened(info: info, folder: folder)
        } catch {
            try? files.removeItem(at: unpacked)
            throw error
        }
    }

    /// The folder with the backup's parts: `folder`, or one in it.
    private static func root(in folder: URL) -> URL? {
        let inside = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return ([folder] + inside).first { FileManager.default.fileExists(atPath: $0.appendingPathComponent(infoName).path) }
    }

    private static func settings(from root: URL) -> [String: Any]? {
        (try? Data(contentsOf: root.appendingPathComponent(settingsName)))
            .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) } as? [String: Any]
    }

    /// One unpacked when the app quit with the question still open.
    private static func clearUnanswered(in support: URL) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: support.path)) ?? []
        where name.hasPrefix("LocalMind Restore ") {
            try? FileManager.default.removeItem(at: support.appendingPathComponent(name))
        }
    }

    static func discard(_ opened: Opened) {
        try? FileManager.default.removeItem(at: opened.folder)
    }

    /// The next launch puts it in place.
    static func agree(to opened: Opened, in support: URL = applicationSupport) throws {
        let pending = pendingFolder(in: support)
        if FileManager.default.fileExists(atPath: pending.path) { try FileManager.default.removeItem(at: pending) }
        try FileManager.default.moveItem(at: opened.folder, to: pending)
    }

    /// Puts an agreed backup in place of the data and settings here, which go
    /// to the Trash. At launch, before anything reads either. Cut short by a
    /// crash, the next launch carries on from where it got to.
    static func restorePending(
        in support: URL = applicationSupport, defaults: UserDefaults = .standard, domain: String,
        discardReplaced: (URL) -> Void = { try? FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    ) throws {
        let files = FileManager.default
        let pending = pendingFolder(in: support)
        guard files.fileExists(atPath: pending.path) else { return }
        let live = dataFolder(in: support), replaced = replacedFolder(in: support)
        let incoming = pending.appendingPathComponent(dataName)
        // Whatever goes wrong, it isn't tried again at every launch.
        defer { try? files.removeItem(at: pending) }
        guard let new = settings(from: pending) else { throw Failure.notABackup }

        if files.fileExists(atPath: incoming.path) {
            if files.fileExists(atPath: live.path) {
                if files.fileExists(atPath: replaced.path) { discardReplaced(replaced) }
                try files.createDirectory(at: replaced, withIntermediateDirectories: true)
                try files.moveItem(at: live, to: replaced.appendingPathComponent(dataName))
                do {
                    try describe(replaced, settings: settings(in: defaults, domain: domain), date: Date())
                } catch {
                    logger.error("Settings before restoring not kept: \(error.localizedDescription, privacy: .public)")
                }
            }
            do {
                try files.moveItem(at: incoming, to: live)
            } catch {
                if (try? files.moveItem(at: replaced.appendingPathComponent(dataName), to: live)) != nil {
                    try? files.removeItem(at: replaced)
                }
                throw error
            }
        }
        putBack(new, in: defaults, domain: domain)
        defaults.set(Date(), forKey: restoredAtKey)
        if files.fileExists(atPath: replaced.path) { discardReplaced(replaced) }
        logger.info("Restored a backup")
    }
}

extension Backup {
    /// At launch. A failure is told once there's an app to tell it.
    @MainActor
    static func restoreAtLaunch() {
        guard let domain = Bundle.main.bundleIdentifier else { return }
        clearUnanswered(in: applicationSupport)
        do {
            try restorePending(domain: domain)
        } catch {
            logger.error("Backup not restored: \(error.localizedDescription, privacy: .public)")
            let reason = error.localizedDescription
            DispatchQueue.main.async {
                let alert = NSAlert()
                alert.messageText = "The backup couldn\u{2019}t be restored"
                alert.informativeText = "Your data is as it was. \(reason)"
                alert.runModal()
            }
        }
    }

    /// Quits, and opens LocalMind again once it has.
    @MainActor
    static func reopenApp() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            // Gone, or a zombie nobody has collected yet, which counts as gone.
            "-c", """
            trap '' HUP
            while /bin/ps -o stat= -p "$1" | grep -qv Z; do sleep 0.2; done
            sleep 0.5
            /usr/bin/open "$0"
            """,
            Bundle.main.bundlePath, String(ProcessInfo.processInfo.processIdentifier)
        ]
        try? process.run()
        NSApp.terminate(nil)
    }
}
