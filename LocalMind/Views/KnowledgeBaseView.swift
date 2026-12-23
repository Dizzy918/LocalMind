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
    @State private var importError: String?
    @State private var isAskingForWebPage = false
    @State private var webPageAddress = ""
    @State private var isFetchingWebPage = false
    /// Which file of an import is being read, for the button that started
    /// it. Reading a long scan takes minutes before any indexing begins, and
    /// nothing showed that anything was happening.
    @State private var importProgress: (file: Int, of: Int)?
    /// How much of a long scan or recording is read.
    @State private var fileProgress: Double?
    @State private var readingFile: Task<String?, Never>?
    /// The import ends after the file being added: a folder of thousands of
    /// files dropped by mistake had to run to its end. Asked, not cancelled,
    /// or that last file would be indexed only in part.
    @State private var isStoppingImport = false
    @State private var isDropTargeted = false
    /// Outcome of the last rebuild, shown inline so a partial result is stated
    /// rather than looking like a clean success.
    @State private var rebuildSummary: String?
    // "New collection…" prompt state: which document it's for + the name field.
    @State private var collectionPromptDocument: KnowledgeDocument?
    @State private var newCollectionName = ""
    @State private var documentFilter = ""
    /// The collection being renamed, and the name typed for it.
    @State private var collectionBeingRenamed: String?
    @State private var collectionRenameText = ""
    /// A collection waiting on "Delete its documents?".
    @State private var collectionPendingDeletion: String?
    /// A document waiting on "Remove?": its text and embeddings go, and
    /// bringing it back means adding and indexing it again.
    @State private var documentPendingDeletion: KnowledgeDocument?
    @State private var documentOnShow: KnowledgeDocument?
    /// A watched folder waiting on "Stop watching?": all it added goes. One
    /// click on its ✕ used to take out every document in it.
    @State private var folderPendingRemoval: String?
    /// "Clear all" waiting on an answer. One click used to empty the library.
    @State private var isConfirmingClear = false

    /// Documents shown in the list: filtered by the search field and sorted
    /// newest-first so recent imports are visible without scrolling.
    private var visibleDocuments: [KnowledgeDocument] {
        let sorted = store.documents.sorted { $0.addedAt > $1.addedAt }
        return sorted.filter { Self.document($0, matches: documentFilter) }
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

            if let importError {
                Label(importError, systemImage: "exclamationmark.triangle")
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(AppTheme.Colors.statusOffline)
            }
        }
        .padding(AppTheme.Spacing.lg)
        .frame(width: 520, height: 480)
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 10)
                    .stroke(AppTheme.Colors.accentPrimary, style: StrokeStyle(lineWidth: 2, dash: [6]))
                    .padding(4)
            }
        }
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
            get: { collectionPromptDocument != nil },
            set: { if !$0 { collectionPromptDocument = nil } }
        )) {
            TextField("Collection name", text: $newCollectionName)
            Button("Cancel", role: .cancel) { collectionPromptDocument = nil }
            Button("Create") {
                if let document = collectionPromptDocument {
                    store.setCollection(newCollectionName, for: document)
                }
                collectionPromptDocument = nil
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
            Text(store.collectionHasWatchedFiles(name)
                 ? "“\(name)” and its documents are removed from the knowledge base. Files from a watched folder stay out while they're in the folder; the files on disk aren't touched."
                 : "“\(name)” and its documents are removed from the knowledge base. The files on disk aren't touched.")
        }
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
                    Button("Rename…") {
                        collectionRenameText = name
                        collectionBeingRenamed = name
                    }
                    Button("Ungroup Documents") {
                        store.dissolveCollection(name, deletingDocuments: false)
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
                    .buttonStyle(.plain)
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
            await store.addWatchedFolder(url)
            useKnowledgeBase = true
        }
        #endif
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Your Documents")
                    .font(AppTheme.Typography.headline)
                Text("Add documents — PDF, Word, PowerPoint, Excel, EPUB, text, code — images or web pages; LocalMind pulls in the relevant parts when you chat. Everything is indexed and stored on-device.")
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button("Done", action: onClose)
                .keyboardShortcut(.cancelAction)
        }
    }

    private var toggleRow: some View {
        HStack(spacing: AppTheme.Spacing.md) {
            Toggle(isOn: $useKnowledgeBase) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Use my documents in chats")
                        .font(AppTheme.Typography.body)
                    Text(store.isEmpty
                         ? "Add a document to enable this."
                         : "\(Self.count(store.documents.count, "document")) · \(Self.count(store.totalChunks, "chunk")) indexed")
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
                if isFetchingWebPage {
                    HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Downloading…") }
                } else if let importProgress {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(importLabel(importProgress))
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
            .disabled(store.isIndexing || isFetchingWebPage || importProgress != nil || !store.isAvailable)

            if importProgress != nil {
                Button("Stop") {
                    isStoppingImport = true
                    readingFile?.cancel()
                }
                    .controlSize(.small)
                    .disabled(isStoppingImport)
                    .help("Stop adding files; the ones already in stay")
            }
        }
    }

    private func importLabel(_ progress: (file: Int, of: Int)) -> String {
        guard progress.of > 0 else { return "Looking…" }
        let label = progress.of == 1 ? "Adding…" : "Adding \(progress.file) of \(progress.of)…"
        guard let fileProgress else { return label }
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
                    Text(collectionSummary)
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(.secondary)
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
                    TextField("Filter by name or collection…", text: $documentFilter)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                    if !documentFilter.isEmpty {
                        Button {
                            documentFilter = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear filter")
                    }
                }
                .padding(.horizontal, AppTheme.Spacing.sm)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 6).fill(AppTheme.Colors.backgroundTertiary))
            }

            if visibleDocuments.isEmpty {
                Text("No document matches “\(documentFilter)”.")
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                scrollableDocuments
            }
        }
    }

    /// What can be done with a document. It was only in the right-click menu,
    /// where few would look for "Update from Web" or a collection.
    @ViewBuilder
    private func actions(for document: KnowledgeDocument) -> some View {
        Button("Show Text") { documentOnShow = document }
        Menu("Move to collection") {
            ForEach(store.collections, id: \.self) { collection in
                Button(collection) { store.setCollection(collection, for: document) }
            }
            if !store.collections.isEmpty { Divider() }
            Button("New collection…") {
                newCollectionName = ""
                collectionPromptDocument = document
            }
            if document.collection != nil {
                Divider()
                Button("Remove from collection") { store.setCollection(nil, for: document) }
            }
        }
        #if os(macOS)
        if let address = document.webAddress, let url = URL(string: address) {
            Button("Open Web Page") { NSWorkspace.shared.open(url) }
            // What's kept is the page as it was that day.
            Button("Update from Web") { addWebPages([url]) }
                .disabled(isFetchingWebPage)
        }
        if let path = document.sourcePath, FileManager.default.fileExists(atPath: path) {
            Button("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            }
        }
        #endif
        Divider()
        Button("Remove…", role: .destructive) {
            documentPendingDeletion = document
        }
    }

    private var scrollableDocuments: some View {
        ScrollView {
            LazyVStack(spacing: 6) {
                ForEach(visibleDocuments) { document in
                    HStack(spacing: AppTheme.Spacing.sm) {
                        Image(systemName: document.webAddress == nil ? "doc.text" : "globe")
                            .accessibilityHidden(true)
                            .foregroundStyle(AppTheme.Colors.accentPrimary)
                            .frame(width: 20)
                            .help(document.webAddress ?? "")
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(document.name)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(AppTheme.Colors.textPrimary)
                                    .lineLimit(1)
                                if let collection = document.collection {
                                    Text(collection)
                                        .lineLimit(1)
                                        .font(.system(size: 10, weight: .medium))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1)
                                        .background(Capsule().fill(AppTheme.Colors.accentPrimary.opacity(0.15)))
                                        .foregroundStyle(AppTheme.Colors.accentPrimary)
                                }
                                if let path = document.sourcePath {
                                    Image(systemName: "folder.badge.gearshape")
                                        .accessibilityLabel("From a watched folder")
                                        .font(.system(size: 10))
                                        .foregroundStyle(AppTheme.Colors.textTertiary)
                                        .help("Synced from a watched folder: \(path)")
                                }
                            }
                            Text("\(Self.count(document.chunkCount, "chunk")) · added \(document.addedAt.formatted(date: .abbreviated, time: .omitted))")
                                .font(AppTheme.Typography.captionSecondary)
                                .foregroundStyle(.secondary)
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
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help("Remove document")
                        .accessibilityLabel("Remove \(document.name)")
                    }
                    .padding(AppTheme.Spacing.sm)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(AppTheme.Colors.backgroundSecondary.opacity(0.5))
                    )
                    .contextMenu { actions(for: document) }
                }
            }
        }
        .sheet(item: $documentOnShow) { document in
            DocumentTextView(document: document, text: store.text(of: document)) { documentOnShow = nil }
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
                 : document.webAddress != nil
                 ? "Answers stop drawing on it. Adding it back means downloading the page again, as it is then."
                 : "Answers stop drawing on it, and adding it back means indexing it again. The file on disk isn't touched.")
        }
    }

    private func addDocuments() {
        #if os(macOS)
        let panel = NSOpenPanel()
        // Everything the importer reads. Listing only PDF and text left Word,
        // EPUB and image files greyed out, though they import fine.
        panel.allowedContentTypes = DocumentImporter.pickableExtensions
            .compactMap { UTType(filenameExtension: $0) } + [.folder]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.title = "Add documents to your knowledge base"
        panel.message = "Pick files or a folder — subfolders are scanned for documents, images and code."
        guard panel.runModal() == .OK else { return }
        importURLs(panel.urls)
        #endif
    }

    /// Downloads a page the user typed in and indexes its text under the
    /// page's title.
    private func addWebPage(_ input: String) {
        // Several pasted at once are added one after another.
        guard let urls = WebPageImporter.webAddresses(from: input) else {
            importError = "That isn't a web address — try something like https://example.com/article. To add several, put spaces between them."
            return
        }
        addWebPages(urls)
    }

    /// Downloads and indexes pages one after another — typed in, or links
    /// dragged in from a browser.
    private func addWebPages(_ urls: [URL]) {
        guard !urls.isEmpty, !isFetchingWebPage else { return }
        importError = nil
        isFetchingWebPage = true
        Task {
            defer { isFetchingWebPage = false }
            var problems: [String] = []
            for url in urls {
                do {
                    let page = try await WebPageImporter.fetch(url)
                    if await store.addDocument(name: page.name, text: page.text, webAddress: url.absoluteString) > 0 {
                        useKnowledgeBase = true
                    } else {
                        problems.append("Couldn't index \(page.name) — its search model isn't available right now.")
                    }
                } catch {
                    problems.append(urls.count == 1 ? error.localizedDescription : "\(url.host ?? url.absoluteString): \(error.localizedDescription)")
                }
            }
            importError = problems.isEmpty ? nil : problems.joined(separator: "\n")
        }
    }

    /// Imports a mix of files and folders. Folders are scanned recursively; each
    /// supported file is extracted and indexed, with a summary of any failures.
    private func importURLs(_ urls: [URL]) {
        // A second drop while one import runs would lose track of the first.
        guard importProgress == nil else {
            importError = "Still adding the last files. Try again when they're in."
            return
        }
        importError = nil
        importProgress = (0, 0)
        isStoppingImport = false
        Task {
            KeepAwake.shared.jobStarted()
            defer {
                KeepAwake.shared.jobEnded()
                importProgress = nil
                fileProgress = nil
            }
            // In the background: looking through a big folder froze the window.
            let files = await Task.detached(priority: .userInitiated) { Self.namedFiles(in: urls) }.value
            guard !files.isEmpty else {
                importError = "Nothing LocalMind can read in that selection — it takes documents (PDF, Word, PowerPoint, Excel, EPUB, web pages, emails, subtitles, notebooks, text), images and code."
                return
            }
            var failures: [String] = []
            var anyAdded = false
            for (index, (url, name)) in files.enumerated() {
                if isStoppingImport { break }
                importProgress = (index + 1, files.count)
                fileProgress = nil
                let reading = Task {
                    await DocumentImporter.extractTextInBackground(from: url) { fraction in
                        Task { @MainActor in
                            if importProgress?.file == index + 1 { fileProgress = fraction }
                        }
                    }
                }
                readingFile = reading
                let text = await reading.value
                if isStoppingImport { break }
                guard let text,
                      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      await store.addDocument(name: name, text: text) > 0 else {
                    failures.append(DocumentImporter.isTooLargeToRead(url) ? "\(name) (over 50 MB)"
                        : DocumentImporter.isPasswordProtected(url) ? "\(name) (needs a password)" : name)
                    continue
                }
                anyAdded = true
            }
            if anyAdded { useKnowledgeBase = true }
            if failures.isEmpty {
                importError = nil
            } else {
                let shown = failures.prefix(3).joined(separator: ", ")
                importError = "Couldn't index \(failures.count) file\(failures.count == 1 ? "" : "s"): \(shown)\(failures.count > 3 ? "…" : "")"
            }
        }
    }

    /// The files to import from a selection, with the names they get. A
    /// folder's are named by their path in it ("notes/2024/plan.md"): by file
    /// name alone, a second README.md replaced the first.
    nonisolated static func namedFiles(in urls: [URL]) -> [(url: URL, name: String)] {
        var files: [(url: URL, name: String)] = []
        for url in urls {
            let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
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
            if !collected.isEmpty { importURLs(collected) }
            addWebPages(links)
        }
        return true
    }

}
