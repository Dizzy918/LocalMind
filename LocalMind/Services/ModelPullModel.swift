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
    /// Said once a download is through: updating a model that had nothing
    /// new was over in a blink, as if the button did nothing.
    private(set) var finishedNote: String?

    /// Set while what's still to come is more than the disk has room for. It
    /// was found out when Ollama gave up, gigabytes later.
    private(set) var spaceWarning: String?

    private let keepAwake: KeepAwake
    private let freeSpace: @MainActor () -> Int64?

    init(keepAwake: KeepAwake? = nil, freeSpace: @escaping @MainActor () -> Int64? = { ModelPullModel.freeSpaceForModels() }) {
        self.keepAwake = keepAwake ?? .shared
        self.freeSpace = freeSpace
    }

    /// The room on the disk Ollama keeps models on; nil when it runs on
    /// another machine, whose disk can't be asked.
    static func freeSpaceForModels() -> Int64? {
        guard ["localhost", "127.0.0.1", "::1"].contains(OllamaAddress.current.host() ?? "") else { return nil }
        return try? FileManager.default.homeDirectoryForCurrentUser
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
    }

    /// Says when `needed` bytes don't fit in `free`. Only a warning: models
    /// can be kept on another disk, which this can't see.
    nonisolated static func warning(needed: Int64, free: Int64?) -> String? {
        // Zero is what macOS says when it can't tell.
        guard let free, free > 0, needed > free else { return nil }
        return "\(OllamaModel.sizeText(needed)) to download, but this Mac has \(OllamaModel.sizeText(free)) free. Make room, or cancel and pick a smaller model."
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
        finishedNote = nil
        status = ""
        fraction = nil
        spaceWarning = nil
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
                    spaceWarning = nil
                }
            }
            var pace = DownloadPace()
            var spaceChecked = Date.distantPast
            do {
                for try await progress in pull(name) {
                    if Task.isCancelled { break }
                    status = Self.readable(progress.status)
                    if let value = progress.fraction {
                        fraction = value
                        if let total = progress.total, let done = progress.completed {
                            status += " — \(OllamaModel.sizeText(done)) of \(OllamaModel.sizeText(total))"
                            if let left = pace.timeLeft(done: done, total: total, at: Date()) {
                                status += ", \(left)"
                            }
                            // Progress comes several times a second.
                            if Date().timeIntervalSince(spaceChecked) > 5 {
                                spaceChecked = Date()
                                spaceWarning = Self.warning(needed: total - done, free: freeSpace())
                            }
                        }
                    }
                }
                if !Task.isCancelled {
                    await refresh()
                    if pullID == id {
                        finishedNote = "\(name) is ready and up to date."
                        onFinished()
                    }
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
        spaceWarning = nil
    }

    /// Ollama's own progress lines in plain words. They were shown as sent:
    /// "pulling a3de86cd1c13", "verifying sha256 digest".
    nonisolated static func readable(_ status: String) -> String {
        if status.hasPrefix("pulling manifest") { return "Looking up the model" }
        if status.hasPrefix("pulling") { return "Downloading" }
        if status.hasPrefix("verifying") { return "Checking the download" }
        if status.hasPrefix("writing") || status.hasPrefix("removing") || status == "success" { return "Finishing up" }
        return status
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
}

/// How long the file being downloaded still takes, from its pace so far.
nonisolated struct DownloadPace {
    private var total: Int64 = 0
    private var firstBytes: Int64 = 0
    private var startedAt = Date.distantPast
    private var latest: Int64 = 0

    /// "about 4 min left", or nil until there's enough to go by. A model is
    /// several files, and a resumed one starts partway: the pace is that of
    /// the file under way, from where this download took it up.
    mutating func timeLeft(done: Int64, total: Int64, at now: Date) -> String? {
        if total != self.total || done < latest {
            self.total = total
            firstBytes = done
            startedAt = now
        }
        latest = done
        let elapsed = now.timeIntervalSince(startedAt)
        guard elapsed >= 5, done > firstBytes, done < total else { return nil }
        return Self.text(seconds: Double(total - done) * elapsed / Double(done - firstBytes))
    }

    static func text(seconds: Double) -> String? {
        // A stalled download would promise days.
        guard seconds.isFinite, seconds < 24 * 3600 else { return nil }
        let minutes = Int((seconds / 60).rounded(.up))
        if minutes <= 1 { return "less than a minute left" }
        if minutes < 60 { return "about \(minutes) min left" }
        return minutes % 60 == 0 ? "about \(minutes / 60) h left" : "about \(minutes / 60) h \(minutes % 60) min left"
    }
}
