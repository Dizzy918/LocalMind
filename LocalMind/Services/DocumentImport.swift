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
    /// The project whose files are being added now, for its row.
    private(set) var projectID: UUID?
    /// What went wrong with a project's files, said over the main window:
    /// they weren't added from the sheet that shows `problem`.
    var projectProblem: String?
    @ObservationIgnored private var readingFile: Task<String?, Never>?

    /// Files picked together, and where they go.
    private struct Batch {
        let urls: [URL]
        var collection: String?
        var projectID: UUID?
        /// Called as each file is in.
        var onAdded: (() -> Void)?
    }

    @ObservationIgnored private var waiting: [Batch] = []

    var isRunning: Bool { progress != nil || isFetchingWebPage }

    func stop() {
        isStopping = true
        waiting = []
        readingFile?.cancel()
    }

    /// Downloads and indexes pages one after another — typed in, or links
    /// dragged in from a browser.
    func addWebPages(_ urls: [URL], to store: KnowledgeBaseStore) async {
        guard !urls.isEmpty, !isFetchingWebPage else { return }
        problem = nil
        isFetchingWebPage = true
        defer { isFetchingWebPage = false }
        var problems: [String] = []
        for url in urls {
            do {
                let page = try await WebPageImporter.fetch(url)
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

    /// Adds files for a project's chats to answer from: they go into a
    /// collection of its own, which the project keeps to from the first file
    /// on. That took finding Your Documents, making a collection there, moving
    /// each file into it, and then picking it in the project.
    func add(_ urls: [URL], to store: KnowledgeBaseStore, for project: Project, in dataStore: DataStore) async {
        let collection = Self.collection(for: project, existing: store.collections)
        await add(Batch(urls: urls, collection: collection, projectID: project.id) {
            guard var current = dataStore.project(withID: project.id),
                  current.knowledgeCollections?.contains(collection) != true else { return }
            current.knowledgeCollections = (current.knowledgeCollections ?? []) + [collection]
            dataStore.saveProject(current)
        }, to: store)
    }

    /// Where a project's files go: with those it has, or in a new collection
    /// named after it. Not into another's that happens to have its name.
    nonisolated static func collection(for project: Project, existing: [String]) -> String {
        let own = (project.knowledgeCollections ?? []).filter(existing.contains)
        if own.count == 1 { return own[0] }
        let names = [project.name, "\(project.name) files"] + (2...99).map { "\(project.name) files \($0)" }
        return names.first { own.contains($0) || !existing.contains($0) } ?? project.name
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
            projectID = nil
        }
        var problems: [String] = []
        while !waiting.isEmpty {
            let next = waiting.removeFirst()
            isStopping = false
            progress = (0, 0)
            projectID = next.projectID
            guard let found = await addFiles(of: next, to: store) else { continue }
            problems.append(found)
            problem = problems.joined(separator: "\n")
            if next.projectID != nil { projectProblem = found }
        }
    }

    /// Returns what couldn't be added.
    private func addFiles(of batch: Batch, to store: KnowledgeBaseStore) async -> String? {
        let urls = batch.urls
        // In the background: looking through a big folder froze the window.
        let files = await Task.detached(priority: .userInitiated) { KnowledgeBaseView.namedFiles(in: urls) }.value
        guard !files.isEmpty else {
            return "Nothing LocalMind can read in that selection — it takes documents (PDF, Word, PowerPoint, Excel, EPUB, web pages, emails, subtitles, notebooks, text), images and code."
        }
        var failures: [String] = []
        var wordlessPictures = 0
        for (index, (url, name)) in files.enumerated() {
            if isStopping { break }
            progress = (index + 1, files.count)
            fileProgress = nil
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
                continue
            }
            guard let text,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  await store.addDocument(name: name, text: text, collection: batch.collection, fileModifiedAt: modified, addedFrom: url.path) > 0 else {
                failures.append(DocumentImporter.isTooLargeToRead(url) ? "\(name) (over 50 MB)"
                    : DocumentImporter.isPasswordProtected(url) ? "\(name) (needs a password)" : name)
                continue
            }
            batch.onAdded?()
            // A project's chats use its files whatever the switch says; the
            // other chats needn't start to.
            if batch.projectID == nil { Self.useDocumentsInChats() }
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
