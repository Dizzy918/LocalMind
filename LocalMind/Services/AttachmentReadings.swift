//
//  AttachmentReadings.swift
//  LocalMind
//
//  Reads files, folders and pages for a message being written, in a chat's
//  message box or the bubble's.
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// What's being read for the message in one chat's message box. Kept apart
/// from the chat's view: a long recording takes minutes, and looking at
/// another chat meanwhile threw it away.
@MainActor @Observable
final class AttachmentReadings {
    /// A file, folder or page being read for the message.
    struct Reading: Identifiable {
        let id: UUID
        let name: String
        let isRecording: Bool
        let task: Task<Void, Never>
        /// How much of it is done, once that's known.
        var fraction: Double?

        var label: String {
            let doing = (isRecording ? "Listening to " : "Reading ") + name + "…"
            guard let fraction else { return doing }
            return doing + " " + fraction.formatted(.percent.precision(.fractionLength(0)))
        }
    }

    private(set) var waiting: [Reading] = []
    /// Read, and not with the message yet.
    private(set) var arrived: [ComposerAttachment] = []
    /// The message was sent while its files were still being read.
    var sendsWhenRead = false
    /// Goes up when one is done, whatever came of it.
    private(set) var finished = 0

    private static var chats: [UUID: AttachmentReadings] = [:]

    static func of(_ conversationID: UUID) -> AttachmentReadings {
        if let known = chats[conversationID] { return known }
        let new = AttachmentReadings()
        chats[conversationID] = new
        return new
    }

    /// Does `work`, which reads something for the message. It says whether
    /// that came through; if not, a message that was waiting for it stays in
    /// the box. It's given what to tell how far it has got, from 0 to 1.
    func read(_ name: String, isRecording: Bool = false, _ work: @escaping @MainActor (_ progress: @escaping @Sendable (Double) -> Void) async -> Bool) {
        let id = UUID()
        let task = Task { @MainActor in
            let cameThrough = await work { fraction in
                Task { @MainActor in
                    guard let index = self.waiting.firstIndex(where: { $0.id == id }) else { return }
                    self.waiting[index].fraction = max(fraction, self.waiting[index].fraction ?? 0)
                }
            }
            guard let index = waiting.firstIndex(where: { $0.id == id }) else {
                // Called off meanwhile. A chip that was on its way to the
                // knowledge base comes back.
                if !arrived.isEmpty { finished += 1 }
                return
            }
            waiting.remove(at: index)
            if !cameThrough { sendsWhenRead = false }
            finished += 1
        }
        waiting.append(Reading(id: id, name: name, isRecording: isRecording, task: task))
    }

    func add(_ attachment: ComposerAttachment) {
        arrived = ComposerAttachment.adding(attachment, to: arrived)
    }

    /// What has been read, to put with the message.
    func takeArrived() -> [ComposerAttachment] {
        defer { arrived = [] }
        return arrived
    }

    func callOff(_ reading: Reading) {
        reading.task.cancel()
        waiting.removeAll { $0.id == reading.id }
        sendsWhenRead = false
    }
}

extension AttachmentReadings {
    /// The bubble's, which has the one message box for all chats.
    static let bubble = AttachmentReadings()

    /// Stops reading for chats that are deleted.
    static func forget(_ conversationIDs: [UUID]) {
        for id in conversationIDs { chats.removeValue(forKey: id)?.clear() }
    }

    func clear() {
        for reading in waiting { callOff(reading) }
        _ = takeArrived()
    }

