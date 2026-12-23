//
//  ProjectEditorView.swift
//  LocalMind
//
//  Created by Radoslav Slavov on 14.07.26.
//

import SwiftUI

/// Create/edit sheet for a project — the workspace defaults every
/// conversation inside will inherit.
struct ProjectEditorView: View {
    let dataStore: DataStore
    let onSave: (Project) -> Void
    let onCancel: () -> Void

    private let existing: Project?

    @State private var name: String
    @FocusState private var isNameFocused: Bool
    @State private var emoji: String
    @State private var agentID: UUID?
    @State private var systemPrompt: String
    @State private var restrictCollections: Bool
    @State private var selectedCollections: Set<String>
    /// Files picked here, added once the project is saved.
    @State private var newFiles: [URL] = []

    init(
        project: Project?,
        dataStore: DataStore,
        onSave: @escaping (Project) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.existing = project
        self.dataStore = dataStore
        self.onSave = onSave
        self.onCancel = onCancel
        _name = State(initialValue: project?.name ?? "")
        _emoji = State(initialValue: project?.emoji ?? "📁")
        // An agent that has since been deleted would leave the picker with
        // a selection it can't show; the project falls back to the default.
        _agentID = State(initialValue: project?.agentID.flatMap { id in
            dataStore.agents.contains { $0.id == id } ? id : nil
        })
        _systemPrompt = State(initialValue: project?.systemPrompt ?? "")
        _restrictCollections = State(initialValue: project?.knowledgeCollections != nil)
        _selectedCollections = State(initialValue: Set(project?.knowledgeCollections ?? []))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
            VStack(alignment: .leading, spacing: 2) {
                Text(existing == nil ? "New Project" : "Edit Project")
                    .font(AppTheme.Typography.title2)
                Text("Chats in a project inherit its agent, knowledge collections, and context — change them here and every chat inside follows.")
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Form {
                HStack(spacing: AppTheme.Spacing.sm) {
                    TextField("Emoji", text: $emoji)
                        .frame(width: 100)
                    TextField("Name", text: $name)
                        .focused($isNameFocused)
                }

                Picker("Default agent", selection: $agentID) {
                    Text("Default assistant").tag(UUID?.none)
                    ForEach(dataStore.agents) { agent in
                        Text("\(agent.emoji) \(agent.name)").tag(Optional(agent.id))
                    }
                }
                .help("Answers every chat in this project unless a chat picks its own agent")

                VStack(alignment: .leading, spacing: 4) {
                    Text("Project context (added to every chat)")
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(.secondary)
                    TextEditor(text: $systemPrompt)
                        .accessibilityLabel("Project context")
                        .font(.system(size: 12))
                        .frame(height: 90)
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(AppTheme.Colors.divider, lineWidth: 1)
                        )
                }

                filesRow

                let collections = KnowledgeBaseStore.shared.collections
                if !collections.isEmpty {
                    Toggle("Limit knowledge to specific collections", isOn: $restrictCollections)
                    if restrictCollections {
                        CollectionChoice(collections: collections, selected: $selectedCollections)
                    }
                }
            }

            HStack {
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                SaveButton(isDisabled: name.trimmingCharacters(in: .whitespaces).isEmpty) { save() }
            }
        }
        .padding(AppTheme.Spacing.xl)
        .frame(width: 480)
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            guard store.isAvailable, !files.isEmpty else { return false }
            addFiles(files)
            return true
        }
        // Typing the name used to go into the emoji field, the first one.
        .onAppear { isNameFocused = true }
    }

    private var store: KnowledgeBaseStore { .shared }

    private var filesRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Files its chats answer from")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Add Files…") { addFiles(KnowledgeBaseView.pickedFiles(title: "Add files to the project")) }
                    .controlSize(.small)
                    .disabled(!store.isAvailable)
                    .help("Pick files or a folder, or drop them here")
            }
            if newFiles.isEmpty {
                Text(filesSummary)
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(newFiles.prefix(4), id: \.self) { url in
                    HStack(spacing: AppTheme.Spacing.sm) {
                        Image(systemName: url.hasDirectoryPath ? "folder" : "doc.text")
                            .accessibilityHidden(true)
                        Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                        Button {
                            newFiles.removeAll { $0 == url }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .buttonStyle(.roomy)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Leave out \(url.lastPathComponent)")
                    }
                    .font(AppTheme.Typography.caption)
                }
                Text(newFiles.count > 4 ? "and \(newFiles.count - 4) more. Added when you save." : "Added when you save.")
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// What the project's chats answer from as it is.
    private var filesSummary: String {
        let own = Set(existing?.knowledgeCollections ?? []).intersection(store.collections)
        guard !own.isEmpty else { return "None yet. With files of its own, a project's chats keep to those." }
        let count = own.reduce(0) { $0 + store.documentCount(inCollection: $1) }
        return "\(KnowledgeBaseView.count(count, "document")) in \(own.sorted().formatted(.list(type: .and)))"
    }

    private func addFiles(_ urls: [URL]) {
        newFiles += urls.filter { !newFiles.contains($0) }
    }

    private func save() {
        var project = existing ?? Project(name: name)
        project.name = name.trimmingCharacters(in: .whitespaces)
        let trimmedEmoji = emoji.trimmingCharacters(in: .whitespacesAndNewlines)
        project.emoji = trimmedEmoji.isEmpty ? "📁" : String(trimmedEmoji.prefix(2))
        project.agentID = agentID
        let trimmedPrompt = systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        project.systemPrompt = trimmedPrompt.isEmpty ? nil : trimmedPrompt
        // An empty restriction would read as "no filter" downstream — the
        // opposite of what the toggle promises — so it falls back to nil (all).
        // Only collections that still exist: one deleted since was still
        // saved, though no toggle showed it, and a project left limited to
        // nothing but it found nothing at all.
        let existingCollections = Set(KnowledgeBaseStore.shared.collections)
        let collections = selectedCollections.intersection(existingCollections).sorted()
        project.knowledgeCollections = (restrictCollections && !collections.isEmpty) ? collections : nil
        // Files still being added since this opened gave it their collection.
        let current = dataStore.project(withID: project.id)?.knowledgeCollections ?? []
        let arrived = current.filter { existing?.knowledgeCollections?.contains($0) != true }
        if !arrived.isEmpty {
            project.knowledgeCollections = Set((project.knowledgeCollections ?? []) + arrived).sorted()
        }
        onSave(project)
        if !newFiles.isEmpty {
            Task { [newFiles, dataStore, store] in
                await store.imports.add(newFiles, to: store, for: project, in: dataStore)
            }
        }
    }
}
