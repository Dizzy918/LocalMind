//
//  ChosenChatsBar.swift
//  LocalMind
//
//  What can be done with several chats chosen in the sidebar: the bar under
//  the list, and the menu it shares with a right-click on any of them.
//

import SwiftUI

struct ChosenChatsBar: View {
    let chosen: [Conversation]
    let menu: ChosenChatsMenu
    let clear: () -> Void

    var body: some View {
        HStack(spacing: AppTheme.Spacing.xs) {
            Text(chosen.count == 1 ? "1 chat selected" : "\(chosen.count) chats selected")
                .font(AppTheme.Typography.captionSecondary)
                .foregroundStyle(AppTheme.Colors.textSecondary)
                .lineLimit(1)
            Spacer()
            HoverIconButton(systemName: "trash", size: 12, helpText: "Delete selected chats", action: menu.delete)
            Menu {
                menu
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 13))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More for selected chats")
            .accessibilityLabel("More for selected chats")
            HoverIconButton(systemName: "xmark", size: 11, helpText: "Clear selection", action: clear)
        }
        .padding(.horizontal, AppTheme.Spacing.lg)
        .padding(.vertical, AppTheme.Spacing.xs)
    }
}

struct ChosenChatsMenu: View {
    let chosen: [Conversation]
    let dataStore: DataStore
    let newTag: () -> Void
    let delete: () -> Void
    /// Once something was done with them.
    let done: () -> Void

    var body: some View {
        let allPinned = chosen.allSatisfy(\.isPinned)
        Button {
            dataStore.setPinned(!allPinned, for: chosen)
            done()
        } label: {
            Label(allPinned ? "Unpin" : "Pin to top", systemImage: allPinned ? "pin.slash" : "pin")
        }

        let allArchived = chosen.allSatisfy(\.isArchived)
        Button {
            dataStore.setArchived(!allArchived, for: chosen)
            done()
        } label: {
            Label(allArchived ? "Unarchive" : "Archive", systemImage: allArchived ? "tray.and.arrow.up" : "archivebox")
        }

        Divider()

        Menu {
            ForEach(dataStore.allTags, id: \.self) { tag in
                let onAll = chosen.allSatisfy { $0.tags.contains(tag) }
                Button {
                    for chat in chosen {
                        if onAll { dataStore.removeTag(tag, from: chat) } else { dataStore.addTag(tag, to: chat) }
                    }
                } label: {
                    Label(tag, systemImage: onAll ? "checkmark" : "tag")
                }
            }
            if !dataStore.allTags.isEmpty { Divider() }
            Button(action: newTag) {
                Label("New Tag…", systemImage: "plus")
            }
        } label: {
            Label("Tags", systemImage: "tag")
        }

        MoveMenu(chats: chosen, dataStore: dataStore, done: done)

        Divider()

        Button(role: .destructive, action: delete) {
            Label("Delete \(chosen.count) Chat\(chosen.count == 1 ? "" : "s")…", systemImage: "trash")
        }
    }
}

/// Moves chats to another list: Chats, a project, or a custom tool, whose
/// instructions they follow from then on.
struct MoveMenu: View {
    let chats: [Conversation]
    let dataStore: DataStore
    var done: () -> Void = {}

    var body: some View {
        if !dataStore.projectsForActiveProfile.isEmpty || !dataStore.customTools.isEmpty {
            Menu {
                destination("Chats", icon: "bubble.left.and.bubble.right", .chat)
                if !dataStore.projectsForActiveProfile.isEmpty {
                    Section("Projects") {
                        ForEach(dataStore.projectsForActiveProfile) { project in
                            destination("\(project.emoji) \(project.name)", icon: "folder", .project(project.id))
                        }
                    }
                }
                if !dataStore.customTools.isEmpty {
                    Section("Tools") {
                        ForEach(dataStore.customTools) { tool in
                            destination(tool.name, icon: tool.icon, .customTool(tool.id))
                        }
                    }
                }
            } label: {
                Label("Move to", systemImage: "folder")
            }
            .disabled(chats.isEmpty)
        }
    }

    /// Dimmed and ticked when they're all there already.
    private func destination(_ name: String, icon: String, _ list: SidebarSelection) -> some View {
        let isThere = !chats.isEmpty && chats.allSatisfy { SidebarSelection(for: $0) == list }
        return Button {
            for chat in chats { dataStore.moveConversation(chat, to: list) }
            done()
        } label: {
            Label(name, systemImage: isThere ? "checkmark" : icon)
        }
        .disabled(isThere)
    }
}
