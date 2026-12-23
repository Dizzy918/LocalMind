//
//  FilesToAdd.swift
//  LocalMind
//

import CoreTransferable
import SwiftUI

/// A project or an agent, with the files its answers draw on.
nonisolated protocol FilesOwner: Sendable {
    var id: UUID { get }
    var name: String { get }
    var knowledgeCollections: [String]? { get }
}

extension Project: FilesOwner {}
extension Agent: FilesOwner {}

@MainActor
extension FilesOwner {
    /// "3 documents in Reports", or nil without files of its own. A
    /// collection of its own name needn't be named again.
    var filesSummary: String? {
        let store = KnowledgeBaseStore.shared
        let own = Set(knowledgeCollections ?? []).intersection(store.collections)
        guard !own.isEmpty else { return nil }
        let count = own.reduce(0) { $0 + store.documentCount(inCollection: $1) }
        let documents = KnowledgeBaseView.count(count, "document")
        return own == [name] ? documents : "\(documents) in \(own.sorted().formatted(.list(type: .and)))"
    }

    /// The collection made for its files: named after it, used by nothing
    /// else, and without files of a folder that wasn't given to it.
    func ownCollection(in dataStore: DataStore, store: KnowledgeBaseStore? = nil) -> String? {
        let store = store ?? .shared
        let others = (dataStore.projects as [any FilesOwner] + dataStore.agents as [any FilesOwner])
            .filter { $0.id != id }
            .flatMap { $0.knowledgeCollections ?? [] }
        return (knowledgeCollections ?? []).first {
            ($0 == name || $0.hasPrefix("\(name) files")) && store.collections.contains($0)
                && !others.contains($0) && !store.collectionHasWatchedFiles($0, besidesItsOwn: true)
        }
    }

    /// Once it's renamed, its files' collection takes the new name too.
    func renameFiles(from old: any FilesOwner, in dataStore: DataStore, store: KnowledgeBaseStore? = nil) {
        let store = store ?? .shared
        // Not while files are on their way to the old name.
        guard name != old.name, store.imports.ownerID != id,
              let collection = old.ownCollection(in: dataStore, store: store),
              !store.collections.contains(where: {
                  $0 != collection && $0.caseInsensitiveCompare(name) == .orderedSame
              }),
              let renamed = store.renameCollection(collection, to: name) else { return }
        dataStore.renameKnowledgeCollection(collection, to: renamed)
    }

    /// Asks for files and adds them.
    func addPickedFiles(in dataStore: DataStore) {
        let files = KnowledgeBaseView.pickedFiles(title: "Add files to \(name)")
        if !files.isEmpty { add(files, in: dataStore) }
    }

    func add(_ files: [URL], in dataStore: DataStore) {
        Task { await KnowledgeBaseStore.shared.imports.add(files, to: .shared, for: self, in: dataStore) }
    }
}

/// What can be dropped on a project in the sidebar: files, which its chats
/// then answer from, and chats, which move there.
nonisolated enum ProjectDrop: Transferable {
    case file(URL)
    /// As ConversationDrag writes them.
    case chats(String)

    static var transferRepresentation: some TransferRepresentation {
        // Files first: one dragged from the Finder can be had as text too.
        ProxyRepresentation(importing: { (url: URL) in ProjectDrop.file(url) })
        ProxyRepresentation(importing: { (text: String) in ProjectDrop.chats(text) })
    }
}

/// What a new chat draws on: the documents switched on for every chat, or
/// those of its agent or project, which are used whatever the switch says.
/// The books icon showed only the switch, so it said "Off" in a project that
/// answered from its files.
struct DocumentsInUse {
    var isOn = false
    var help = "Chat with your documents"

    init(everywhere: Bool, agent: Agent?, project: Project?) {
        let isForAgent = agent?.useKnowledgeBase == true
        let isForProject = project?.knowledgeCollections?.isEmpty == false
        isOn = everywhere || isForAgent || isForProject
        guard isOn else { return }
        // As ChatGenerationService picks them.
        let owner: (any FilesOwner)? = agent?.knowledgeCollections != nil ? agent : project
        help = owner?.filesSummary.map { "This chat answers from \($0)" } ?? "Your documents are being used in chats"
    }
}

