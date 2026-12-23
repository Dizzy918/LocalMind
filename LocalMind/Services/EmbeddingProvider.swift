//
//  EmbeddingProvider.swift
//  LocalMind
//
//  Pluggable embedding backends for the knowledge base. Apple's NaturalLanguage
//  is the always-available default; Ollama's `nomic-embed-text` gives markedly
//  better retrieval when the user is running Ollama and has pulled the model.
//
//  A store is locked to whichever provider built it — vectors from different
//  models have different dimensions and aren't comparable — so switching
//  providers requires re-indexing.
//

import Foundation

protocol EmbeddingProvider: Sendable {
    /// Stable identifier persisted with the store (e.g. "apple",
    /// "ollama:nomic-embed-text").
    var id: String { get }
    /// Embeds text, or nil if the provider can't produce a vector right now.
    func embed(_ text: String) async -> [Double]?
    /// Embeds what is searched for, where a model tells questions from the
    /// passages that answer them.
    func embed(query: String) async -> [Double]?
    /// Cheap check that the provider is usable at this moment.
    func probe() async -> Bool
    /// Embeds several texts, in order; nil for any that couldn't be embedded.
    func embed(batch texts: [String]) async -> [[Double]?]
    /// Whether getting no vectors at all can mean the provider went away,
    /// rather than that it can't read the text.
    var canBeUnreachable: Bool { get }
}

extension EmbeddingProvider {
    var canBeUnreachable: Bool { true }

    func embed(query: String) async -> [Double]? { await embed(query) }

    /// One at a time, for providers with no batch form.
    func embed(batch texts: [String]) async -> [[Double]?] {
        var vectors: [[Double]?] = []
        for text in texts { vectors.append(await embed(text)) }
        return vectors
    }

    /// Every piece paired with its vector, embedded in batches. One that
    /// couldn't be embedded has an empty vector, which matches nothing by
    /// meaning but is still found by its words. These used to be left out:
    /// a table of numbers, or a page in a language the on-device model can't
    /// read, went missing from the document, or kept it from being added.
    /// Empty when the provider seems to have gone away meanwhile.
    func embedPieces(_ pieces: [String], batchSize: Int = 32) async -> [(text: String, vector: [Double])] {
        var embedded: [(text: String, vector: [Double])] = []
        for start in stride(from: 0, to: pieces.count, by: batchSize) {
            let batch = Array(pieces[start..<min(start + batchSize, pieces.count)])
            let vectors = await embed(batch: batch)
            // Gone in the middle of a long document: what's left would have
            // been added without vectors, and never looked at again.
            if canBeUnreachable, vectors.allSatisfy({ $0 == nil }), await !probe() { return [] }
            for (text, vector) in zip(batch, vectors) {
                embedded.append((text, vector ?? []))
            }
        }
        if canBeUnreachable, embedded.allSatisfy({ $0.vector.isEmpty }) { return [] }
        return embedded
    }

    /// Human-readable label for the UI.
    var label: String {
        EmbedderID.label(id)
    }
}

/// Apple NaturalLanguage embeddings — offloaded so a big document doesn't
/// block the main actor.
struct AppleEmbeddingProvider: EmbeddingProvider {
    let id = "apple"
    var canBeUnreachable: Bool { false }
    func embed(_ text: String) async -> [Double]? {
        await Task.detached(priority: .userInitiated) { EmbeddingService.embed(text) }.value
    }
    func probe() async -> Bool { EmbeddingService.isAvailable }
}

/// What a library's embedder is saved as: "apple", "ollama:<model>", or
/// "ollama:<model>+task" when passages were marked as such to the model.
nonisolated enum EmbedderID {
    private static let ollamaPrefix = "ollama:", taskSuffix = "+task"

    static func ollama(_ model: String, marksTask: Bool) -> String {
        ollamaPrefix + model + (marksTask ? taskSuffix : "")
    }

    /// The Ollama model in `id`; nil for the on-device embedder.
    static func ollamaModel(in id: String) -> (model: String, marksTask: Bool)? {
        guard id.hasPrefix(ollamaPrefix) else { return nil }
        let name = String(id.dropFirst(ollamaPrefix.count))
        return name.hasSuffix(taskSuffix) ? (String(name.dropLast(taskSuffix.count)), true) : (name, false)
    }

    static func label(_ id: String) -> String {
        ollamaModel(in: id).map { "Ollama (\($0.model))" } ?? "the built-in search"
    }
}

