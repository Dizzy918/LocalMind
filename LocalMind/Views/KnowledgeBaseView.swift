//
//  KnowledgeBaseView.swift
//  LocalMind
//
//  Manage the on-device document store used for "chat with your documents".
//

import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
import PDFKit
#endif

struct KnowledgeBaseView: View {
    let store: KnowledgeBaseStore
    /// Agents and projects to update when a collection is renamed.
    var dataStore: DataStore? = nil
    /// Downloads the better search's model.
    var aiManager: AIServiceManager? = nil
    let onClose: () -> Void

    @AppStorage("useKnowledgeBase") private var useKnowledgeBase = false
    @AppStorage("embeddingProvider") private var embeddingProvider = "apple"
    private var imports: DocumentImport { store.imports }
    @State private var isAskingForWebPage = false
    @State private var webPageAddress = ""
    @State private var isDropTargeted = false
    /// Outcome of the last rebuild, shown inline so a partial result is stated
    /// rather than looking like a clean success.
    @State private var rebuildSummary: String?
    // "New collection…" prompt state: which documents it's for + the name field.
    @State private var collectionPromptDocuments: [KnowledgeDocument] = []
    @State private var newCollectionName = ""
    @State private var documentFilter = ""
    /// The one collection to show, picked by its name on a document.
    @State private var pickedCollection: String?
    /// The documents with the filter's words in them, and for which filter
    /// they were looked up.
    @State private var foundInText: (filter: String, documents: [UUID: DocumentWords.Found]) = ("", [:])
    /// The collection being renamed, and the name typed for it.
    @State private var collectionBeingRenamed: String?
    @State private var collectionRenameText = ""
    /// A collection waiting on "Delete its documents?".
    @State private var collectionPendingDeletion: String?
    /// Asked about only when a project or agent answers from it.
    @State private var collectionPendingUngrouping: String?
    /// A document waiting on "Remove?": its text and embeddings go, and
    /// bringing it back means adding and indexing it again.
    @State private var documentPendingDeletion: KnowledgeDocument?
    /// The documents a filter found, waiting on the same.
    @State private var documentsPendingDeletion: [KnowledgeDocument] = []
    @State private var textOnShow: TextOnShow?

    /// A document whose text is open, and the words to come to in it. One
    /// value: the sheet is made with the words as they were before otherwise.
    private struct TextOnShow: Identifiable {
        let document: KnowledgeDocument
        let finding: String
        var id: UUID { document.id }
    }
    /// A watched folder waiting on "Stop watching?": all it added goes. One
    /// click on its ✕ used to take out every document in it.
    @State private var folderPendingRemoval: String?
    /// "Clear all" waiting on an answer. One click used to empty the library.
    @State private var isConfirmingClear = false

    /// Documents shown in the list: filtered by the search field and sorted
    /// newest-first so recent imports are visible without scrolling. Those
    /// that only have the words in their text come after.
    private var visibleDocuments: [KnowledgeDocument] {
        let only = shownCollection
        let sorted = store.documents.filter { only == nil || $0.collection == only }.sorted { $0.addedAt > $1.addedAt }
        let named = sorted.filter { Self.document($0, matches: documentFilter) }
        guard foundInText.filter == documentFilter, !foundInText.documents.isEmpty else { return named }
        let ids = Set(named.map(\.id))
        return named + sorted.filter { foundInText.documents[$0.id] != nil && !ids.contains($0.id) }
    }

