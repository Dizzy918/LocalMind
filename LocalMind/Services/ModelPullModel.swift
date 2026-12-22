//
//  ModelPullModel.swift
//  LocalMind
//
//  A model download from Settings, kept outside the view so it outlives it.
//  The view used to own the download and cancel it when it disappeared:
//  switching Settings tabs or closing the window stopped a multi-gigabyte
//  pull, and coming back showed no sign of it.
//

import Foundation

@Observable
@MainActor
final class ModelPullModel {
    static let shared = ModelPullModel()

    private(set) var modelName = ""
    private(set) var isPulling = false
    private(set) var status = ""
    private(set) var fraction: Double?
    var errorMessage: String?

    private let keepAwake: KeepAwake

    init(keepAwake: KeepAwake = .shared) {
        self.keepAwake = keepAwake
    }

    private var task: Task<Void, Never>?
    /// The pull that owns the progress: a cancelled pull finishes after its
    /// replacement started and must not clear the new one's progress.
    private var pullID: UUID?

    /// Starts pulling `name`. Returns false if a pull is already running.
    @discardableResult
    func start(_ name: String, aiManager: AIServiceManager, onFinished: @escaping @MainActor () -> Void = {}) -> Bool {
        start(name, pull: { aiManager.pullOllamaModel($0) }, refresh: { await aiManager.refreshModelList() }, onFinished: onFinished)
    }

    /// The same, for any source of progress.
    @discardableResult
    func start(
        _ name: String,
        pull: @escaping @MainActor (String) -> AsyncThrowingStream<OllamaPullProgress, Error>,
        refresh: @escaping @MainActor () async -> Void,
        onFinished: @escaping @MainActor () -> Void
    ) -> Bool {
        let name = Self.modelName(from: name)
        guard !name.isEmpty, !isPulling else { return false }
        modelName = name
        isPulling = true
        errorMessage = nil
        status = ""
        fraction = nil
        let id = UUID()
        pullID = id
        // A download takes long enough for the Mac to fall asleep over it.
        keepAwake.jobStarted()

        task = Task {
            defer {
                keepAwake.jobEnded()
                if pullID == id {
                    isPulling = false
                    pullID = nil
                }
            }
            do {
                for try await progress in pull(name) {
                    if Task.isCancelled { break }
                    status = progress.status
                    if let value = progress.fraction {
                        fraction = value
                        if let total = progress.total, let done = progress.completed {
                            status = "\(progress.status) — \(Self.gigabytes(done)) of \(Self.gigabytes(total))"
                        }
                    }
                }
                if !Task.isCancelled {
                    await refresh()
                    if pullID == id { onFinished() }
                }
            } catch {
                if !Task.isCancelled, pullID == id {
                    errorMessage = error.localizedDescription
                }
            }
        }
        return true
    }

    func cancel() {
        task?.cancel()
        task = nil
        pullID = nil
        isPulling = false
        status = ""
    }

    /// The model named by what was pasted: its name, the command a web page
    /// gives for it ("ollama run qwen3:8b"), or its page's address on
    /// ollama.com or Hugging Face. Only a bare name used to work.
    nonisolated static func modelName(from input: String) -> String {
        var words = input.split(whereSeparator: \.isWhitespace).map(String.init)
        if words.first == "$" { words.removeFirst() }
        if words.count > 2, words[0] == "ollama", ["run", "pull"].contains(words[1]) {
            return words.dropFirst(2).first { !$0.hasPrefix("-") } ?? ""
        }
        let name = words.joined(separator: " ")
        guard let url = URL(string: name), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host()?.lowercased() else { return name }
        let path = url.path().split(separator: "/").map(String.init)
        switch host {
        case "ollama.com", "www.ollama.com":
            guard path.count > 1 else { return name }
            // ollama.com/library/qwen3, or ollama.com/someone/model.
            return path[0] == "library" ? path[1] : path[0] + "/" + path[1]
        case "huggingface.co", "www.huggingface.co", "hf.co":
            return path.count > 1 ? "hf.co/" + path[0] + "/" + path[1] : name
        default:
            return name
        }
    }

    nonisolated static func gigabytes(_ bytes: Int64) -> String {
        String(format: "%.1f GB", Double(bytes) / 1_073_741_824)
    }
}
