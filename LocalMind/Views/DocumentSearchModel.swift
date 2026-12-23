//
//  DocumentSearchModel.swift
//  LocalMind
//
//  Under the documents panel's choice of search: whether Ollama has what the
//  better one needs, and a button for what's missing. It used to say which
//  model to look for, three screens away in Settings, and nothing about
//  whether it was there.
//

import SwiftUI

struct DocumentSearchModel: View {
    let aiManager: AIServiceManager
    /// The model has just been downloaded here.
    let onDownloaded: () -> Void

    private let provider = OllamaEmbeddingProvider()
    private let pull = ModelPullModel.shared
    @State private var readiness: OllamaEmbeddingProvider.Readiness?
    @State private var ollama: InstalledModelApp?

    var body: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            if pull.isPulling, pull.modelName == provider.model {
                ProgressView(value: pull.fraction ?? 0).frame(width: 90)
                note(pull.status.isEmpty ? "Starting the download" : pull.status)
                Button("Cancel") { pull.cancel() }
            } else {
                switch readiness {
                case nil, .ready:
                    EmptyView()
                case .missingModel:
                    note(pull.errorMessage ?? "Needs a small model for searching. Until it's here, the built-in search is used.")
                    Button("Download (about 275 MB)") { download() }
                        .disabled(pull.isPulling)
                        .help(pull.isPulling ? "Another model is being downloaded" : "Gets \(provider.model) with Ollama")
                case .notRunning:
                    note("Ollama isn't running. New documents use the built-in search until it is.")
                    if let ollama {
                        OpenModelAppButton(app: ollama)
                    } else if OllamaAddress.current == OllamaAddress.standard {
                        Link("Get Ollama", destination: URL(string: "https://ollama.com/download")!)
                            .font(AppTheme.Typography.captionSecondary)
                    }
                }
            }
        }
        .controlSize(.small)
        .task {
            ollama = InstalledModelApp.find().first { $0.name == "Ollama" }
            // Ollama may be started, or the model removed, while this is open.
            while !Task.isCancelled {
                readiness = await provider.readiness()
                try? await Task.sleep(for: .seconds(readiness == .ready ? 15 : 3))
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(AppTheme.Typography.captionSecondary)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func download() {
        pull.start(provider.model, aiManager: aiManager) {
            readiness = .ready
            onDownloaded()
        }
    }
}
