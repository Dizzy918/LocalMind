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

    private var task: Task<Void, Never>?
    /// The pull that owns the progress: a cancelled pull finishes after its
    /// replacement started and must not clear the new one's progress.
    private var pullID: UUID?

    /// Starts pulling `name`. Returns false if a pull is already running.
    @discardableResult
    func start(_ name: String, aiManager: AIServiceManager, onFinished: @escaping @MainActor () -> Void = {}) -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !isPulling else { return false }
        modelName = name
        isPulling = true
        errorMessage = nil
        status = ""
        fraction = nil
        let id = UUID()
        pullID = id

        task = Task {
            defer {
                if pullID == id {
                    isPulling = false
                    pullID = nil
                }
            }
            do {
                for try await progress in aiManager.pullOllamaModel(name) {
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
                    await aiManager.refreshModelList()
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

    nonisolated static func gigabytes(_ bytes: Int64) -> String {
        String(format: "%.1f GB", Double(bytes) / 1_073_741_824)
    }
}
