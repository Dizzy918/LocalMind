//
//  ChosenChats.swift
//  LocalMind
//
//  Several chats chosen in the sidebar, as files are in the Finder: ⌘-click
//  adds or takes one, ⇧-click adds all up to one. Tidying up after an import
//  used to mean deleting hundreds of chats one at a time.
//

import Foundation

nonisolated struct ChosenChats: Equatable {
    private(set) var ids: Set<UUID> = []
    /// Where a ⇧-click starts from: the chat clicked last.
    private var anchor: UUID?

    var isEmpty: Bool { ids.isEmpty }

    func contains(_ id: UUID) -> Bool { ids.contains(id) }

    /// ⌘-click. The chat that's open counts as chosen to begin with.
    mutating func toggle(_ id: UUID, open: UUID?, in listed: [UUID]) {
        if ids.isEmpty, let open, open != id, listed.contains(open) { ids.insert(open) }
        if ids.contains(id) { ids.remove(id) } else { ids.insert(id) }
        anchor = id
    }

    /// ⇧-click: everything from the chat clicked last, or the open one, to `id`.
    mutating func extend(to id: UUID, open: UUID?, in listed: [UUID]) {
        guard let end = listed.firstIndex(of: id) else { return }
        let start = [anchor, open].lazy.compactMap { $0 }.compactMap { listed.firstIndex(of: $0) }.first ?? end
        ids.formUnion(listed[min(start, end)...max(start, end)])
        if anchor.map({ !listed.contains($0) }) ?? true { anchor = listed[start] }
    }

    mutating func clear() { self = ChosenChats() }
}
