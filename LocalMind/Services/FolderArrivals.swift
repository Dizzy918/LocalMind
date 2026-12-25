//
//  FolderArrivals.swift
//  LocalMind
//
//  The files that have come into a folder, for automations that start with
//  one: an invoice saved to Downloads, a scan, a recording.
//

import Foundation

nonisolated enum FolderArrivals {
    struct Found: Sendable {
        /// Those to take, the first to come first.
        var files: [URL] = []
        /// The names of all there are.
        var names: Set<String> = []
    }

    /// What has come into `folder` since `start`, without those already
    /// `taken`; nil when the folder can't be opened. By when a file came
    /// here, not its own date: a photo from last year copied in is new.
    static func since(_ start: Date, in folder: URL, taken: Set<String> = [], named words: String? = nil) -> Found? {
        let keys: Set<URLResourceKey> = [.addedToDirectoryDateKey, .creationDateKey, .isDirectoryKey]
        guard let all = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles
        ) else { return nil }
        var arrived: [(file: URL, at: Date)] = []
        for file in all where !taken.contains(file.lastPathComponent) && isWanted(file.lastPathComponent, named: words) {
            guard DocumentImporter.pickableExtensions.contains(file.pathExtension.lowercased()), !DocumentImporter.isFolder(file),
                  let values = try? file.resourceValues(forKeys: keys),
                  let date = values.addedToDirectoryDate ?? values.creationDate, date >= start else { continue }
            arrived.append((file, date))
        }
        arrived.sort { ($0.at, $0.file.lastPathComponent) < ($1.at, $1.file.lastPathComponent) }
        return Found(files: arrived.map(\.file), names: Set(all.map(\.lastPathComponent)))
    }

    /// `words` as typed, "invoice, .pdf": one of them in the name is enough.
    static func isWanted(_ name: String, named words: String?) -> Bool {
        let wanted = (words ?? "").components(separatedBy: ",")
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " *")) }.filter { !$0.isEmpty }
        return wanted.isEmpty || wanted.contains { name.localizedCaseInsensitiveContains($0) }
    }

    /// Whether `file` is all there: one still being copied or downloaded grows.
    static func isWhole(_ file: URL) async -> Bool {
        func size() -> Int? {
            (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? Int
        }
        guard let before = size(), before > 0 else { return false }
        try? await Task.sleep(for: .seconds(1))
        return size() == before
    }

    /// The folder someone means by "Downloads"; nil for one that isn't in the
    /// usual places.
    static func folder(called name: String) -> URL? {
        let name = name.trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”.`"))
        guard !name.isEmpty else { return nil }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let path = (name as NSString).expandingTildeInPath
        let places = path.hasPrefix("/")
            ? [URL(fileURLWithPath: path)]
            : [home, home.appendingPathComponent("Documents"), home.appendingPathComponent("Desktop")].map { $0.appendingPathComponent(name) }
        return places.first { place in
            var isFolder: ObjCBool = false
            return FileManager.default.fileExists(atPath: place.path, isDirectory: &isFolder) && isFolder.boolValue
        }
    }
}
