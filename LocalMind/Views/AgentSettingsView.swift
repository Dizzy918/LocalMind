//
//  AgentSettingsView.swift
//  LocalMind
//
//  Created by Radoslav Slavov on 14.07.26.
//

import SwiftUI
import UniformTypeIdentifiers

/// Settings tab for managing agents: create, edit, duplicate, delete,
/// import, and export the personas that conversations and the Agent Team
/// panel run.
struct AgentSettingsView: View {
    let dataStore: DataStore
    let aiManager: AIServiceManager

    @State private var editingAgent: Agent?
    @State private var isCreating = false
    @State private var importStatus = ""
    @State private var editingPipeline: AgentPipeline?
    @State private var isCreatingPipeline = false
    @State private var runningPipeline: AgentPipeline?
    @State private var agentPendingDeletion: Agent?
    @State private var pipelinePendingDeletion: AgentPipeline?
    /// The latest status message; an older message's timer doesn't clear it.
    @State private var statusID = UUID()

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Agents")
                        .font(AppTheme.Typography.title2)
                    Text("Personas with their own instructions, backend, model, and creativity. Assign one to a chat, or run several at once as a team.")
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(.secondary)
                }
                Spacer()

                Menu {
                    Button {
                        importAgents()
                    } label: {
                        Label("Import Agents…", systemImage: "square.and.arrow.down")
                    }
                    Button {
                        exportAgents()
                    } label: {
                        Label("Export All Agents…", systemImage: "square.and.arrow.up")
                    }
                    .disabled(dataStore.agents.isEmpty)
                    Divider()
                    Button {
                        importPipelines()
                    } label: {
                        Label("Import Pipelines…", systemImage: "square.and.arrow.down")
                    }
                    Button {
                        exportPipelines()
                    } label: {
                        Label("Export All Pipelines…", systemImage: "square.and.arrow.up")
                    }
                    .disabled(dataStore.pipelines.isEmpty)
                } label: {
                    Image(systemName: "square.and.arrow.up.on.square")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Share agents and pipelines as JSON files")
                .accessibilityLabel("Import and Export")

                Button {
                    isCreating = true
                } label: {
                    Label("New Agent", systemImage: "plus")
                }
            }

            if !importStatus.isEmpty {
                Text(importStatus)
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.Colors.accentPrimary)
            }

            if dataStore.agents.isEmpty {
                VStack(spacing: AppTheme.Spacing.md) {
                    Text("No agents yet.")
                        .foregroundStyle(.secondary)
                    Button("Add the starter agents") {
                        for template in Agent.starterTemplates() {
                            dataStore.saveAgent(template)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, AppTheme.Spacing.xl)
            } else {
                List {
                    ForEach(dataStore.agents) { agent in
                        agentRow(agent)
                    }
                }
                .listStyle(.bordered)
            }

            pipelinesSection
        }
        .padding(AppTheme.Spacing.xl)
        // Anchor to the top — see the note in CustomToolSettingsView.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .saysWhichFilesFailed { dataStore.agent(withID: $0) != nil }
        .sheet(isPresented: $isCreating) {
            AgentEditorView(
                agent: nil,
                aiManager: aiManager,
                mcpToolNames: aiManager.getAvailableTools().map(\.name),
                otherAgentNames: dataStore.agents.map(\.name),
                onSave: { agent, files in
                    save(agent, adding: files)
                    isCreating = false
                },
                onCancel: { isCreating = false }
            )
        }
        .sheet(item: $editingAgent) { agent in
            AgentEditorView(
                agent: agent,
                aiManager: aiManager,
                mcpToolNames: aiManager.getAvailableTools().map(\.name),
                otherAgentNames: dataStore.agents.filter { $0.id != agent.id }.map(\.name),
                onSave: { updated, files in
                    save(updated, adding: files)
                    editingAgent = nil
                },
                onCancel: { editingAgent = nil }
            )
        }
        .sheet(isPresented: $isCreatingPipeline) {
            PipelineEditorView(
                pipeline: nil,
                dataStore: dataStore,
                onSave: { pipeline in
                    dataStore.savePipeline(pipeline)
                    isCreatingPipeline = false
                },
                onCancel: { isCreatingPipeline = false }
            )
        }
        .sheet(item: $editingPipeline) { pipeline in
            PipelineEditorView(
                pipeline: pipeline,
                dataStore: dataStore,
                onSave: { updated in
                    dataStore.savePipeline(updated)
                    editingPipeline = nil
                },
                onCancel: { editingPipeline = nil }
            )
        }
        // Deleting is one click from the row and can't be undone, so ask:
        // an agent's prompt can be a lot of work to rebuild.
        .confirmationDialog(
            "Delete \(agentPendingDeletion?.name ?? "agent")?",
            isPresented: Binding(
                get: { agentPendingDeletion != nil },
                set: { if !$0 { agentPendingDeletion = nil } }
            ),
            presenting: agentPendingDeletion
        ) { agent in
            Button("Delete", role: .destructive) { dataStore.deleteAgent(agent) }
            if let files = agent.ownCollection(in: dataStore) {
                Button("Delete with Its Files", role: .destructive) {
                    dataStore.deleteAgent(agent)
                    KnowledgeBaseStore.shared.dissolveCollection(files, deletingDocuments: true, stoppingFolders: true)
                }
            }
        } message: { _ in
            Text("This can't be undone. Export your agents first if you might want it back.")
        }
        .confirmationDialog(
            "Delete \(pipelinePendingDeletion?.name ?? "pipeline")?",
            isPresented: Binding(
                get: { pipelinePendingDeletion != nil },
                set: { if !$0 { pipelinePendingDeletion = nil } }
            ),
            presenting: pipelinePendingDeletion
        ) { pipeline in
            Button("Delete", role: .destructive) { dataStore.deletePipeline(pipeline) }
        } message: { _ in
            Text("This can't be undone. The agents it uses are kept.")
        }
        .sheet(item: $runningPipeline) { pipeline in
            PipelineRunnerView(
                pipeline: pipeline,
                aiManager: aiManager,
                dataStore: dataStore,
                onClose: { runningPipeline = nil }
            )
        }
    }

    // MARK: - Pipelines

    private var pipelinesSection: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Pipelines")
                        .font(AppTheme.Typography.headline)
                    Text("Chain agents into reusable workflows — each step transforms the previous step's output.")
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    isCreatingPipeline = true
                } label: {
                    Label("New Pipeline", systemImage: "plus")
                }
                .controlSize(.small)
            }

            if dataStore.pipelines.isEmpty {
                HStack {
                    Text("No pipelines yet.")
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(.secondary)
                    Button("Add the starter pipelines") {
                        AgentPipeline.starters(agents: dataStore.agents).forEach(dataStore.savePipeline)
                    }
                    .controlSize(.small)
                }
            } else {
                // More than a few pushed the agents above, and themselves,
                // out of the window.
                if dataStore.pipelines.count > 4 {
                    ScrollView { pipelineRows }
                        .frame(height: 200)
                } else {
                    pipelineRows
                }
            }
        }
    }

    private var pipelineRows: some View {
        VStack(spacing: AppTheme.Spacing.sm) {
            ForEach(dataStore.pipelines) { pipeline in
                HStack(spacing: AppTheme.Spacing.md) {
                    Text(pipeline.emoji)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(pipeline.name)
                            .font(.system(size: 12, weight: .semibold))
                        Text(pipelineSummary(pipeline))
                            .font(AppTheme.Typography.captionSecondary)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    // The names are for VoiceOver and Voice Control: in a
                    // list of seven, each button only said "Edit".
                    Button("Run") { runningPipeline = pipeline }
                        .accessibilityLabel("Run \(pipeline.name)")
                        .controlSize(.small)
                    Button("Edit") { editingPipeline = pipeline }
                        .accessibilityLabel("Edit \(pipeline.name)")
                        .buttonStyle(.plain)
                        .foregroundStyle(AppTheme.Colors.accentPrimary)
                    Button("Delete", role: .destructive) { pipelinePendingDeletion = pipeline }
                        .accessibilityLabel("Delete \(pipeline.name)")
                        .buttonStyle(.plain)
                        .foregroundStyle(AppTheme.Colors.accentRed)
                }
                .padding(AppTheme.Spacing.sm)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(AppTheme.Colors.backgroundSecondary.opacity(0.5))
                )
            }
        }
    }

    private func pipelineSummary(_ pipeline: AgentPipeline) -> String {
        pipeline.steps.map { step in
            dataStore.agent(withID: step.agentID)?.name ?? "Assistant"
        }.joined(separator: " → ")
    }

    private func save(_ edited: Agent, adding files: [URL]) {
        var agent = edited
        // Files still being added since the editor opened gave it their
        // collection, which the edit doesn't know of.
        let before = editingAgent?.knowledgeCollections ?? []
        let arrived = (dataStore.agent(withID: agent.id)?.knowledgeCollections ?? []).filter { !before.contains($0) }
        if !arrived.isEmpty { agent.knowledgeCollections = Set((agent.knowledgeCollections ?? []) + arrived).sorted() }
        dataStore.saveAgent(agent)
        if let editingAgent { agent.renameFiles(from: editingAgent, in: dataStore) }
        guard !files.isEmpty else { return }
        Task { [agent, dataStore] in
            await KnowledgeBaseStore.shared.imports.add(files, to: .shared, for: agent, in: dataStore)
        }
    }

    private func agentRow(_ agent: Agent) -> some View {
        HStack(spacing: AppTheme.Spacing.md) {
            Text(agent.emoji)
                .font(.system(size: 20))
                .frame(width: 28)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: AppTheme.Spacing.sm) {
                    Text(agent.name)
                        .font(.system(size: 13, weight: .semibold))
                    // Where this agent runs, resolved against the live setup —
                    // answers "which agent uses which model" at a glance.
                    Text(aiManager.resolvedModelDescription(for: agent))
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(AppTheme.Colors.textTertiary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background { Capsule().fill(AppTheme.Colors.backgroundTertiary.opacity(0.6)) }
                    if agent.useKnowledgeBase {
                        Image(systemName: "books.vertical")
                            .font(.system(size: 10))
                            .foregroundStyle(AppTheme.Colors.textTertiary)
                            .help("Uses the knowledge base")
                            .accessibilityLabel("Uses the knowledge base")
                    }
                    if !agent.allowTools {
                        Image(systemName: "wrench.and.screwdriver")
                            .font(.system(size: 10))
                            .foregroundStyle(AppTheme.Colors.textTertiary)
                            .opacity(0.5)
                            .help("MCP tools disabled")
                            .accessibilityLabel("MCP tools disabled")
                    } else if let allowed = agent.allowedToolIDs {
                        Image(systemName: "wrench.and.screwdriver")
                            .font(.system(size: 10))
                            .foregroundStyle(AppTheme.Colors.accentPrimary)
                            .accessibilityLabel("Limited to \(allowed.count) tool\(allowed.count == 1 ? "" : "s")")
                            .help("Limited to \(allowed.count) tool\(allowed.count == 1 ? "" : "s"): \(allowed.joined(separator: ", "))")
                    }
                }
                Text(agent.tagline.isEmpty ? String(agent.systemPrompt.prefix(80)) : agent.tagline)
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            if let adding = KnowledgeBaseStore.shared.imports.label(forOwner: agent.id) {
                ProgressView().controlSize(.mini)
                Text(adding)
                    .font(AppTheme.Typography.captionSecondary)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            Button("Edit") { editingAgent = agent }
                .accessibilityLabel("Edit \(agent.name)")
                .buttonStyle(.plain)
                .foregroundStyle(AppTheme.Colors.accentPrimary)

            Button {
                let duplicated = Agent(
                    name: Agent.copyName(for: agent.name, among: dataStore.agents.map(\.name)),
                    emoji: agent.emoji,
                    tagline: agent.tagline,
                    systemPrompt: agent.systemPrompt,
                    backend: agent.backend,
                    modelID: agent.modelID,
                    temperature: agent.temperature,
                    allowTools: agent.allowTools,
                    allowedToolIDs: agent.allowedToolIDs,
                    useKnowledgeBase: agent.useKnowledgeBase,
                    knowledgeCollections: agent.knowledgeCollections
                )
                dataStore.saveAgent(duplicated)
            } label: {
                Image(systemName: "plus.square.on.square")
            }
            .buttonStyle(.roomy)
            .foregroundStyle(.secondary)
            .help("Duplicate")
            .accessibilityLabel("Duplicate \(agent.name)")

            Button("Delete", role: .destructive) {
                agentPendingDeletion = agent
            }
            .accessibilityLabel("Delete \(agent.name)")
            .buttonStyle(.plain)
            .foregroundStyle(AppTheme.Colors.accentRed)
        }
        .padding(.vertical, 4)
    }

    // MARK: - Import / Export

    /// Saves an export, saying so if it fails instead of failing silently.
    private func write(_ data: Data, to url: URL) {
        do {
            try data.write(to: url, options: .atomic)
            showStatus("Saved \(url.lastPathComponent).")
        } catch {
            showStatus("Couldn't save \(url.lastPathComponent): \(error.localizedDescription)")
        }
    }

    /// What's in a file picked for import, saying so when it can't be read:
    /// choosing one did nothing at all.
    private func contents(of url: URL) -> Data? {
        do {
            return try Data(contentsOf: url)
        } catch {
            showStatus("Couldn't open \(url.lastPathComponent): \(error.localizedDescription)")
            return nil
        }
    }

    private func showStatus(_ message: String) {
        let id = UUID()
        statusID = id
        importStatus = message
        Task {
            // Long enough to read one that says what went wrong.
            try? await Task.sleep(for: .seconds(max(4, message.count / 10)))
            if statusID == id { importStatus = "" }
        }
    }

    private func exportAgents() {
        guard let data = dataStore.exportAgentsData() else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "LocalMind-Agents.json"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            write(data, to: url)
        }
    }

    private func importAgents() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            guard let data = contents(of: url) else { return }
            guard let file = ExportedList<Agent>(data), !file.items.isEmpty else {
                showStatus("That file doesn't contain any agents.")
                return
            }
            let count = dataStore.importAgents(file.items)
            showStatus("Imported \(count) agent\(count == 1 ? "" : "s")." + file.leftOut)
        }
    }

    private func exportPipelines() {
        guard let data = dataStore.exportPipelinesData() else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "LocalMind-Pipelines.json"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            write(data, to: url)
        }
    }

    private func importPipelines() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            guard let data = contents(of: url) else { return }
            guard let file = ExportedList<AgentPipeline>(data), !file.items.isEmpty else {
                showStatus("That file doesn't contain any pipelines.")
                return
            }
            let count = dataStore.importPipelines(file.items)
            showStatus("Imported \(count) pipeline\(count == 1 ? "" : "s")." + file.leftOut)
        }
    }
}

