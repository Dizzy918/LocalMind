//
//  WordExport.swift
//  LocalMind
//
//  Chats and single answers as Word documents, and one answer saved as a
//  file of its own.
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

nonisolated extension WordDocument {
    /// A whole chat, laid out as the PDF export is.
    static func chat(title: String, messages: [ChatMessage], paper: CGSize) -> Data {
        var document = WordDocument(title: title, paper: paper, readPicture: picture)
        document.addTitle(title)
        for message in ConversationExport.visibleMessages(messages) {
            document.addSpeaker(ConversationExport.speaker(for: message))
            document.add(message, headingOffset: 1)
        }
        return document.data()
    }

    /// One answer, as a document that stands on its own.
    static func answer(_ message: ChatMessage, paper: CGSize) -> Data {
        let title = ConversationExport.title(ofAnswer: ConversationExport.visibleText(of: message))
        var document = WordDocument(title: title, paper: paper, readPicture: picture)
        document.add(message, headingOffset: 0)
        return document.data()
    }

    private mutating func add(_ message: ChatMessage, headingOffset: Int) {
        for image in message.images { add(picture: image) }
        if let file = message.attachedFileName { addNote([Run(text: "📎 \(file)")]) }
        add(markdown: ConversationExport.visibleText(of: message), headingOffset: headingOffset)
        for image in (message.toolRuns ?? []).flatMap({ $0.pictures ?? [] }) { add(picture: image) }
        let cited = ConversationExport.citedSources(of: message)
        guard !cited.isEmpty else { return }
        var runs = [Run(text: "Sources: ")]
        for (index, source) in cited.enumerated() {
            if index > 0 { runs.append(Run(text: ", ")) }
            runs.append(Run(text: source.documentName, link: ConversationExport.webLink(of: source)))
        }
        addNote(runs)
    }

    /// Bold, italics, code and links of a line of Markdown.
    static func runs(of text: String) -> [Run] {
        guard let attributed = try? AttributedString(
            markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) else { return [Run(text: text)] }
        return attributed.runs.map { run in
            let intent = run.inlinePresentationIntent ?? []
            return Run(
                text: String(attributed[run.range].characters),
                isBold: intent.contains(.stronglyEmphasized),
                isItalic: intent.contains(.emphasized),
                isStruck: intent.contains(.strikethrough),
                isCode: intent.contains(.code),
                link: run.link.flatMap { webLink($0.absoluteString) }
            )
        }
    }

    /// As JPEG: Word doesn't read the HEIC and WebP a chat may hold.
    private static func picture(_ data: Data) -> Picture? {
        guard let jpeg = ModelImage.jpegData(from: data), let image = NSBitmapImageRep(data: jpeg) else { return nil }
        let scale = DiagramText.dotsPerPoint(png: data)
        return Picture(jpeg: jpeg, width: Int(Double(image.pixelsWide) / scale), height: Int(Double(image.pixelsHigh) / scale))
    }
}

extension UTType {
    nonisolated static var wordDocument: UTType {
        UTType("org.openxmlformats.wordprocessingml.document") ?? UTType(filenameExtension: "docx") ?? .data
    }
}

/// "Save As" on an answer. A letter it wrote could only be saved with the
/// whole chat around it.
struct SaveAnswerMenu: View {
    let message: ChatMessage

    var body: some View {
        Menu {
            Button("Word (.docx)…") { save(as: .wordDocument, ext: "docx") }
            Button("PDF (.pdf)…") { save(as: .pdf, ext: "pdf") }
            Button("Markdown (.md)…") { save(as: .text, ext: "md") }
        } label: {
            Label("Save As", systemImage: "square.and.arrow.down")
        }
    }

    private func save(as type: UTType, ext: String) {
        let text = ConversationExport.visibleText(of: message)
        let title = ConversationExport.title(ofAnswer: text)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = "\(ConversationExport.fileName(for: title)).\(ext)"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task {
                do {
                    guard ext != "md" else { return try text.write(to: url, atomically: true, encoding: .utf8) }
                    let drawn = await DiagramRenderer.shared.withPictures([message]).first ?? message
                    if ext == "docx" {
                        try WordDocument.answer(drawn, paper: NSPrintInfo.shared.paperSize).write(to: url, options: .atomic)
                    } else {
                        PDFExportCoordinator.export(html: Self.page(for: drawn, title: title), to: url)
                    }
                } catch {
                    ChatExportFailure.show(error)
                }
            }
        }
    }

    /// The answer alone, without the name of who wrote it.
    static func page(for message: ChatMessage, title: String) -> String {
        ConversationExport.htmlPage(
            title: title,
            body: "<div class=\"message assistant\"><div class=\"content\">\(ConversationExport.htmlContent(of: message))</div></div>",
            showsTitle: false
        )
    }
}