    /// Whether every word of `filter` is in the document's name or collection,
    /// in any order, ignoring case and accents — "report q3" finds
    /// "Q3 Report.pdf", and "resume" finds "Résumé.docx".
    nonisolated static func document(_ document: KnowledgeDocument, matches filter: String) -> Bool {
        let haystack = document.name + " " + (document.collection ?? "")
        return filter.split(whereSeparator: \.isWhitespace)
            .allSatisfy { haystack.localizedStandardContains($0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            header
            toggleRow
            embedderRow
            watchedFoldersRow
            Divider()

            if store.documents.isEmpty {
                emptyState
            } else {
                documentList
            }

            if let problem = imports.problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(AppTheme.Colors.statusOffline)
            }
        }
        .padding(AppTheme.Spacing.lg)
        .frame(width: 600, height: 600)
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 10)
                    .stroke(AppTheme.Colors.accentPrimary, style: StrokeStyle(lineWidth: 2, dash: [6]))
                    .padding(4)
            }
        }
        .task { await store.updateChangedFiles() }
        .onDrop(of: [.fileURL, .url], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers)
        }
        .alert("Add a Web Page", isPresented: $isAskingForWebPage) {
            TextField("https://example.com/article", text: $webPageAddress)
            Button("Cancel", role: .cancel) {}
            Button("Add") { addWebPage(webPageAddress) }
        } message: {
            Text("LocalMind downloads the page once and keeps only its text, on this Mac. Paste several addresses to add them all.")
        }
        .alert("New Collection", isPresented: Binding(
            get: { !collectionPromptDocuments.isEmpty },
            set: { if !$0 { collectionPromptDocuments = [] } }
        )) {
            TextField("Collection name", text: $newCollectionName)
            Button("Cancel", role: .cancel) { collectionPromptDocuments = [] }
            Button("Create") {
                store.setCollection(newCollectionName, for: collectionPromptDocuments)
                collectionPromptDocuments = []
            }
        } message: {
            Text("Group documents so agents can retrieve from just this set.")
        }
        .alert("Rename Collection", isPresented: Binding(
            get: { collectionBeingRenamed != nil },
            set: { if !$0 { collectionBeingRenamed = nil } }
        )) {
            TextField("Collection name", text: $collectionRenameText)
            Button("Cancel", role: .cancel) { collectionBeingRenamed = nil }
            Button("Rename") {
                if let old = collectionBeingRenamed,
                   let new = store.renameCollection(old, to: collectionRenameText) {
                    dataStore?.renameKnowledgeCollection(old, to: new)
                }
                collectionBeingRenamed = nil
            }
        } message: {
            Text("Using another collection's name merges the two. Agents and projects that retrieve from it follow the new name.")
        }
        .confirmationDialog(
            "Delete this collection and its documents?",
            isPresented: Binding(
                get: { collectionPendingDeletion != nil },
                set: { if !$0 { collectionPendingDeletion = nil } }
            ),
            titleVisibility: .visible,
            presenting: collectionPendingDeletion
        ) { name in
            let count = store.documentCount(inCollection: name)
            Button("Delete \(count) \(count == 1 ? "Document" : "Documents")", role: .destructive) {
                store.dissolveCollection(name, deletingDocuments: true)
            }
            Button("Cancel", role: .cancel) {}
        } message: { name in
            let readers = dataStore?.readers(ofCollection: name).map { " It's used by \($0)." } ?? ""
            Text(store.collectionHasWatchedFiles(name)
                 ? "“\(name)” and its documents are removed from the knowledge base.\(readers) Files from a watched folder stay out while they're in the folder; the files on disk aren't touched."
                 : "“\(name)” and its documents are removed from the knowledge base.\(readers) The files on disk aren't touched.")
        }
    }

    /// `pickedCollection`, unless it was renamed or deleted meanwhile.
    private var shownCollection: String? {
        pickedCollection.flatMap { store.collections.contains($0) ? $0 : nil }
    }

    /// "3 collections · 2 ungrouped"
    private var collectionSummary: String {
        let count = store.collections.count
        let ungrouped = store.documents.reduce(0) { $0 + ($1.collection == nil ? 1 : 0) }
        let collections = "\(count) \(count == 1 ? "collection" : "collections")"
        return ungrouped > 0 ? "\(collections) · \(ungrouped) ungrouped" : collections
    }

    /// Rename, merge, ungroup or delete whole collections.
    private var collectionsMenu: some View {
        Menu {
            ForEach(store.collections, id: \.self) { name in
                Menu("\(name) (\(store.documentCount(inCollection: name)))") {
                    Button("Show Only These") { pickedCollection = name }
                    Button("Rename…") {
                        collectionRenameText = name
                        collectionBeingRenamed = name
                    }
                    Button("Ungroup Documents") {
                        if dataStore?.readers(ofCollection: name) != nil {
                            collectionPendingUngrouping = name
                        } else {
                            store.dissolveCollection(name, deletingDocuments: false)
                        }
                    }
                    Divider()
                    Button("Delete Collection and Documents…", role: .destructive) {
                        collectionPendingDeletion = name
                    }
                }
            }
        } label: {
            Label("Collections", systemImage: "rectangle.stack")
                .font(.system(size: 12))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Rename, merge or remove collections")
        .confirmationDialog(
            "Ungroup these documents?",
            isPresented: Binding(
                get: { collectionPendingUngrouping != nil },
                set: { if !$0 { collectionPendingUngrouping = nil } }
            ),
            titleVisibility: .visible,
            presenting: collectionPendingUngrouping
        ) { name in
            Button("Ungroup Documents") { store.dissolveCollection(name, deletingDocuments: false) }
            Button("Cancel", role: .cancel) {}
        } message: { name in
            Text("“\(name)” is used by \(dataStore?.readers(ofCollection: name) ?? ""). The documents stay in Your Documents, but won't be used there any more.")
        }
    }

    // MARK: - Watched Folders

    /// Folders whose files are auto-indexed and kept in sync via FSEvents.
    /// Each folder's documents land in a collection named after it.
    private var watchedFoldersRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: AppTheme.Spacing.sm) {
                Image(systemName: "folder.badge.gearshape")
                    .accessibilityHidden(true)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Text(store.watchedFolders.isEmpty
                     ? "Watch a folder to keep its files indexed automatically"
                     : "Watched folders")
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(.secondary)
                if store.isSyncing {
                    ProgressView().controlSize(.mini)
                }
                Spacer()
                if !store.watchedFolders.isEmpty {
                    Button("Sync now") {
                        Task { await store.syncWatchedFolders() }
                    }
                    .controlSize(.small)
                    .disabled(store.isSyncing)
                    .help("Re-scan watched folders for new, changed, or deleted files")
                }
                Button("Watch folder…") { pickWatchedFolder() }
                    .controlSize(.small)
                    .disabled(!store.isAvailable)
            }
            // More than a few left no room for the documents.
            if store.watchedFolders.count > 3 {
                ScrollView { watchedFolderRows }
                    .frame(height: 66)
            } else {
                watchedFolderRows
            }
        }
        .confirmationDialog(
            "Stop watching “\(folderPendingRemoval.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "")”?",
            isPresented: Binding(
                get: { folderPendingRemoval != nil },
                set: { if !$0 { folderPendingRemoval = nil } }
            ),
            titleVisibility: .visible,
            presenting: folderPendingRemoval
        ) { folder in
            Button("Stop Watching", role: .destructive) { store.removeWatchedFolder(folder) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Its documents are removed from the knowledge base; watching it again means indexing them again. The files on disk aren't touched.")
        }
    }

    private var watchedFolderRows: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(store.watchedFolders, id: \.self) { folder in
                HStack(spacing: AppTheme.Spacing.sm) {
                    Image(systemName: "folder")
                        .accessibilityHidden(true)
                        .font(.system(size: 10))
                        .foregroundStyle(AppTheme.Colors.accentPrimary)
                    Text(URL(fileURLWithPath: folder).lastPathComponent)
                        .font(AppTheme.Typography.captionSecondary)
                        .help(folder)
                    let collection = store.collection(ofFolder: folder)
                    if let collection, collection != URL(fileURLWithPath: folder).lastPathComponent {
                        Text("in \(collection)")
                            .font(AppTheme.Typography.captionSecondary)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    let leftOut = store.excludedFileCount(inFolder: folder)
                    if leftOut > 0 {
                        Button("\(leftOut) left out") {
                            Task { await store.includeExcludedFiles(inFolder: folder) }
                        }
                        .buttonStyle(.plain)
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(AppTheme.Colors.accentPrimary)
                        .disabled(store.isSyncing)
                        .help("Files you deleted from the knowledge base stay out while they're in the folder. Click to index them again.")
                    }
                    Spacer()
                    Button {
                        folderPendingRemoval = folder
                    } label: {
                        Image(systemName: "xmark.circle").font(.system(size: 10))
                    }
                    .buttonStyle(.roomy)
                    .foregroundStyle(.secondary)
                    .help("Stop watching and remove its documents")
                    .accessibilityLabel("Stop watching \(URL(fileURLWithPath: folder).lastPathComponent)")
                }
                .padding(.leading, AppTheme.Spacing.lg)
            }
        }
    }

    private func pickWatchedFolder() {
        #if os(macOS)
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.title = "Watch a folder"
        panel.message = "Supported files in this folder are indexed now and kept in sync as they change."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            // Before the first files are read: with many, chats answered
            // without them until the last one was in.
            useKnowledgeBase = true
            await store.addWatchedFolder(url)
        }
        #endif
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Your Documents")
                    .font(AppTheme.Typography.headline)
                Text("Add documents — PDF, Word, PowerPoint, Excel, Pages, Numbers, Keynote, EPUB, text, code — images or web pages; LocalMind pulls in the relevant parts when you chat. Everything is indexed and stored on-device.")
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button("Done") {
                // Read, so it isn't there again next time.
                if !imports.isRunning { imports.problem = nil }
                onClose()
            }
                .keyboardShortcut(.cancelAction)
        }
    }

    private var toggleRow: some View {
        HStack(spacing: AppTheme.Spacing.md) {
            Toggle(isOn: $useKnowledgeBase) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Use my documents")
                        .font(AppTheme.Typography.body)
                    Text(store.isEmpty
                         ? "Add a document to enable this."
                         : "\(Self.count(store.documents.count, "document")) · \(Self.count(store.totalChunks, "passage"))")
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)
            .disabled(store.isEmpty)

            Spacer()

            // Web pages were behind a small arrow at the button's end, which
            // had no name for VoiceOver either.
            Menu {
                Button {
                    addDocuments()
                } label: {
                    Label("Files or Folder…", systemImage: "doc")
                }
                Button {
                    webPageAddress = ""
                    isAskingForWebPage = true
                } label: {
                    Label("Web Page…", systemImage: "globe")
                }
            } label: {
                if imports.isFetchingWebPage {
                    HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Downloading…") }
                } else if let progress = imports.progress {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(importLabel(progress))
                            .monospacedDigit()
                    }
                } else if let rebuilding = store.rebuildProgress {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Rebuilding \(rebuilding.document) of \(rebuilding.of)…")
                            .monospacedDigit()
                    }
                } else if store.isIndexing {
                    HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Indexing…") }
                } else {
                    Label("Add Documents", systemImage: "plus")
                }
            }
            .fixedSize()
            .help("Add files, a folder or a web page")
            .disabled(store.isIndexing || imports.isFetchingWebPage || imports.progress != nil || !store.isAvailable)

            if imports.progress != nil {
                Button("Stop") { imports.stop() }
                    .controlSize(.small)
                    .disabled(imports.isStopping)
                    .help("Stop adding files; the ones already in stay")
            }
        }
    }

    private func importLabel(_ progress: (file: Int, of: Int)) -> String {
        guard progress.of > 0 else { return "Looking…" }
        let label = progress.of == 1 ? "Adding…" : "Adding \(progress.file) of \(progress.of)…"
        guard let fileProgress = imports.fileProgress else { return label }
        return label + " " + fileProgress.formatted(.percent.precision(.fractionLength(0)))
    }

    /// Whether the picked embedder differs from what the library was indexed
    /// with — which a rebuild (not a wipe) is now the way to resolve.
    private var needsEmbedderSwitch: Bool {
        // By name: a library indexed before passages were marked for the
        // model is still the same model's.
        !store.isEmpty && EmbedderID.label(selectedEmbedderID) != store.embedderLabel
    }

    /// The picker's selection as a store embedder id.
    private var selectedEmbedderID: String {
        embeddingProvider == "ollama" ? EmbedderID.ollama("nomic-embed-text", marksTask: true) : "apple"
    }

    /// The names more than one document has.
    nonisolated static func sharedNames(in documents: [KnowledgeDocument]) -> Set<String> {
        var seen = Set<String>()
        return Set(documents.map(\.name).filter { !seen.insert($0).inserted })
    }

    /// "12 passages · added 3 Dec 2026 · updated 23 Dec 2026", with the folder
    /// when another document has the same name.
    nonisolated static func details(of document: KnowledgeDocument, naming namesFolder: Bool) -> String {
        func day(_ date: Date) -> String { date.formatted(date: .abbreviated, time: .omitted) }
        var parts = [count(document.chunkCount, "passage"), "added \(day(document.addedAt))"]
        if document.addedFrom != nil, let changed = document.fileModifiedAt, changed > document.addedAt {
            parts.append("updated \(day(changed))")
        }
        if namesFolder, let path = document.sourcePath ?? document.addedFrom {
            parts.append("in \(URL(fileURLWithPath: path).deletingLastPathComponent().lastPathComponent)")
        }
        return parts.joined(separator: " · ")
    }

    /// "1 document", "3 documents".
    nonisolated static func count(_ number: Int, _ noun: String) -> String {
        "\(number) \(noun)\(number == 1 ? "" : "s")"
    }

    private func rebuild() {
        rebuildSummary = nil
        Task {
            let summary = await store.reindexAll(switchingTo: selectedEmbedderID)
            if summary.interrupted {
                rebuildSummary = summary.rebuilt == 0
                    ? "Ollama stopped answering, so your library is as it was."
                    : "Ollama stopped answering after \(Self.count(summary.rebuilt, "document")). The others are as they were."
            } else if summary.rebuilt == 0 && summary.failed == 0 {
                rebuildSummary = "Couldn't switch or rebuild: \(EmbedderID.label(selectedEmbedderID)) isn't available right now."
            } else if summary.failed > 0 {
                rebuildSummary = "Rebuilt \(Self.count(summary.rebuilt, "document")). \(summary.failed) couldn't be rebuilt."
            } else {
                rebuildSummary = "Rebuilt \(Self.count(summary.rebuilt, "document"))."
            }
        }
    }

    /// Picks the embedding backend. Ollama gives better retrieval; Apple is the
    /// always-available default. Changing it on a non-empty library is a
    /// rebuild, not a wipe.
    private var embedderRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: AppTheme.Spacing.sm) {
                Image(systemName: "cpu")
                    .accessibilityHidden(true)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Text("Document search")
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(.secondary)
                Picker("Document search", selection: $embeddingProvider) {
                    Text("Built-in").tag("apple")
                    Text("With Ollama, more accurate").tag("ollama")
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: 230)
                .disabled(store.isIndexing)

                Spacer()

                if !store.isEmpty {
                    Button(needsEmbedderSwitch ? "Switch Search" : "Rebuild index") {
                        rebuild()
                    }
                    .controlSize(.small)
                    .disabled(store.isIndexing)
                    .help(needsEmbedderSwitch
                          ? "Prepare every document for the search picked here. They all stay."
                          : "Prepare every document again, for improvements made since it was added")

                    Button("Clear all…") { isConfirmingClear = true }
                        .controlSize(.small)
                        .disabled(store.isIndexing)
                        .help("Remove all documents")
                        .confirmationDialog(
                            "Remove all \(store.documents.count) documents from the knowledge base?",
                            isPresented: $isConfirmingClear,
                            titleVisibility: .visible
                        ) {
                            Button("Remove All", role: .destructive) { store.clear() }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text(store.watchedFolders.isEmpty
                                 ? "Bringing them back means adding and indexing them again. The files on disk aren't touched."
                                 : "Bringing them back means adding and indexing them again. Watched folders stay watched, so their files return at the next sync. The files on disk aren't touched.")
                        }
                }
            }

            if !store.isEmpty {
                Text(needsEmbedderSwitch
                     ? "Your documents still use \(store.embedderLabel). Switching prepares them again, and keeps them all."
                     : "Your documents use \(store.embedderLabel).")
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(AppTheme.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let rebuildSummary {
                Text(rebuildSummary)
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(AppTheme.Colors.textTertiary)
            }

            if embeddingProvider == "ollama" {
                if let aiManager {
                    // Picked and downloaded for this library: use it.
                    DocumentSearchModel(aiManager: aiManager) { if needsEmbedderSwitch { rebuild() } }
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: AppTheme.Spacing.sm) {
            Image(systemName: "books.vertical")
                .accessibilityHidden(true)
                .font(.system(size: 34))
                .foregroundStyle(.secondary)
            Text(store.isAvailable ? "No documents yet." : "The built-in document search isn't available on this Mac.")
                .font(AppTheme.Typography.body)
            if store.isAvailable {
                Text("Add a document, spreadsheet or image to start chatting with its contents.")
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var documentList: some View {
        VStack(spacing: AppTheme.Spacing.sm) {
            if !store.collections.isEmpty {
                HStack {
                    if let shownCollection {
                        Button { pickedCollection = nil } label: {
                            Label("Only \(shownCollection)", systemImage: "xmark.circle.fill")
                                .lineLimit(1)
                        }
                        .buttonStyle(.roomy)
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(AppTheme.Colors.accentPrimary)
                        .help("Show all documents again")
                    } else {
                        Text(collectionSummary)
                            .font(AppTheme.Typography.captionSecondary)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    collectionsMenu
                }
            }
            // Filter — with dozens of documents, scrolling stops scaling.
            // It stays while it's in use: deleting down to five used to take
            // the field away with its filter still hiding documents.
            if store.documents.count > 5 || !documentFilter.isEmpty {
                HStack(spacing: AppTheme.Spacing.sm) {
                    Image(systemName: "magnifyingglass")
                        .accessibilityHidden(true)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    TextField("Search names, collections and text…", text: $documentFilter)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                    if !documentFilter.isEmpty {
                        let found = visibleDocuments
                        if found.count > 1 { foundMenu(found) }
                        Button {
                            documentFilter = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.roomy)
                        .accessibilityLabel("Clear filter")
                    }
                }
                .padding(.horizontal, AppTheme.Spacing.sm)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 6).fill(AppTheme.Colors.backgroundTertiary))
            }

            if visibleDocuments.isEmpty, foundInText.filter != documentFilter {
                Color.clear
            } else if visibleDocuments.isEmpty {
                Text("No document matches “\(documentFilter)”.")
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                scrollableDocuments
            }
        }
        .task(id: documentFilter) {
            let filter = documentFilter
            // Not for every letter of a word being typed.
            if !filter.isEmpty { try? await Task.sleep(for: .milliseconds(200)) }
            guard !Task.isCancelled else { return }
            let found = filter.isEmpty ? [:] : await store.documents(saying: filter)
            if !Task.isCancelled { foundInText = (filter, found) }
        }
    }

    private func collectionMenu(for documents: [KnowledgeDocument]) -> some View {
        Menu("Move to collection") {
            ForEach(store.collections, id: \.self) { collection in
                Button(collection) { store.setCollection(collection, for: documents) }
            }
            if !store.collections.isEmpty { Divider() }
            Button("New collection…") {
                newCollectionName = ""
                collectionPromptDocuments = documents
            }
            if documents.contains(where: { $0.collection != nil }) {
                Divider()
                Button("Remove from collection") { store.setCollection(nil, for: documents) }
            }
        }
    }

    /// For every document the filter found: twenty reports went into a
    /// collection, or out, one at a time.
    private func foundMenu(_ found: [KnowledgeDocument]) -> some View {
        Menu("All \(found.count) found") {
            collectionMenu(for: found)
            Divider()
            Button("Remove \(found.count) Documents…", role: .destructive) { documentsPendingDeletion = found }
                .disabled(store.isIndexing)
        }
        .menuStyle(.borderlessButton)
        .font(.system(size: 12))
        .fixedSize()
        .help("Move or remove the documents the filter found")
        .confirmationDialog(
            "Remove \(documentsPendingDeletion.count) documents from the knowledge base?",
            isPresented: Binding(
                get: { !documentsPendingDeletion.isEmpty },
                set: { if !$0 { documentsPendingDeletion = [] } }
            ),
            titleVisibility: .visible,
            presenting: documentsPendingDeletion
        ) { documents in
            Button("Remove \(documents.count) Documents", role: .destructive) { store.deleteDocuments(documents) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Answers stop drawing on them, and adding them back means indexing them again. The files on disk aren't touched.")
        }
    }

    /// What can be done with a document. It was only in the right-click menu,
    /// where few would look for "Update from Web" or a collection.
    @ViewBuilder
    private func actions(for document: KnowledgeDocument) -> some View {
        Button("Show Text") { show(document) }
        // About it alone, where a question in any chat draws on them all.
        // Longer ones don't fit in a message: Reader answers about those.
        if let dataStore, document.chunkCount <= 150 {
            Button("Ask About It…") {
                let file = ComposerAttachment(name: document.name, fullText: store.text(of: document), source: document.file)
                let chat = dataStore.unsentChat(with: [file])
                onClose()
                NotificationCenter.default.post(name: .openUnsentChat, object: chat.id)
            }
        }
        if let dataStore {
            Button("Summarize All of It") {
                var chat = dataStore.newChat(
                    asking: "Summarize \u{201C}\(document.name)\u{201D}: what it is, its main points in order, and anything that has to be done or decided.",
                    title: document.name
                )
                chat.messages[0].wholeReading = WholeReading(documentIDs: [document.id])
                onClose()
                NotificationCenter.default.post(name: .askInNewChat, object: chat)
            }
        }
        if let dataStore, let aiManager { Button("Make Flashcards") {
            StudyMaker.shared.make(document.name, from: store.text(of: document), dataStore: dataStore, aiManager: aiManager)
            onClose()
            // Once this sheet is gone: a window shows one at a time.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                NotificationCenter.default.post(name: .showStudy, object: nil)
            }
        }
        .disabled(StudyMaker.shared.making != nil) }
        if let dataStore, let aiManager { Button("Make Slides") {
            SlideMaker.shared.make(document.name, from: store.text(of: document), dataStore: dataStore, aiManager: aiManager)
            onClose()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                NotificationCenter.default.post(name: .showSlides, object: nil)
            }
        }
        .disabled(SlideMaker.shared.making != nil) }
        ProofreadTextButton(text: { store.text(of: document) }, then: onClose).labelStyle(.titleOnly)
        TranslateTextButton(text: { store.text(of: document) }, then: onClose).labelStyle(.titleOnly)
        MakePodcastButton(about: { (document.name, store.text(of: document)) }, then: onClose).labelStyle(.titleOnly)
        MakeMindMapButton(about: { (document.name, store.text(of: document)) }, then: onClose).labelStyle(.titleOnly)
        if document.noteID == nil, !TableDesk.isTable(document.file) { ReadInReaderButton(document: document, then: onClose) }
        if let file = document.file, TableDesk.isTable(file) {
            OpenInTablesButton {
                $0.open(file)
                onClose()
            }
            .labelStyle(.titleOnly)
        }
        collectionMenu(for: [document])
        #if os(macOS)
        if let note = document.noteID {
            Button("Open Note") {
                onClose()
                NotificationCenter.default.post(name: .openNote, object: note)
            }
        } else if let address = document.webAddress, let url = URL(string: address) {
            Button("Open Web Page") { NSWorkspace.shared.open(url) }
            // What's kept is the page as it was that day.
            Button("Update from Web") { addWebPages([url]) }
                .disabled(imports.isFetchingWebPage)
        }
        if let file = document.file {
            Button("Open File") { NSWorkspace.shared.open(file) }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
        }
        #endif
        Divider()
        Button("Remove…", role: .destructive) {
            documentPendingDeletion = document
        }
    }

    /// Opens a document's text, at the words that were searched for.
    private func show(_ document: KnowledgeDocument) {
        let found = foundInText.filter == documentFilter ? foundInText.documents[document.id] : nil
        textOnShow = TextOnShow(document: document, finding: found?.term ?? "")
    }

    private var scrollableDocuments: some View {
        let shared = Self.sharedNames(in: store.documents)
        return ScrollView {
            LazyVStack(spacing: 6) {
                ForEach(visibleDocuments) { document in
                    HStack(spacing: AppTheme.Spacing.sm) {
                        Image(systemName: document.noteID != nil ? "note.text" : document.webAddress == nil ? "doc.text" : "globe")
                            .accessibilityHidden(true)
                            .foregroundStyle(AppTheme.Colors.accentPrimary)
                            .frame(width: 20)
                            .help(document.noteID != nil ? "One of your notes" : document.webAddress ?? document.addedFrom ?? "")
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(document.name)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(AppTheme.Colors.textPrimary)
                                    .lineLimit(1)
                                if let collection = document.collection {
                                    Button { pickedCollection = collection } label: {
                                        Text(collection)
                                            .lineLimit(1)
                                            .font(.system(size: 10, weight: .medium))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1)
                                            .background(Capsule().fill(AppTheme.Colors.accentPrimary.opacity(0.15)))
                                            .foregroundStyle(AppTheme.Colors.accentPrimary)
                                            .contentShape(Capsule())
                                    }
                                    .buttonStyle(.plain)
                                    .help("Show only “\(collection)”")
                                }
                                if let path = document.sourcePath {
                                    Image(systemName: "folder.badge.gearshape")
                                        .accessibilityLabel("From a watched folder")
                                        .font(.system(size: 10))
                                        .foregroundStyle(AppTheme.Colors.textTertiary)
                                        .help("Synced from a watched folder: \(path)")
                                }
                            }
                            Text(Self.details(of: document, naming: shared.contains(document.name)))
                                .lineLimit(1)
                                .font(AppTheme.Typography.captionSecondary)
                                .foregroundStyle(.secondary)
                            if foundInText.filter == documentFilter, let found = foundInText.documents[document.id] {
                                Button { show(document) } label: {
                                    SearchSnippetView(snippet: found.snippet, term: found.term)
                                        .multilineTextAlignment(.leading)
                                }
                                .buttonStyle(.plain)
                                .help("Show it in the text")
                            }
                        }
                        Spacer()
                        Menu {
                            actions(for: document)
                        } label: {
                            Image(systemName: "ellipsis").font(.system(size: 12))
                        }
                        .menuStyle(.button)
                        .buttonStyle(.plain)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .foregroundStyle(.secondary)
                        .help("Show its text, move it to a collection, and more")
                        .accessibilityLabel("Actions for \(document.name)")
                        Button {
                            documentPendingDeletion = document
                        } label: {
                            Image(systemName: "trash").font(.system(size: 12))
                        }
                        .buttonStyle(.roomy)
                        .foregroundStyle(.secondary)
                        .help("Remove document")
                        .accessibilityLabel("Remove \(document.name)")
                    }
                    .padding(AppTheme.Spacing.sm)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(AppTheme.Colors.backgroundSecondary.opacity(0.5))
                    )
                    .contentShape(Rectangle())
                    .onTapGesture { show(document) }
                    .contextMenu { actions(for: document) }
                }
            }
        }
        .sheet(item: $textOnShow) { shown in
            DocumentTextView(document: shown.document, text: store.text(of: shown.document), finding: shown.finding) {
                textOnShow = nil
            }
        }
        .confirmationDialog(
            "Remove “\(documentPendingDeletion?.name ?? "this document")” from the knowledge base?",
            isPresented: Binding(
                get: { documentPendingDeletion != nil },
                set: { if !$0 { documentPendingDeletion = nil } }
            ),
            titleVisibility: .visible,
            presenting: documentPendingDeletion
        ) { document in
            Button("Remove", role: .destructive) {
                store.deleteDocument(document)
            }
            Button("Cancel", role: .cancel) {}
        } message: { document in
            Text(document.sourcePath != nil
                 ? "Answers stop drawing on it. It stays out while it's in the watched folder; the file on disk isn't touched."
                 : document.noteID != nil
                 ? "Answers stop drawing on it. The note itself stays in Notes."
                 : document.webAddress != nil
                 ? "Answers stop drawing on it. Adding it back means downloading the page again, as it is then."
                 : "Answers stop drawing on it, and adding it back means indexing it again. The file on disk isn't touched.")
        }
    }

    private func addDocuments() {
        let urls = Self.pickedFiles(title: "Add documents to your knowledge base")
        if !urls.isEmpty { importURLs(urls) }
    }

    /// Files and folders picked in a panel; none if it was cancelled.
    static func pickedFiles(title: String) -> [URL] {
        #if os(macOS)
        let panel = NSOpenPanel()
        // Everything the importer reads. Listing only PDF and text left Word,
        // EPUB and image files greyed out, though they import fine.
        panel.allowedContentTypes = DocumentImporter.pickableExtensions
            .compactMap { UTType(filenameExtension: $0) } + [.folder]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.title = title
        panel.message = "Pick files or a folder — subfolders are scanned for documents, images and code."
        return panel.runModal() == .OK ? panel.urls : []
        #else
        return []
        #endif
    }

    /// Downloads a page the user typed in and indexes its text under the
    /// page's title.
    private func addWebPage(_ input: String) {
        // Several pasted at once are added one after another.
        guard let urls = WebPageImporter.webAddresses(from: input) else {
            imports.problem = "That isn't a web address — try something like https://example.com/article. To add several, put spaces between them."
            return
        }
        addWebPages(urls)
    }

    private func addWebPages(_ urls: [URL]) {
        Task { await imports.addWebPages(urls, to: store) }
    }

    private func importURLs(_ urls: [URL]) {
        Task { await imports.add(urls, to: store) }
    }

    /// The files to import from a selection, with the names they get. A
    /// folder's are named by their path in it ("notes/2024/plan.md"): by file
    /// name alone, a second README.md replaced the first.
    nonisolated static func namedFiles(in urls: [URL]) -> [(url: URL, name: String)] {
        var files: [(url: URL, name: String)] = []
        for url in urls {
            let isFolder = DocumentImporter.isFolder(url)
            for file in DocumentImporter.collectSupportedFiles(from: [url]) {
                let name = isFolder
                    ? url.lastPathComponent + "/" + ComposerAttachment.relativePath(of: file, in: url)
                    : file.lastPathComponent
                files.append((file, name))
            }
        }
        return files
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let group = DispatchGroup()
        let lock = NSLock()
        var collected: [URL] = []
        var links: [URL] = []
        for provider in providers {
            // A link dragged from a browser: added as a web page. Files are
            // URLs too, so they're told apart first.
            if !provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
               provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                group.enter()
                provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { item, _ in
                    var url: URL?
                    if let data = item as? Data { url = URL(dataRepresentation: data, relativeTo: nil) }
                    else if let direct = item as? URL { url = direct }
                    if let url, url.scheme == "http" || url.scheme == "https" {
                        lock.lock(); links.append(url); lock.unlock()
                    }
                    group.leave()
                }
                continue
            }
            group.enter()
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                var url: URL?
                if let data = item as? Data { url = URL(dataRepresentation: data, relativeTo: nil) }
                else if let direct = item as? URL { url = direct }
                if let url { lock.lock(); collected.append(url); lock.unlock() }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            // Links saved to the desktop are added as their pages.
            let saved = collected.compactMap(WebPageImporter.address(inLinkFile:))
            let files = collected.filter { WebPageImporter.address(inLinkFile: $0) == nil }
            if !files.isEmpty { importURLs(files) }
            addWebPages(links + saved)
        }
        return true
    }

}

/// File → Your Documents…, over whichever part of the app the window shows.
/// They could only be opened from a chat's own books button.
struct DocumentsCommandReceiver: ViewModifier {
    let dataStore: DataStore
    let aiManager: AIServiceManager
    @State private var isShown = false
    @Environment(\.controlActiveState) private var controlActiveState

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .showDocuments)) { _ in
                // Not key: another window is in front, or a sheet over this one.
                guard controlActiveState == .key else { return }
                isShown = true
            }
            .sheet(isPresented: $isShown) {
                KnowledgeBaseView(store: KnowledgeBaseStore.shared, dataStore: dataStore, aiManager: aiManager) {
                    isShown = false
                }
            }
    }
}
