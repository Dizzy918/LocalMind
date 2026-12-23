//
//  PromptLibraryView.swift
//  LocalMind
//
//  Saved prompts, one click from any chat, behind the message box's book
//  button. The current draft can be saved as a new one, and a saved one
//  changed: a typo used to mean deleting it and saving it again.
//

import SwiftUI

struct PromptLibraryView: View {
    let dataStore: DataStore
    /// What's in the message box.
    let draft: String
    let insert: (PromptSnippet) -> Void

    @State private var newTitle = ""
    @State private var editing: PromptSnippet?
    @State private var pendingDeletion: PromptSnippet?

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            Text(editing == nil ? "Prompt Library" : "Edit Prompt")
                .font(AppTheme.Typography.headline)
            if editing != nil {
                editor
            } else {
                library
            }
        }
        .padding(AppTheme.Spacing.lg)
        .frame(width: 320)
        .confirmationDialog(
            "Delete the saved prompt “\(pendingDeletion?.title ?? "")”?",
            isPresented: Binding(
                get: { pendingDeletion != nil },
                set: { if !$0 { pendingDeletion = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingDeletion
        ) { snippet in
            Button("Delete", role: .destructive) {
                dataStore.deletePromptSnippet(snippet)
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    @ViewBuilder
    private var library: some View {
        if dataStore.promptSnippets.isEmpty {
            note("Save prompts you reuse — they'll be one click away in any chat, or type / and part of a name in the message box.")
            Button("Add a Few to Start With") {
                PromptSnippet.starters().forEach(dataStore.savePromptSnippet)
            }
            .controlSize(.small)
            .help("Summarize, reply, translate, explain, compare and plan. Change or delete them as you like.")
        } else {
            // A plain scroll view stays as small as the popover was, and
            // showed a row and a half after the first prompts were added.
            FittingScrollView(maxHeight: 276) {
                VStack(spacing: 4) {
                    ForEach(dataStore.promptSnippets) { row($0) }
                }
            }
        }

        Divider()

        if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            note("Type something in the message box to save it here.")
        } else {
            HStack(spacing: AppTheme.Spacing.sm) {
                TextField("Title (optional)", text: $newTitle)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
                Button("Save draft") {
                    dataStore.savePromptSnippet(PromptSnippet(
                        title: PromptSnippet.title(newTitle, for: draft), text: draft
                    ))
                    newTitle = ""
                }
                .controlSize(.small)
            }
            note("Saves what's currently typed in the message box.")
        }
        blanksNote
    }

    private func row(_ snippet: PromptSnippet) -> some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            Button {
                insert(snippet)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(snippet.title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(AppTheme.Colors.textPrimary)
                        .lineLimit(1)
                    Text(snippet.text)
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(snippet.text)

            iconButton("pencil", "Edit prompt") { editing = snippet }
            iconButton("trash", "Delete prompt") { pendingDeletion = snippet }
        }
        .padding(6)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(AppTheme.Colors.backgroundSecondary.opacity(0.5))
        )
    }

    private func iconButton(_ symbol: String, _ name: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11))
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help(name)
        .accessibilityLabel(name)
    }

    // MARK: - Changing one

    private var editor: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            TextField("Title", text: Binding(
                get: { editing?.title ?? "" }, set: { editing?.title = $0 }
            ))
            .textFieldStyle(.roundedBorder)
            TextEditor(text: Binding(
                get: { editing?.text ?? "" }, set: { editing?.text = $0 }
            ))
            .accessibilityLabel("Prompt")
            .font(.system(size: 12))
            .frame(height: 140)
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .stroke(AppTheme.Colors.divider, lineWidth: 1)
            )
            blanksNote
            HStack {
                Button("Cancel") { editing = nil }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                SaveButton(isDisabled: (editing?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                    guard var changed = editing else { return }
                    changed.title = PromptSnippet.title(changed.title, for: changed.text)
                    dataStore.savePromptSnippet(changed)
                    editing = nil
                }
            }
            .controlSize(.small)
        }
    }

    private var blanksNote: some View {
        note("{{date}}, {{time}} and {{clipboard}} fill in by themselves. Any other word, like {{language}}, is a blank to type in; Tab goes to the next.")
    }

    private func note(_ text: String) -> some View {
        Text(verbatim: text)
            .font(AppTheme.Typography.captionSecondary)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
