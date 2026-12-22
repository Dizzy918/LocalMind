//
//  ExportedList.swift
//  LocalMind
//
//  What an exported chats, agents or pipelines file holds. Lists the app
//  saves for itself are read this way too when a part of one is damaged.
//

import Foundation

/// The items in an export: a list of them or a single one, with its dates in
/// either format.
nonisolated struct ExportedList<Item: Decodable> {
    let items: [Item]
    /// How many entries couldn't be read.
    let unreadable: Int

    /// nil when the file holds none of these.
    init?(_ data: Data) {
        let iso = JSONDecoder()
        iso.dateDecodingStrategy = .iso8601
        var best: (items: [Item], unreadable: Int)?
        for decoder in [iso, JSONDecoder()] {
            if let one = try? decoder.decode(Item.self, from: data) {
                self.init(items: [one], unreadable: 0)
                return
            }
            // One at a time: a single damaged chat used to keep every other
            // one in the backup from being imported.
            guard let entries = try? decoder.decode([Entry].self, from: data) else { continue }
            let items = entries.compactMap(\.item)
            if items.count > (best?.items.count ?? -1) {
                best = (items, entries.count - items.count)
            }
        }
        guard let best, !best.items.isEmpty || best.unreadable == 0 else { return nil }
        self.init(items: best.items, unreadable: best.unreadable)
    }

    private init(items: [Item], unreadable: Int) {
        self.items = items
        self.unreadable = unreadable
    }

    private struct Entry: Decodable {
        let item: Item?
        init(from decoder: Decoder) throws { item = try? Item(from: decoder) }
    }

    /// Added after "Imported 3 agents." when something was left out.
    var leftOut: String {
        unreadable == 0 ? "" : " \(unreadable) couldn't be read."
    }
}
