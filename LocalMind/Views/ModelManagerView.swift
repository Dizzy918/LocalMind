//
//  ModelManagerView.swift
//  LocalMind
//
//  Created by Radoslav Slavov on 14.07.26.
//

import SwiftUI

/// In-app model management for the active backend, embedded in Settings →
/// Providers. Ollama gets the full treatment (browse, pull with progress,
/// delete) because it exposes a management API; OpenAI-compatible servers
/// show their live catalogue with a pointer to the server's own manager;
/// Apple Intelligence is informational.
struct ModelManagerView: View {
    let aiManager: AIServiceManager

    @State private var pullName = ""
    @State private var modelPendingDeletion: OllamaModel?
    /// The download in progress. It lives outside this view so switching
    /// Settings tabs or closing the window doesn't stop it.
    private let pull = ModelPullModel.shared
    /// What Ollama has loaded, by name.
    @State private var inMemory: [String: OllamaLoadedModel] = [:]

    private var isPulling: Bool { pull.isPulling }

    /// Common starter models, so pulling doesn't require knowing exact tags.
    private static let suggestedModels: [(name: String, blurb: String)] = [
        ("qwen3.5:4b", "Fast & small — great on 8 GB Macs"),
        ("qwen3.5:9b", "Balanced default for chat; reads images"),
        ("qwen2.5-coder:7b", "Tuned for code"),
        ("gemma4:12b", "Stronger, for 24 GB and up; reads images"),
        ("qwen3.6:35b", "The most capable here, for 48 GB and up"),
        ("nomic-embed-text", "Embeddings for the knowledge base")
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            switch aiManager.currentBackend {
            case .ollama:
                ollamaManager
            case .openAICompatible:
                openAIManager
            case .appleFoundationModels:
                Text("Apple Intelligence runs a single on-device foundation model managed by macOS — there's nothing to install or remove.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .none:
                Text("Connect a backend to manage its models.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Ollama

    private var ollamaManager: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            // Installed models
            if aiManager.availableModels.isEmpty {
                Text("No models installed yet — pull one below to get started.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(aiManager.availableModels) { model in
                    HStack(spacing: AppTheme.Spacing.sm) {
                        Circle()
                            .fill(model.name == aiManager.selectedOllamaModel
                                  ? AppTheme.Colors.statusOnline : Color.clear)
                            .frame(width: 6, height: 6)
                        Text(model.name)
                            .font(.system(size: 12, weight: .medium))
                        Text(model.formattedSize)
                            .font(AppTheme.Typography.captionSecondary)
                            .foregroundStyle(model.runsInCloud ? AnyShapeStyle(AppTheme.Colors.statusWarning) : AnyShapeStyle(.secondary))
                            .help(model.runsInCloud ? "Runs on Ollama's servers: what you ask it leaves this Mac" : "")
                        ForEach(model.abilities, id: \.label) { ability in
                            Image(systemName: ability.icon)
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                                .help(ability.label)
                                .accessibilityLabel(ability.label)
                        }
                        if let loaded = inMemory[model.name] { memoryLabel(for: loaded) }
                        Spacer()
                        if model.name == aiManager.selectedOllamaModel {
                            Text("active")
                                .font(AppTheme.Typography.captionSecondary)
                                .foregroundStyle(AppTheme.Colors.statusOnline)
                        } else if model.isForEmbeddings {
                            Text("for documents")
                                .font(AppTheme.Typography.captionSecondary)
                                .foregroundStyle(.secondary)
                                .help("Makes embeddings for the knowledge base; it can't chat")
                        } else {
                            useButton(for: model.name, on: .ollama)
                        }
                        if !model.runsInCloud {
                            Button {
                                pull.start(model.name, aiManager: aiManager) {}
                            } label: {
                                Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 11))
                            }
                            .buttonStyle(.roomy)
                            .foregroundStyle(.secondary)
                            .disabled(isPulling)
                            .help("Get the newest version. Only what changed is downloaded.")
                            .accessibilityLabel("Update \(model.name)")
                        }
                        Button {
                            modelPendingDeletion = model
                        } label: {
                            Image(systemName: "trash").font(.system(size: 11))
                        }
                        .buttonStyle(.roomy)
                        .foregroundStyle(.secondary)
                        .disabled(isPulling)
                        .help("Delete this model from disk")
                        .accessibilityLabel("Delete \(model.name)")
                    }
                }
            }

            Divider()

            // Pull a new model
            HStack(spacing: AppTheme.Spacing.sm) {
                TextField("Model to pull, e.g. qwen3.5:9b", text: $pullName)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
                    .disabled(isPulling)
                    .onSubmit { startPull() }

                Menu {
                    ForEach(Self.suggestedModels, id: \.name) { suggestion in
                        Button {
                            pullName = suggestion.name
                        } label: {
                            Text("\(suggestion.name) — \(suggestion.blurb)")
                        }
                    }
                } label: {
                    Image(systemName: "sparkles")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Suggested models")
                .accessibilityLabel("Suggested models")
                .disabled(isPulling)

                if isPulling {
                    Button("Cancel") { cancelPull() }
                        .controlSize(.small)
                } else {
                    Button("Pull") { startPull() }
                        .controlSize(.small)
                        .disabled(pullName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }

            if isPulling {
                VStack(alignment: .leading, spacing: 4) {
                    if let fraction = pull.fraction {
                        ProgressView(value: fraction)
                    } else {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text("\(pull.modelName): \(pull.status.isEmpty ? "starting download…" : pull.status)")
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(.secondary)
                    if let warning = pull.spaceWarning {
                        Label(warning, systemImage: "externaldrive.badge.exclamationmark")
                            .font(.caption)
                            .foregroundStyle(AppTheme.Colors.accentOrange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            if !isPulling, let note = pull.finishedNote {
                Label(note, systemImage: "checkmark.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let pullError = pull.errorMessage {
                Label(pullError, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(AppTheme.Colors.accentOrange)
            }
        }
        .task {
            while !Task.isCancelled {
                await readMemory()
                try? await Task.sleep(for: .seconds(3))
            }
        }
        .confirmationDialog(
            "Delete \(modelPendingDeletion?.name ?? "model")?",
            isPresented: Binding(
                get: { modelPendingDeletion != nil },
                set: { if !$0 { modelPendingDeletion = nil } }
            ),
            presenting: modelPendingDeletion
        ) { model in
            Button("Delete \(model.name) (\(model.formattedSize))", role: .destructive) {
                Task {
                    do {
                        try await aiManager.deleteOllamaModel(model.name)
                    } catch {
                        pull.errorMessage = error.localizedDescription
                    }
                }
                modelPendingDeletion = nil
            }
            Button("Cancel", role: .cancel) { modelPendingDeletion = nil }
        } message: { model in
            Text(model.runsInCloud
                 ? "It only takes it off this list. You can pull it again anytime."
                 : "Frees \(model.formattedSize) of disk space. You can pull it again anytime.")
        }
    }

    private func readMemory() async {
        let loaded = await aiManager.ollamaModelsInMemory()
        inMemory = Dictionary(loaded.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// How much memory a loaded model takes, and a way to have it back. It
    /// took a Terminal command, or waiting for Ollama to let go of it.
    @ViewBuilder
    private func memoryLabel(for model: OllamaLoadedModel) -> some View {
        let slow = model.percentOnProcessor
        Text(slow > 0 ? "\(model.label), \(slow)% on the processor" : model.label)
            .font(AppTheme.Typography.captionSecondary)
            .foregroundStyle(slow > 0 ? AnyShapeStyle(AppTheme.Colors.statusWarning) : AnyShapeStyle(.secondary))
            .help(slow > 0 ? "It doesn't fit the memory the graphics cores can use, so it answers slowly. A smaller model or context length helps." : "Loaded, so the next answer starts at once")
        Button {
            Task {
                await aiManager.unloadOllamaModel(model.name)
                await readMemory()
            }
        } label: {
            Image(systemName: "eject").font(.system(size: 11))
        }
        .buttonStyle(.roomy)
        .foregroundStyle(.secondary)
        .help("Free its memory now. The next message loads it again.")
        .accessibilityLabel("Unload \(model.name)")
    }

    /// Makes an installed model the one chats use, right from the list.
    private func useButton(for name: String, on backend: AIBackend) -> some View {
        Button("Use") {
            Task { await aiManager.selectModel(name, for: backend) }
        }
        .controlSize(.mini)
        .help("Use \(name) for chats")
    }

    private func startPull() {
        let name = pullName.trimmingCharacters(in: .whitespaces)
        pull.start(name, aiManager: aiManager) {
            if pullName.trimmingCharacters(in: .whitespaces) == name { pullName = "" }
        }
    }

    private func cancelPull() {
        pull.cancel()
    }

    // MARK: - OpenAI-compatible

    private var openAIManager: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            if aiManager.availableOpenAIModels.isEmpty {
                Text("\(aiManager.openAIServerName) lists no models. Download or load one there, then Refresh.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(aiManager.availableOpenAIModels) { model in
                    HStack(spacing: AppTheme.Spacing.sm) {
                        Circle()
                            .fill(model.id == aiManager.selectedOpenAIModel
                                  ? AppTheme.Colors.statusOnline : Color.clear)
                            .frame(width: 6, height: 6)
                        Text(model.id)
                            .font(.system(size: 12, weight: .medium))
                        Spacer()
                        if model.id == aiManager.selectedOpenAIModel {
                            Text("active")
                                .font(AppTheme.Typography.captionSecondary)
                                .foregroundStyle(AppTheme.Colors.statusOnline)
                        } else if AIServiceManager.isEmbeddingModel(model.id, types: aiManager.openAIModelTypes) {
                            let isDecision = aiManager.openAIModelTypes?[model.id] == "decision"
                            Text(isDecision ? "can't chat" : "for documents")
                                .font(AppTheme.Typography.captionSecondary)
                                .foregroundStyle(.secondary)
                                .help(isDecision
                                      ? "Made for something other than writing answers"
                                      : "Makes embeddings for the knowledge base; it can't chat")
                        } else {
                            useButton(for: model.id, on: .openAICompatible)
                        }
                    }
                }
            }
            HStack {
                Text("Downloading and removing models happens in \(aiManager.openAIServerName) itself — the OpenAI API doesn't manage model files.")
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(AppTheme.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Refresh") {
                    Task { await aiManager.refreshModelList() }
                }
                .controlSize(.small)
            }
        }
    }
}