// MARK: - Editor

/// Create/edit sheet for a single agent.
struct AgentEditorView: View {
    let aiManager: AIServiceManager
    /// Names of the MCP tools currently connected (for the allowlist).
    let mcpToolNames: [String]
    /// The other agents' names, to warn about a duplicate.
    var otherAgentNames: [String] = []
    /// The agent, and files to add for it.
    let onSave: (Agent, [URL]) -> Void
    let onCancel: () -> Void

    private let existing: Agent?

    @State private var name: String
    @FocusState private var isNameFocused: Bool
    @State private var emoji: String
    @State private var tagline: String
    @State private var systemPrompt: String
    /// nil = follow the currently connected backend.
    @State private var backend: AIBackend?
    @State private var modelID: String
    @State private var usesCustomTemperature: Bool
    @State private var temperature: Double
    @State private var allowTools: Bool
    @State private var restrictTools: Bool
    @State private var selectedToolNames: Set<String>
    @State private var useKnowledgeBase: Bool
    @State private var restrictCollections: Bool
    @State private var selectedCollections: Set<String>
    /// Files picked here, added once the agent is saved.
    @State private var newFiles: [URL] = []

    /// Models offered by the picked backend, loaded live when it changes.
    @State private var backendModels: [String] = []
    @State private var backendReachable = true
    @State private var isLoadingModels = false

