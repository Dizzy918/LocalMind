//
//  DocumentImport.swift
//  LocalMind
//

import Foundation
import Observation
import UniformTypeIdentifiers

/// Files and web pages on their way into the knowledge base.
///
/// Kept with the store, not the sheet: closing the sheet let an import run
/// on, but opened again it showed nothing of it. There was no count, no Stop,
/// and the files that couldn't be read were never named.
@Observable
@MainActor
final class DocumentImport {
    /// What couldn't be added, for the foot of the sheet.
    var problem: String?
    private(set) var isFetchingWebPage = false
    /// Which file of an import is being read. Reading a long scan takes
    /// minutes before any indexing begins.
    private(set) var progress: (file: Int, of: Int)?
    /// How much of a long scan or recording is read.
    private(set) var fileProgress: Double?
    /// The import ends after the file being added: a folder of thousands of
    /// files dropped by mistake had to run to its end. Asked, not cancelled,
    /// or that last file would be indexed only in part.
    private(set) var isStopping = false
    /// The project or agent whose files are being added now, for its row.
    private(set) var ownerID: UUID?
    /// What went wrong with its files. They weren't added from the sheet
    /// that shows `problem`.
    var ownerProblem: (id: UUID, name: String, text: String)?
    @ObservationIgnored private var readingFile: Task<String?, Never>?

    /// Files picked together, and where they go.
    private struct Batch {
        let urls: [URL]
        var collection: String?
        var owner: (any FilesOwner)?
        /// Called as each file is in.
        var onAdded: (() -> Void)?
    }

    @ObservationIgnored private var waiting: [Batch] = []
    @ObservationIgnored private var waitingPages: [URL] = []

    /// "3 of 12" while files are being added for this project or agent.
    func label(forOwner id: UUID) -> String? {
        guard ownerID == id, let progress else { return nil }
        return progress.of > 1 ? "\(progress.file) of \(progress.of)" : "Adding…"
    }

    var isRunning: Bool { progress != nil || isFetchingWebPage }

    func stop() {
        isStopping = true
        waiting = []
        readingFile?.cancel()
    }

    /// Downloads and indexes pages one after another — typed in, or links
    /// dragged in from a browser. More of them dropped meanwhile come after
    /// those; they were dropped for nothing.
    func addWebPages(_ urls: [URL], to store: KnowledgeBaseStore) async {
        waitingPages += urls
        guard !waitingPages.isEmpty, !isFetchingWebPage else { return }
        problem = nil
        isFetchingWebPage = true
        defer { isFetchingWebPage = false }
        var problems: [String] = []
        while !waitingPages.isEmpty {
            let url = waitingPages.removeFirst()
            do {
                guard let page = try await BuiltPage.fetchAsking(url) else { continue }
                if await store.addDocument(name: page.name, text: page.text, webAddress: url.absoluteString) > 0 {
                    Self.useDocumentsInChats()
                } else {
                    problems.append("Couldn't index \(page.name) — its search model isn't available right now.")
                }
            } catch {
                problems.append(urls.count == 1 ? error.localizedDescription : "\(url.host ?? url.absoluteString): \(error.localizedDescription)")
            }
        }
        problem = problems.isEmpty ? nil : problems.joined(separator: "\n")
    }

    /// Imports a mix of files and folders. Folders are scanned recursively; each
    /// supported file is extracted and indexed, with a summary of any failures.
    /// Asked for while others are being added, they come after those.
    func add(_ urls: [URL], to store: KnowledgeBaseStore) async {
        await add(Batch(urls: urls), to: store)
    }

    /// Adds files for a project or an agent to answer from: they go into a
    /// collection of its own, which it keeps to from the first file on. That took finding Your Documents, making a collection there, moving
    /// each file into it, and then picking it in the editor.
    func add(_ urls: [URL], to store: KnowledgeBaseStore, for owner: any FilesOwner, in dataStore: DataStore) async {
        // As it is now: saving a new name renames its collection.
        let current: any FilesOwner = dataStore.project(withID: owner.id) ?? dataStore.agent(withID: owner.id) ?? owner
        let collection = Self.collection(for: current, existing: store.collections)
        await add(Batch(urls: urls, collection: collection, owner: owner) {
            dataStore.keep(collection, forOwner: owner.id)
        }, to: store)
    }

    /// Where its files go: with those it has, or in a new collection
    /// named after it. Not into another's that happens to have its name.
    nonisolated static func collection(for owner: any FilesOwner, existing: [String]) -> String {
        let own = (owner.knowledgeCollections ?? []).filter(existing.contains)
        if own.count == 1 { return own[0] }
        let names = [owner.name, "\(owner.name) files"] + (2...99).map { "\(owner.name) files \($0)" }
        return names.first { own.contains($0) || !existing.contains($0) } ?? owner.name
    }