/// Heads a new chat in a project: which project it is, and its files. It
/// looked like any other new chat.
struct ProjectWelcome: View {
    let project: Project
    let dataStore: DataStore

    var body: some View {
        VStack(spacing: AppTheme.Spacing.lg) {
            Text(project.emoji)
                .font(.system(size: 40))
                .accessibilityHidden(true)
            Text(project.name)
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(AppTheme.Colors.textPrimary)
                .lineLimit(2)
                .multilineTextAlignment(.center)
            HStack(spacing: AppTheme.Spacing.sm) {
                if let adding = KnowledgeBaseStore.shared.imports.label(forOwner: project.id) {
                    ProgressView().controlSize(.mini)
                    Text(adding).monospacedDigit()
                } else {
                    Text(project.filesSummary.map { "Answers from \($0)" } ?? "Give its chats files to answer from")
                }
                Button("Add Files…") { project.addPickedFiles(in: dataStore) }
                    .controlSize(.small)
                    .disabled(!KnowledgeBaseStore.shared.isAvailable)
                    .help("Pick files or a folder. What's put in the folder later is added too.")
            }
            .font(AppTheme.Typography.caption)
            .foregroundStyle(AppTheme.Colors.textSecondary)
        }
        .padding(.horizontal, AppTheme.Spacing.xl)
    }
}

/// The files of a project or an agent, in its editor: what it has, and what's
/// picked to go in once it's saved.
struct FilesToAdd: View {
    let title: String
    /// Said while it has none.
    let none: String
    let owner: (any FilesOwner)?
    @Binding var files: [URL]

    private var store: KnowledgeBaseStore { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Add Files…") { files.addNew(KnowledgeBaseView.pickedFiles(title: "Add files")) }
                    .controlSize(.small)
                    .disabled(!store.isAvailable)
                    .help("Pick files or a folder, or drop them here. What's put in the folder later is added too.")
            }
            if files.isEmpty {
                Text(owner?.filesSummary ?? none)
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(files.prefix(4), id: \.self) { url in
                    HStack(spacing: AppTheme.Spacing.sm) {
                        Image(systemName: url.hasDirectoryPath ? "folder" : "doc.text")
                            .accessibilityHidden(true)
                        Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                        Button {
                            files.removeAll { $0 == url }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .buttonStyle(.roomy)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Leave out \(url.lastPathComponent)")
                    }
                    .font(AppTheme.Typography.caption)
                }
                Text(files.count > 4 ? "and \(files.count - 4) more. Added when you save." : "Added when you save.")
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

extension [URL] {
    mutating func addNew(_ urls: [URL]) {
        self += urls.filter { !contains($0) }
    }
}

extension View {
    /// Files dropped anywhere on an editor go with the ones picked.
    func takesDroppedFiles(_ files: Binding<[URL]>, then: @escaping () -> Void = {}) -> some View {
        dropDestination(for: URL.self) { urls, _ in
            let dropped = urls.filter(\.isFileURL)
            guard KnowledgeBaseStore.shared.isAvailable, !dropped.isEmpty else { return false }
            files.wrappedValue.addNew(dropped)
            then()
            return true
        }
    }

    /// Says which of an owner's files couldn't be added, over the window
    /// that shows it.
    func saysWhichFilesFailed(forOwner isShownHere: @escaping (UUID) -> Bool) -> some View {
        let imports = KnowledgeBaseStore.shared.imports
        let failure = imports.ownerProblem.flatMap { isShownHere($0.id) ? $0 : nil }
        return alert(
            "Some files weren't added to “\(failure?.name ?? "")”",
            isPresented: Binding(get: { failure != nil }, set: { if !$0 { imports.ownerProblem = nil } }),
            presenting: failure
        ) { _ in
            Button("OK") {}
        } message: { failure in
            Text(failure.text)
        }
    }
}