/// Ollama embeddings via POST /api/embeddings.
struct OllamaEmbeddingProvider: EmbeddingProvider {
    let model: String
    /// Whether passages and questions are marked as such. Libraries indexed
    /// without the marks go on without them until they're rebuilt.
    let marksTask: Bool
    let baseURL: URL

    init(model: String = "nomic-embed-text", marksTask: Bool = true, baseURL: URL = OllamaAddress.current) {
        self.model = model
        self.marksTask = marksTask
        self.baseURL = baseURL
    }

    var id: String { EmbedderID.ollama(model, marksTask: marksTask) }

    func embed(_ text: String) async -> [Double]? {
        await vector(of: marked(text, as: "search_document"))
    }

    func embed(query: String) async -> [Double]? {
        await vector(of: marked(query, as: "search_query"))
    }

    /// nomic-embed-text is made to be told which of the two it's reading,
    /// and Ollama passes the text on as it is. Unmarked, questions and the
    /// passages that answer them were matched less well than it can.
    private func marked(_ text: String, as task: String) -> String {
        marksTask ? "\(task): \(text)" : text
    }

    private func vector(of text: String) async -> [Double]? {
        var request = URLRequest(url: baseURL.appendingPathComponent("api/embeddings"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 30
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["model": model, "prompt": text])

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let vector = object["embedding"] as? [Double],
              !vector.isEmpty else {
            return nil
        }
        return vector
    }

    /// Embedding a tiny string both checks reachability and that the model is
    /// actually pulled (Ollama errors otherwise).
    func probe() async -> Bool { await embed("ping") != nil }

    nonisolated enum Readiness: Equatable, Sendable { case ready, missingModel, notRunning }

    /// What stands between this and being used, without loading the model.
    func readiness() async -> Readiness {
        var request = URLRequest(url: baseURL.appendingPathComponent("api/tags"))
        request.timeoutInterval = 5
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return .notRunning }
        let names = (object["models"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        return names.contains { $0 == model || $0 == "\(model):latest" } ? .ready : .missingModel
    }

    /// Many texts in one request through /api/embed, which runs them
    /// together; a document used to take one round trip per chunk. Ollama
    /// before 0.3.4 lacks the endpoint, so a failed batch falls back to one
    /// text at a time.
    ///
    /// /api/embed returns unit-length vectors where /api/embeddings doesn't;
    /// retrieval compares by cosine, which ignores length, so vectors from
    /// either endpoint sit together in one index.
    func embed(batch texts: [String]) async -> [[Double]?] {
        if texts.isEmpty { return [] }
        if texts.count == 1 { return [await embed(texts[0])] }
        var request = URLRequest(url: baseURL.appendingPathComponent("api/embed"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 120
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["model": model, "input": texts.map { marked($0, as: "search_document") }])

        if let (data, response) = try? await URLSession.shared.data(for: request),
           (response as? HTTPURLResponse)?.statusCode == 200,
           let vectors = Self.batchVectors(from: data),
           vectors.count == texts.count {
            return vectors.map { $0.isEmpty ? nil : $0 }
        }
        var vectors: [[Double]?] = []
        for text in texts { vectors.append(await embed(text)) }
        return vectors
    }

    /// The `embeddings` array of an /api/embed reply.
    nonisolated static func batchVectors(from data: Data) -> [[Double]]? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = object["embeddings"] as? [[Any]] else { return nil }
        return raw.map { row in row.compactMap { ($0 as? NSNumber)?.doubleValue } }
    }
}
