//
//  RequestFiles.swift
//  LocalMind
//
//  Files and pictures that go with a request typed in the bubble, for an
//  agent team or for a pipeline.
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// What goes with the words of a request. Teams and pipelines took only
/// text, so a document to review had to be pasted in by hand.
@MainActor @Observable
final class RequestFiles {
    var images: [Data] = []
    var attachments: [ComposerAttachment] = []
    let readings: AttachmentReadings

    init(readings: AttachmentReadings? = nil, images: [Data] = [], attachments: [ComposerAttachment] = []) {
        self.images = images
        self.attachments = attachments
        self.readings = readings ?? AttachmentReadings()
    }

    var isEmpty: Bool { images.isEmpty && attachments.isEmpty }

    /// Pictures are looked at, the rest is read as in a chat.
    func attach(_ url: URL) {
        let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType
        if type?.conforms(to: .image) == true, let image = ModelImage.picture(at: url) {
            attach(image)
        } else {
            readings.readDocument(at: url)
        }
    }

    func attach(_ image: NSImage) {
        guard let data = ModelImage.jpegData(from: image) else { return }
        attach(data)
    }

    func attach(_ picture: Data) {
        guard !images.contains(picture), images.count < ChatMessage.maximumImages else { return }
        images.append(picture)
    }

    /// ⌘V. A copied file or picture goes with the request; anything with
    /// text is pasted as text.
    func paste() {
        let pasteboard = NSPasteboard.general
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            urls.forEach { attach($0) }
        } else if pasteboard.string(forType: .string) == nil,
                  let image = pasteboard.readObjects(forClasses: [NSImage.self], options: nil)?.first as? NSImage {
            attach(image)
        } else {
            NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil)
        }
    }

    /// Whether everything is read. If not, the request goes once it is.
    func readyToSend() -> Bool {
        readings.sendsWhenRead = !readings.waiting.isEmpty
        return !readings.sendsWhenRead
    }

    /// Takes what has been read, and says whether a request was waiting for
    /// it and can go now.
    func settle() -> Bool {
        for attachment in readings.takeArrived() {
            attachments = ComposerAttachment.adding(attachment, to: attachments)
        }
        guard readings.sendsWhenRead, readings.waiting.isEmpty else { return false }
        readings.sendsWhenRead = false
        return true
    }

    /// `text` with the files, as a message is sent.
    func message(with text: String) -> String {
        let content = ComposerAttachment.message(text: text, attachments: attachments)
        guard content.isEmpty, !images.isEmpty else { return content }
        return "Please describe \(images.count == 1 ? "this image" : "these images")."
    }

    func removeAll() {
        images = []
        attachments = []
    }
}

/// The files with a request, over its field, each with a button to leave it
/// out again.
struct RequestFilesRow: View {
    let files: RequestFiles
    /// The request as typed so far.
    let text: String
    /// The request was waiting for a file that has now been read.
    let send: () -> Void

    var body: some View {
        AttachmentReadingRow(readings: files.readings) {
            if files.settle() { send() }
        }
        PageOffer(text: text, readings: files.readings, attached: files.attachments.compactMap(\.source))
        if !files.images.isEmpty { pictures }
        if !files.attachments.isEmpty { documents }
    }

    private var pictures: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            ForEach(Array(files.images.enumerated()), id: \.offset) { index, data in
                // Decoded once, not on every keystroke in the field.
                if let image = DecodedImageCache.shared.image(
                    forKey: "composer-" + DecodedImageCache.fingerprint(of: data), make: { NSImage(data: data) }
                ) {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 110, maxHeight: 60)
                        .cornerRadius(AppTheme.Dimensions.cornerRadiusSmall)
                        .accessibilityLabel(files.images.count == 1 ? "Attached image" : "Attached image \(index + 1)")
                        .overlay(alignment: .topTrailing) {
                            removeButton(files.images.count == 1 ? "Remove image" : "Remove image \(index + 1)") {
                                files.images.removeAll { $0 == data }
                            }
                            .offset(x: 5, y: -5)
                        }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, AppTheme.Spacing.md)
        .padding(.top, AppTheme.Spacing.md)
    }

    private var documents: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            ForEach(files.attachments) { attachment in
                HStack(spacing: AppTheme.Spacing.sm) {
                    Image(systemName: "doc.text")
                        .foregroundStyle(AppTheme.Colors.accentPrimary)
                        .accessibilityHidden(true)
                    Text(attachment.name)
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(AppTheme.Colors.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(attachment.sizeLabel)
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    removeButton("Remove \(attachment.name)") {
                        files.attachments.removeAll { $0.id == attachment.id }
                    }
                }
            }
        }
        .padding(.horizontal, AppTheme.Spacing.md)
        .padding(.top, AppTheme.Spacing.md)
    }

    private func removeButton(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 14))
                .symbolRenderingMode(.palette)
                .foregroundStyle(AppTheme.Colors.backgroundPrimary, AppTheme.Colors.textSecondary)
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// Takes files, pictures and links dropped on a view or pasted into it.
struct TakesFiles: ViewModifier {
    let files: RequestFiles
    @Binding var isTargeted: Bool
    /// Something came, to put the keyboard back in the field.
    let then: () -> Void

    func body(content: Content) -> some View {
        content
            .background {
                Button("") {
                    files.paste()
                    then()
                }
                .keyboardShortcut("v", modifiers: .command)
                .opacity(0)
                .accessibilityHidden(true)
            }
            .onDrop(of: [.fileURL, .image, .url], isTargeted: $isTargeted) { providers in
                AttachmentReadings.take(providers, file: { files.attach($0); then() }, page: files.readings.readWebPage, picture: { image in
                    if let image { files.attach(image); then() }
                })
            }
    }
}