    init(
        agent: Agent?,
        aiManager: AIServiceManager,
        mcpToolNames: [String],
        otherAgentNames: [String] = [],
        onSave: @escaping (Agent, [URL]) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.existing = agent
        self.aiManager = aiManager
        self.mcpToolNames = mcpToolNames
        self.otherAgentNames = otherAgentNames
        self.onSave = onSave
        self.onCancel = onCancel
        _name = State(initialValue: agent?.name ?? "")
        _emoji = State(initialValue: agent?.emoji ?? "🤖")
        _tagline = State(initialValue: agent?.tagline ?? "")
        _systemPrompt = State(initialValue: agent?.systemPrompt ?? "")
        _backend = State(initialValue: agent?.backend)
        _modelID = State(initialValue: agent?.modelID ?? "")
        _usesCustomTemperature = State(initialValue: agent?.temperature != nil)
        _temperature = State(initialValue: agent?.temperature ?? aiManager.aiParameters.temperature)
        _allowTools = State(initialValue: agent?.allowTools ?? true)
        _restrictTools = State(initialValue: agent?.allowedToolIDs != nil)
        _selectedToolNames = State(initialValue: Set(agent?.allowedToolIDs ?? []))
        _useKnowledgeBase = State(initialValue: agent?.useKnowledgeBase ?? false)
        _restrictCollections = State(initialValue: agent?.knowledgeCollections != nil)
        _selectedCollections = State(initialValue: Set(agent?.knowledgeCollections ?? []))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
            HStack {
                Text(existing == nil ? "New Agent" : "Edit Agent")
                    .font(AppTheme.Typography.title2)
                Spacer()
                if existing == nil {
                    Menu {
                        ForEach(Agent.starterTemplates()) { template in
                            Button("\(template.emoji) \(template.name)") {
                                applyTemplate(template)
                            }
                        }
                    } label: {
                        Label("Start from template", systemImage: "sparkles")
                    }
                    .fixedSize()
                }
            }

            OutlineWriter(
                aiManager: aiManager,
                current: AgentOutline(name: name, emoji: emoji, tagline: tagline, instructions: systemPrompt)
            ) { written in
                name = written.name
                emoji = written.emoji
                tagline = written.tagline
                systemPrompt = written.instructions
            }

            ScrollView {
                Form {
                    HStack(spacing: AppTheme.Spacing.sm) {
                        TextField("Emoji", text: $emoji)
                            .frame(width: 100)
                            .help("One emoji used as this agent's face")
                        TextField("Name", text: $name)
                            .focused($isNameFocused)
                    }
                    if Agent.isName(name, takenAmong: otherAgentNames) {
                        Label("Another agent has this name. Auto-routing and links that name an agent can't tell them apart.", systemImage: "exclamationmark.triangle")
                            .font(AppTheme.Typography.captionSecondary)
                            .foregroundStyle(AppTheme.Colors.accentOrange)
                    }

                    TextField("Tagline (shown in pickers)", text: $tagline)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Instructions")
                            .font(AppTheme.Typography.caption)
                            .foregroundStyle(.secondary)
                        TextEditor(text: $systemPrompt)
                            .accessibilityLabel("Instructions")
                            .font(.system(size: 12))
                            .frame(height: 120)
                            .example("You are a patient gardener. Ask about soil and light before giving advice.", isShown: systemPrompt.isEmpty)
                            .overlay(
                                RoundedRectangle(cornerRadius: 4)
                                    .stroke(AppTheme.Colors.divider, lineWidth: 1)
                            )
                    }

                    Picker("Backend", selection: $backend) {
                        Text("Current (\(aiManager.currentBackend == .none ? "auto" : aiManager.currentBackend.rawValue))")
                            .tag(AIBackend?.none)
                        Text("Apple Intelligence").tag(Optional(AIBackend.appleFoundationModels))
                        Text("Ollama").tag(Optional(AIBackend.ollama))
                        Text("OpenAI Compatible").tag(Optional(AIBackend.openAICompatible))
                    }
                    .help("Pin this agent to a backend — a team run can then mix backends in parallel")

                    // One backend's model means nothing to another. It stayed
                    // picked, as "(unavailable)", and the agent answered with
                    // the default.
                    .onChange(of: backend) { old, new in
                        guard (old ?? aiManager.currentBackend) != (new ?? aiManager.currentBackend) else { return }
                        modelID = new == existing?.backend ? existing?.modelID ?? "" : ""
                    }

                    if !backendReachable {
                        Label("This backend isn't reachable right now — the agent will fall back to the current one until it comes online.", systemImage: "exclamationmark.triangle")
                            .font(AppTheme.Typography.caption)
                            .foregroundStyle(AppTheme.Colors.accentOrange)
                    }

                    Picker("Model", selection: $modelID) {
                        Text(isLoadingModels ? "Loading models…" : "Default (follow global setting)").tag("")
                        ForEach(backendModels, id: \.self) { model in
                            Text(model).tag(model)
                        }
                        // Keep a pinned model visible even when its backend is
                        // currently offline, so editing doesn't silently drop it.
                        if !modelID.isEmpty && !backendModels.contains(modelID) {
                            Text(isLoadingModels ? modelID : "\(modelID) (unavailable)").tag(modelID)
                        }
                    }

                    Toggle("Custom temperature", isOn: $usesCustomTemperature)
                    if usesCustomTemperature {
                        HStack {
                            Slider(value: $temperature, in: 0...2, step: 0.05)
                                .accessibilityLabel("Temperature")
                            Text(String(format: "%.2f", temperature))
                                .font(.system(.caption, design: .monospaced))
                                .frame(width: 36)
                        }
                    }

                    Toggle("Allow MCP tools", isOn: $allowTools)
                    if allowTools {
                        Toggle("Limit to specific tools", isOn: $restrictTools)
                            .padding(.leading, AppTheme.Spacing.lg)
                        if restrictTools {
                            if mcpToolNames.isEmpty {
                                Text("No MCP tools are connected right now. Names you've allowed before are kept.")
                                    .font(AppTheme.Typography.caption)
                                    .foregroundStyle(.secondary)
                                    .padding(.leading, AppTheme.Spacing.lg)
                            } else {
                                VStack(alignment: .leading, spacing: 4) {
                                    ForEach(mcpToolNames, id: \.self) { toolName in
                                        Toggle(toolName, isOn: Binding(
                                            get: { selectedToolNames.contains(toolName) },
                                            set: { included in
                                                if included {
                                                    selectedToolNames.insert(toolName)
                                                } else {
                                                    selectedToolNames.remove(toolName)
                                                }
                                            }
                                        ))
                                        .font(AppTheme.Typography.caption)
                                    }
                                    // Allowed, but of a server that's off or
                                    // gone: they couldn't be seen, or removed.
                                    ForEach(selectedToolNames.subtracting(mcpToolNames).sorted(), id: \.self) { toolName in
                                        Toggle("\(toolName) (not connected)", isOn: Binding(
                                            get: { true },
                                            set: { if !$0 { selectedToolNames.remove(toolName) } }
                                        ))
                                        .font(AppTheme.Typography.caption)
                                        .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.leading, AppTheme.Spacing.xl)
                            }
                        }
                    }

                    Toggle("Answer from your documents", isOn: $useKnowledgeBase)
                    if useKnowledgeBase {
                        FilesToAdd(
                            title: "Files of its own",
                            none: "None yet. With files of its own, the agent keeps to those.",
                            owner: existing, files: $newFiles
                        )
                        .padding(.leading, AppTheme.Spacing.lg)
                        let collections = KnowledgeBaseStore.shared.collections
                        if !collections.isEmpty {
                            Toggle("Keep to some of your collections", isOn: $restrictCollections)
                                .padding(.leading, AppTheme.Spacing.lg)
                            if restrictCollections {
                                CollectionChoice(collections: collections, selected: $selectedCollections)
                            }
                        }
                    }
                }
                // Room for the ring around the field being typed in, which
                // was cut off at the top.
                .padding(3)
            }

            HStack {
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                SaveButton(isDisabled: name.trimmingCharacters(in: .whitespaces).isEmpty
                           || systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) { save() }
            }
        }
        .padding(AppTheme.Spacing.xl)
        // Low enough for a small screen, where Save was behind the Dock.
        .frame(width: 540, height: 570)
        .takesDroppedFiles($newFiles) { useKnowledgeBase = true }
        // Typing the name used to go into the emoji field, the first one.
        .onAppear { isNameFocused = true }
        .task(id: backend) {
            await reloadBackendInfo()
        }
    }

    /// Fetches the picked backend's model list and reachability. Runs on
    /// appear and whenever the backend picker changes.
    private func reloadBackendInfo() async {
        isLoadingModels = true
        let target = backend ?? aiManager.currentBackend
        let models = await aiManager.modelIDs(for: target)
        // Another backend was picked meanwhile; its own load fills these in.
        // A slow answer used to list this one's models under the other.
        guard !Task.isCancelled else { return }
        backendModels = models
        let reachable = backend == nil ? true : await aiManager.isBackendAvailable(target)
        guard !Task.isCancelled else { return }
        backendReachable = reachable
        isLoadingModels = false
    }

    private func applyTemplate(_ template: Agent) {
        name = template.name
        emoji = template.emoji
        tagline = template.tagline
        systemPrompt = template.systemPrompt
        usesCustomTemperature = template.temperature != nil
        temperature = template.temperature ?? aiManager.aiParameters.temperature
        allowTools = template.allowTools
        useKnowledgeBase = template.useKnowledgeBase
    }

    private func save() {
        var agent = existing ?? Agent(name: name, systemPrompt: systemPrompt)
        agent.name = name.trimmingCharacters(in: .whitespaces)
        let trimmedEmoji = emoji.trimmingCharacters(in: .whitespacesAndNewlines)
        agent.emoji = trimmedEmoji.isEmpty ? "🤖" : String(trimmedEmoji.prefix(2))
        agent.tagline = tagline.trimmingCharacters(in: .whitespaces)
        agent.systemPrompt = systemPrompt
        agent.backend = backend
        agent.modelID = modelID.isEmpty ? nil : modelID
        agent.temperature = usesCustomTemperature ? temperature : nil
        agent.allowTools = allowTools
        agent.allowedToolIDs = (allowTools && restrictTools) ? Array(selectedToolNames).sorted() : nil
        agent.useKnowledgeBase = useKnowledgeBase
        // As in the project editor: only collections that still exist, and
        // a restriction to nothing means no restriction, which is how
        // retrieval reads an empty list anyway.
        let collections = selectedCollections.intersection(KnowledgeBaseStore.shared.collections).sorted()
        agent.knowledgeCollections = (useKnowledgeBase && restrictCollections && !collections.isEmpty) ? collections : nil
        agent.updatedAt = Date()
        onSave(agent, useKnowledgeBase ? newFiles : [])
    }
}
