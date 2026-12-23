//
//  DocumentTalk.swift
//  LocalMind
//
//  With documents switched on for every chat, four passages went along with
//  each question, whatever it was about: a poem came with the lease as its
//  source. This says when a question has to be about the documents to get any.
//

import Foundation

nonisolated enum DocumentTalk {
    /// What has to be found in the documents for a search made only because
    /// they're switched on. nil when the message speaks of documents itself:
    /// "Summarize my notes" has none of their words, and wants them.
    static func subject(of message: String) -> String? {
        let parts = ComposerAttachment.split(message)
        let typed = parts.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard typed.isEmpty || isAboutDocuments(typed) else { return typed }
        // With a file attached, "this document" is that one.
        guard !parts.attachments.isEmpty else { return nil }
        return ChatGenerationService.retrievalQuery(from: message)
    }

    /// Whether `text` asks for a document as such, or for a summary of one.
    static func isAboutDocuments(_ text: String) -> Bool {
        let text = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        if unspaced.contains(where: text.contains) { return true }
        return text.split { !$0.isLetter }.contains { word in starts.contains { word.hasPrefix($0) } }
    }

    private static let starts = [
        "document", "dokument", "documento", "file", "pdf", "note", "notiz", "attach", "upload", "summar",
        "overview", "datei", "zusammenfass", "unterlage", "fichier", "resum", "archivo", "riassu", "arquivo", "belge", "ozet",
        "документ", "файл", "бележк", "заметк", "обобщ", "резюм", "προσαρ", "εγγραφ", "αρχει", "περιλη",
        "مستند", "ملف", "ملخص", "لخص", "दस्तावेज", "सारांश",
    ].map { $0.folding(options: .diacriticInsensitive, locale: nil) }

    private static let unspaced = ["文档", "文檔", "文件", "资料", "資料", "总结", "總結", "摘要", "書類", "要約", "まとめ", "ファイル", "문서", "파일", "요약", "เอกสาร", "ไฟล์", "สรุป"]
        .map { $0.folding(options: .diacriticInsensitive, locale: nil) }
}
