//
//  AutoBackup.swift
//  LocalMind
//
//  A backup every day or week, in a folder of the user's choice. Everything
//  is on one disk otherwise, and a backup made by hand is made once.
//

import AppKit

@MainActor
@Observable
final class AutoBackup {
    static let shared = AutoBackup()

    /// How many are kept, the latest.
    nonisolated static let kept = 5

    /// The folder they go in; nil when it's off.
    private(set) var folder: String?
    /// 1 or 7.
    var everyDays: Int { didSet { defaults.set(everyDays, forKey: Key.everyDays) } }
    private(set) var lastDate: Date?
    private(set) var isWorking = false
    /// Why the last try came to nothing.
    private(set) var problem: String?

    private enum Key {
        static let folder = "autoBackupFolder", everyDays = "autoBackupEveryDays"
        static let lastDate = "autoBackupLastDate", made = "autoBackupFiles"
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let support: URL
    @ObservationIgnored private let domain: String
    @ObservationIgnored private var timer: Timer?

    init(defaults: UserDefaults = .standard, support: URL = Backup.applicationSupport, domain: String = Bundle.main.bundleIdentifier ?? "") {
        self.defaults = defaults
        self.support = support
        self.domain = domain
        folder = defaults.string(forKey: Key.folder)
        everyDays = defaults.object(forKey: Key.everyDays) as? Int ?? 1
        lastDate = defaults.object(forKey: Key.lastDate) as? Date
    }

    /// Looks every half hour whether one is due, from a little after launch.
    func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1800, repeats: true) { _ in
            Task { @MainActor in await AutoBackup.shared.backUpIfDue() }
        }
        timer.fireDate = Date(timeIntervalSinceNow: 120)
        timer.tolerance = 60
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Turns it on, off with nil, or moves it.
    func use(_ newFolder: String?) {
        folder = newFolder
        problem = nil
        defaults.set(newFolder, forKey: Key.folder)
    }

    /// Whole days by the calendar: one made at 9:05 yesterday is due at 9:00.
    nonisolated static func isDue(last: Date?, everyDays: Int, now: Date, calendar: Calendar = .current) -> Bool {
        guard let last, last <= now else { return true }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: last), to: calendar.startOfDay(for: now)).day ?? 0
        return days >= max(everyDays, 1)
    }

    func backUpIfDue(now: Date = Date()) async {
        guard folder != nil, Self.isDue(last: lastDate, everyDays: everyDays, now: now) else { return }
        await backUp(now: now)
    }

    func backUp(now: Date = Date()) async {
        guard let folder, !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        let place = URL(fileURLWithPath: folder, isDirectory: true), support = self.support
        let file = place.appendingPathComponent(Self.fileName(on: now))
        let settings = Backup.settings(in: defaults, domain: domain)
        let failure = await Task.detached(priority: .utility) { () -> String? in
            // Not made anew: a disk that isn't connected would get a folder
            // of its name on this one.
            guard FileManager.default.fileExists(atPath: place.path) else {
                return "\(place.lastPathComponent) can\u{2019}t be found. If it\u{2019}s on another disk, connect it."
            }
            DataStore.waitForPendingSaves()
            ChatMemoryStore.waitForPendingSaves()
            KnowledgeBaseStore.waitForPendingSaves()
            do {
                try Backup.write(to: file, from: support, settings: settings, date: now)
                return nil
            } catch {
                return error.localizedDescription
            }
        }.value
        problem = failure
        guard failure == nil else { return }
        lastDate = now
        defaults.set(now, forKey: Key.lastDate)
        // Only its own: the ones made by hand stay, whatever they're called.
        var made = (defaults.stringArray(forKey: Key.made) ?? []).filter { $0 != file.path } + [file.path]
        let here = made.filter { URL(fileURLWithPath: $0).deletingLastPathComponent().path == place.path }
        for old in here.dropLast(Self.kept) {
            try? FileManager.default.removeItem(atPath: old)
            made.removeAll { $0 == old }
        }
        defaults.set(made, forKey: Key.made)
    }

    /// Another name than one made by hand has, which it would replace.
    nonisolated static func fileName(on date: Date, timeZone: TimeZone = .current) -> String {
        Backup.fileName(on: date, timeZone: timeZone).replacingOccurrences(of: "LocalMind Backup", with: "LocalMind Automatic Backup")
    }
}
