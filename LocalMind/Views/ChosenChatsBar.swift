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

        if !dataStore.projectsForActiveProfile.isEmpty {
            Menu {
                ForEach(dataStore.projectsForActiveProfile) { project in
                    Button("\(project.emoji) \(project.name)") { move(to: project.id) }
                }
                if chosen.contains(where: { $0.projectID != nil }) {
                    Divider()
                    Button("Remove from Project") { move(to: nil) }
                }
            } label: {
                Label("Move to Project", systemImage: "folder")
            }
        }

        Divider()

        Button(role: .destructive, action: delete) {
            Label("Delete \(chosen.count) Chat\(chosen.count == 1 ? "" : "s")…", systemImage: "trash")
        }
    }

    private func move(to project: UUID?) {
        for chat in chosen { dataStore.moveConversation(chat, toProject: project) }
        done()
    }
}