    private func add(_ batch: Batch, to store: KnowledgeBaseStore) async {
        waiting.append(batch)
        guard progress == nil else { return }
        problem = nil
        progress = (0, 0)
        KeepAwake.shared.jobStarted()
        defer {
            KeepAwake.shared.jobEnded()
            progress = nil
            fileProgress = nil
            readingFile = nil
            ownerID = nil
        }
        var problems: [String] = []
        while !waiting.isEmpty {
            let next = waiting.removeFirst()
            isStopping = false
            progress = (0, 0)
            ownerID = next.owner?.id
            guard let found = await addFiles(of: next, to: store) else { continue }
            problems.append(found)
            problem = problems.joined(separator: "\n")
            if let owner = next.owner { ownerProblem = (owner.id, owner.name, found) }
        }
    }

    /// Returns what couldn't be added.
    private func addFiles(of batch: Batch, to store: KnowledgeBaseStore) async -> String? {
        let urls = batch.urls
        // In the background: looking through a big folder froze the window.
        let files = await Task.detached(priority: .userInitiated) { KnowledgeBaseView.namedFiles(in: urls) }.value
        guard !files.isEmpty else {
            return "Nothing LocalMind can read in that selection — it takes documents (PDF, Word, PowerPoint, Excel, Pages, Numbers, Keynote, EPUB, web pages, emails, calendars, contacts, subtitles, notebooks, text), zip archives of them, images and code."
        }
        var failures: [String] = []
        var unread: [String: Date] = [:]
        var wordlessPictures = 0
        /// Those left when the search stopped answering.
        var notReached: [String] = []
        for (index, (url, name)) in files.enumerated() {
            if isStopping { break }
            progress = (index + 1, files.count)
            fileProgress = nil
            if store.hasSyncedFile(url, in: batch.collection) {
                batch.onAdded?()
                continue
            }
            // Before it's read: a change made meanwhile is then noticed.
            let modified = DocumentImporter.modified(url.path)
            let reading = Task {
                await DocumentImporter.extractTextInBackground(from: url, keepingPages: true) { fraction in
                    Task { @MainActor in
                        if self.progress?.file == index + 1 { self.fileProgress = fraction }
                    }
                }
            }
            readingFile = reading
            let text = await reading.value
            if isStopping { break }
            // A folder's icons and photos aren't files that went wrong: they
            // were listed as ones that "couldn't be indexed".
            if text?.contains(where: { !$0.isWhitespace }) != true, files.count > 1, Self.isPicture(url) {
                wordlessPictures += 1
                unread[url.path] = modified
                continue
            }
            let isAdded: Bool
            if let text, text.contains(where: { !$0.isWhitespace }) {
                isAdded = await store.addDocument(name: name, text: text, collection: batch.collection, fileModifiedAt: modified, addedFrom: url.path) > 0
                // With Ollama closed, every file of a folder was read to its
                // end, scans too, and then only said to have failed.
                if !isAdded, await !store.isSearchAnswering() {
                    notReached = files[index...].map(\.name)
                    break
                }
            } else {
                isAdded = false
            }
            guard isAdded else {
                failures.append(DocumentImporter.isTooLargeToRead(url) ? "\(name) (over 50 MB)"
                    : DocumentImporter.isPasswordProtected(url) ? "\(name) (needs a password)"
                    : DocumentImporter.isLockedBook(url) ? "\(name) (locked by its shop)" : name)
                // Not one that was read but couldn't be indexed just now.
                if text?.contains(where: { !$0.isWhitespace }) != true { unread[url.path] = modified }
                continue
            }
            batch.onAdded?()
            // A project or agent uses its files whatever the switch says;
            // the other chats needn't start to.
            if batch.owner == nil { Self.useDocumentsInChats() }
        }
        // A project's folder is followed from here on. Not one that was
        // stopped or cut short: that would add the rest of it after all.
        if !isStopping, notReached.isEmpty, let collection = batch.collection {
            for folder in urls where DocumentImporter.isFolder(folder) {
                await store.keepInStep(folder, with: collection, unread: unread)
            }
        }
        var problems: [String] = []
        if wordlessPictures > 0 {
            problems.append(wordlessPictures == 1 ? "Left out 1 picture with no words in it."
                : "Left out \(wordlessPictures) pictures with no words in them.")
        }
        if !failures.isEmpty {
            let shown = failures.prefix(3).joined(separator: ", ")
            problems.append("Couldn't index \(failures.count) file\(failures.count == 1 ? "" : "s"): \(shown)\(failures.count > 3 ? "…" : "")")
        }
        if let first = notReached.first {
            let what = notReached.count == 1 ? first : "\(notReached.count) files"
            problems.append("Couldn't add \(what): \(store.embedderLabel) isn't answering right now.")
        }
        return problems.isEmpty ? nil : problems.joined(separator: "\n")
    }

    nonisolated private static func isPicture(_ url: URL) -> Bool {
        UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true
    }

    /// Someone who adds a document wants it used.
    private static func useDocumentsInChats() {
        UserDefaults.standard.set(true, forKey: "useKnowledgeBase")
    }
}