    /// Asks for files or folders to attach; none when it's cancelled.
    static func pick() -> [URL] {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image, .folder]
            + DocumentImporter.pickableExtensions.compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canCreateDirectories = false
        panel.title = "Select files or a folder to attach"
        return panel.runModal() == .OK ? panel.urls : []
    }

    /// What was dropped, each to where it goes. Files first, so a Word or PDF
    /// document is read the way the knowledge base reads it; image data
    /// (dragged out of a browser, say) has no file behind it. A link's page
    /// is attached as a file's text is.
    static func take(
        _ providers: [NSItemProvider],
        file: @escaping @MainActor (URL) -> Void,
        page: @escaping @MainActor (URL) -> Void,
        pictureComing: () -> Void = {},
        picture: @escaping @MainActor (NSImage?) -> Void
    ) -> Bool {
        let files = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        if !files.isEmpty {
            for provider in files {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in file(url) }
                }
            }
            return true
        }
        if let provider = providers.first(where: { $0.canLoadObject(ofClass: NSImage.self) }) {
            pictureComing()
            provider.loadObject(ofClass: NSImage.self) { image, _ in
                let image = image as? NSImage
                Task { @MainActor in picture(image) }
            }
            return true
        }
        let links = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.url.identifier) }
        for provider in links {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url, url.scheme == "http" || url.scheme == "https" else { return }
                Task { @MainActor in page(url) }
            }
        }
        return !links.isEmpty
    }

    /// Reads a picked or dropped file or folder that isn't a picture, and
    /// says so when nothing comes of it.
    func readDocument(at url: URL) {
        // A link saved to the desktop stands for its page.
        if let page = WebPageImporter.address(inLinkFile: url) { return readWebPage(page) }
        let values = try? url.resourceValues(forKeys: [.contentTypeKey])
        if DocumentImporter.isFolder(url), values?.contentType?.conforms(to: .package) != true {
            readFolder(at: url)
            return
        }
        let name = url.lastPathComponent
        read(name, isRecording: RecordingText.isRecording(url)) { progress in
            let text = await DocumentImporter.extractTextInBackground(from: url, keepingPages: true, progress: progress)
                .map { DocumentPages.labelled($0, name: name) }?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if Task.isCancelled { return false }
            guard let text, !text.isEmpty else {
                ChatAttachmentFailure.show(
                    fileName: name,
                    reason: DocumentImporter.isTooLargeToRead(url)
                        ? "It’s over 50 MB, more than LocalMind reads as text. Attach part of it instead."
                        : DocumentImporter.isPasswordProtected(url)
                            ? "It needs a password to open. Save a copy without one and attach that."
                            : DocumentImporter.isLockedBook(url)
                            ? "It’s locked by the shop it’s from, and only a Kindle or the Kindle app opens it."
                            : RecordingText.isRecording(url) ? RecordingText.failureReason : nil
                )
                return false
            }
            self.add(ComposerAttachment(name: name, fullText: text, source: url))
            return true
        }
    }

    /// A dropped folder: the files in it LocalMind reads, as one attachment,
    /// each under its path. A folder used to fail as having no text.
    /// Pictures are left out; reading each one's text would take minutes.
    private func readFolder(at url: URL) {
        let name = url.lastPathComponent
        read(name) { progress in
            let found = await Task.detached(priority: .userInitiated) {
                DocumentImporter.collectSupportedFiles(from: [url]).filter {
                    UTType(filenameExtension: $0.pathExtension)?.conforms(to: .image) != true
                }
            }.value
            var files: [(path: String, text: String)] = []
            var characters = 0
            var tried = 0
            for file in found.prefix(ComposerAttachment.folderFileLimit) {
                if Task.isCancelled { return false }
                guard characters < ComposerAttachment.characterLimit else { break }
                tried += 1
                guard let text = await DocumentImporter.extractTextInBackground(from: file, keepingPages: true)
                    .map({ DocumentPages.labelled($0, name: file.lastPathComponent) })?
                    .trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { continue }
                files.append((ComposerAttachment.relativePath(of: file, in: url), text))
                characters += text.count
                progress(Double(tried) / Double(min(found.count, ComposerAttachment.folderFileLimit)))
            }
            guard !files.isEmpty else {
                ChatAttachmentFailure.show(fileName: name, reason: "There's nothing in it LocalMind can read. It reads documents, emails, calendars, contacts, subtitles, notebooks, code and plain-text files; pictures in a folder are left out.")
                return false
            }
            if Task.isCancelled { return false }
            self.add(.folder(named: name, files: files, skipped: found.count - tried, source: url))
            return true
        }
    }

    /// Downloads a dropped web link and attaches the page's readable text.
    func readWebPage(_ url: URL) {
        let name = url.host ?? url.absoluteString
        read(name) { _ in
            do {
                guard let page = try await BuiltPage.fetchAsking(url), !Task.isCancelled else { return false }
                self.add(ComposerAttachment(name: page.name, fullText: page.labelledText, source: url))
                return true
            } catch {
                if !Task.isCancelled {
                    ChatAttachmentFailure.show(fileName: url.absoluteString, reason: error.localizedDescription)
                }
                return false
            }
        }
    }
}
