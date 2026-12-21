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
            for (text, vector) in zip(batch, vectors) {
                embedded.append((text, vector ?? []))
            }
        }
        if canBeUnreachable, embedded.allSatisfy({ $0.vector.isEmpty }) { return [] }
        return embedded
    }

    /// Human-readable label for the UI.
    var label: String {
        if id.hasPrefix("ollama:") { return "Ollama (\(id.dropFirst("ollama:".count)))" }
        return "On-device (Apple)"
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

/// Ollama embeddings via POST /api/embeddings.
struct OllamaEmbeddingProvider: EmbeddingProvider {
    let model: String
    let baseURL: URL

    init(model: String = "nomic-embed-text", baseURL: URL = URL(string: "http://localhost:11434")!) {
        self.model = model
        self.baseURL = baseURL
    }

    var id: String { "ollama:\(model)" }

    func embed(_ text: String) async -> [Double]? {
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
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["model": model, "input": texts])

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
