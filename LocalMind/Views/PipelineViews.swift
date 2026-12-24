//
//  PipelineViews.swift
//  LocalMind
//
//  Created by Radoslav Slavov on 14.07.26.
//

import SwiftUI

// MARK: - Editor

/// Create/edit sheet for an agent pipeline — an ordered chain of agents,
/// each transforming the previous step's output.
struct PipelineEditorView: View {
    let dataStore: DataStore
    let onSave: (AgentPipeline) -> Void
    let onCancel: () -> Void

    private let existing: AgentPipeline?

    @State private var name: String
    @FocusState private var isNameFocused: Bool
    @State private var emoji: String
    @State private var steps: [PipelineStep]

    init(
        pipeline: AgentPipeline?,
        dataStore: DataStore,
        onSave: @escaping (AgentPipeline) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.existing = pipeline
        self.dataStore = dataStore
        self.onSave = onSave
        self.onCancel = onCancel
        _name = State(initialValue: pipeline?.name ?? "")
        _emoji = State(initialValue: pipeline?.emoji ?? "🔗")
        // One starter step, pre-filled so a new user sees what an instruction
        // looks like instead of a blank form.
        // A step whose agent has been deleted runs as the default assistant;
        // say so in its picker instead of leaving it blank.
        let agentIDs = Set(dataStore.agents.map(\.id))
        _steps = State(initialValue: pipeline?.steps.map { step in
            var step = step
            if let id = step.agentID, !agentIDs.contains(id) { step.agentID = nil }
            return step
        } ?? [PipelineStep(instruction: "")])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
            VStack(alignment: .leading, spacing: 2) {
                Text(existing == nil ? "New Pipeline" : "Edit Pipeline")
                    .font(AppTheme.Typography.title2)
                Text("Each step receives the previous step's output — e.g. Writer drafts → Critic reviews → Writer revises.")
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: AppTheme.Spacing.sm) {
                TextField("Emoji", text: $emoji)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 60)
                TextField("Name (e.g. Draft & Review)", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .focused($isNameFocused)
                    .onAppear { isNameFocused = true }
            }

            ScrollView {
                VStack(spacing: AppTheme.Spacing.sm) {
                    ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                        stepRow(index: index, step: step)
                    }
                }
            }
            .frame(maxHeight: 300)

            Button {
                steps.append(PipelineStep())
            } label: {
                Label("Add step", systemImage: "plus")
            }
            .controlSize(.small)

            HStack {
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Save") { save() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || steps.isEmpty)
            }
        }
        .padding(AppTheme.Spacing.xl)
        .frame(width: 520)
    }

    private func stepRow(index: Int, step: PipelineStep) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            HStack {
                Text("Step \(index + 1)")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(AppTheme.Colors.accentPrimary)

                Picker("Agent for step \(index + 1)", selection: binding(for: step.id, \.agentID, default: nil)) {
                    Text("Default assistant").tag(UUID?.none)
                    ForEach(dataStore.agents) { agent in
                        Text("\(agent.emoji) \(agent.name)").tag(Optional(agent.id))
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: 200)

                Spacer()

                Button {
                    moveStep(step.id, by: -1)
                } label: {
                    Image(systemName: "chevron.up").font(.system(size: 11))
                }
                .buttonStyle(.roomy)
                .foregroundStyle(.secondary)
                .disabled(index == 0)
                .help("Move step up")
                .accessibilityLabel("Move step up")

                Button {
                    moveStep(step.id, by: 1)
                } label: {
                    Image(systemName: "chevron.down").font(.system(size: 11))
                }
                .buttonStyle(.roomy)
                .foregroundStyle(.secondary)
                .disabled(index == steps.count - 1)
                .help("Move step down")
                .accessibilityLabel("Move step down")

                Button {
                    steps.removeAll { $0.id == step.id }
                } label: {
                    Image(systemName: "trash").font(.system(size: 11))
                }
                .buttonStyle(.roomy)
                .foregroundStyle(.secondary)
                .disabled(steps.count <= 1)
                .help("Remove step")
                .accessibilityLabel("Remove step")
            }

            TextField(
                index == 0 ? "Instruction (e.g. Draft an answer to the request)" : "Instruction (e.g. Critique the draft above)",
                text: binding(for: step.id, \.instruction, default: ""),
                axis: .vertical
            )
            .textFieldStyle(.roundedBorder)
            .font(.caption)
            .lineLimit(1...3)
        }
        .padding(AppTheme.Spacing.sm)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(AppTheme.Colors.backgroundSecondary.opacity(0.5))
        )
    }

    /// A field of one step, found by id rather than position: a binding
    /// holding a position reads past the end once a step above is removed.
    private func binding<Value>(
        for id: UUID,
        _ keyPath: WritableKeyPath<PipelineStep, Value>,
        default fallback: Value
    ) -> Binding<Value> {
        Binding(
            get: { steps.first { $0.id == id }?[keyPath: keyPath] ?? fallback },
            set: { value in
                guard let index = steps.firstIndex(where: { $0.id == id }) else { return }
                steps[index][keyPath: keyPath] = value
            }
        )
    }

    private func moveStep(_ id: UUID, by offset: Int) {
        guard let index = steps.firstIndex(where: { $0.id == id }) else { return }
        let target = index + offset
        guard steps.indices.contains(target) else { return }
        withAnimation(AppTheme.Animations.quick) {
            steps.swapAt(index, target)
        }
    }

    private func save() {
        var pipeline = existing ?? AgentPipeline(name: name)
        pipeline.name = name.trimmingCharacters(in: .whitespaces)
        let trimmedEmoji = emoji.trimmingCharacters(in: .whitespacesAndNewlines)
        pipeline.emoji = trimmedEmoji.isEmpty ? "🔗" : String(trimmedEmoji.prefix(2))
        pipeline.steps = steps
        onSave(pipeline)
    }
}

// MARK: - Runner

/// Runs a pipeline: one prompt in, each step streaming its output in order,
/// with the final result saveable as a conversation.
struct PipelineRunnerView: View {
    /// How a finished step ran, kept for the saved chat's stats.
    private struct StepStats {
        let seconds: Double
        let model: String?
        let usage: AIUsage?
        let tokensPerSecond: Double?
    }

    let pipeline: AgentPipeline
    let aiManager: AIServiceManager
    let dataStore: DataStore
    let onClose: () -> Void

    @State private var input: String
    /// What the steps on screen worked on: the field may have been edited
    /// since, and "Open as chat" saved the edit as the question.
    @State private var askedRequest = ""
    @State private var askedImages: [Data] = []
    /// Files the pipeline works on.
    @State private var files: RequestFiles
    @State private var isTargetedByDrop = false
    @State private var stepOutputs: [String] = []
    /// Tools each step ran, so a pipeline isn't a black box when a step
    /// depends on a tool that failed or returned something unexpected.
    @State private var stepToolRuns: [[ToolRun]] = []
    /// The documents each step's agent answered from.
    @State private var stepSources: [[MessageSource]] = []
    /// What each step was sent, how long it took and what it thought, so a
    /// step that went wrong can be traced to what it was given.
    @State private var stepInputs: [String] = []
    @State private var stepStats: [StepStats?] = []
    @State private var stepReasoning: [String?] = []
    @State private var expandedInputs: Set<Int> = []
    @State private var currentStep = -1
    @State private var isRunning = false
    /// The run allowed to write state. A stopped run is still unwinding when
    /// Stop → Run starts the next, and its tail used to mark the new run
    /// finished and append its last words to the new step outputs.
    @State private var activeRunID: UUID?
    @State private var runError: String?
    /// The step a stopped or failed run got to. It can carry on from there:
    /// running it all again repeated minutes of finished steps.
    @State private var unfinishedStep: Int?
    @State private var runTask: Task<Void, Never>?
    @State private var confirmingClose = false
    @FocusState private var inputFocused: Bool

    /// With what's in the message box it's started from, if anything is.
    init(
        pipeline: AgentPipeline, aiManager: AIServiceManager, dataStore: DataStore,
        request: String = "", files: RequestFiles? = nil, onClose: @escaping () -> Void
    ) {
        self.pipeline = pipeline
        self.aiManager = aiManager
        self.dataStore = dataStore
        self.onClose = onClose
        _input = State(initialValue: request)
        _files = State(initialValue: files ?? RequestFiles())
    }

    private var hasRun: Bool { !stepOutputs.isEmpty }
    /// A run stopped or failed part-way still has the steps before that,
    /// which could only be copied out one at a time.
    private var hasOutput: Bool { !isRunning && stepOutputs.contains { !$0.isEmpty } }
    private var finishedSuccessfully: Bool {
        hasRun && !isRunning && runError == nil && !(stepOutputs.last ?? "").isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(pipeline.emoji) \(pipeline.name)")
                        .font(AppTheme.Typography.headline)
                    Text(stepsSummary)
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Close") {
                    // Esc threw away minutes of work without a word.
                    if isRunning || hasOutput { confirmingClose = true } else { onClose() }
                }
                .keyboardShortcut(.cancelAction)
                .confirmationDialog(
                    isRunning ? "Stop this pipeline and close it?" : "Close without keeping these results?",
                    isPresented: $confirmingClose
                ) {
                    if hasOutput { Button("Open as Chat") { saveAsChat() } }
                    Button(isRunning ? "Stop and Close" : "Close", role: .destructive) {
                        runTask?.cancel()
                        onClose()
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("What the steps wrote is kept only if you open it as a chat.")
                }
            }

            HStack(spacing: AppTheme.Spacing.sm) {
                HoverIconButton(
                    systemName: "paperclip",
                    baseColor: AppTheme.Colors.textSecondary,
                    hoverColor: AppTheme.Colors.accentPrimary,
                    helpText: "Attach files or a folder"
                ) {
                    AttachmentReadings.pick().forEach { files.attach($0) }
                    inputFocused = true
                }
                TextField("What should the pipeline work on?", text: $input, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...4)
                    .focused($inputFocused)
                    .onSubmit { if canRun { run() } }
                if isRunning {
                    Button {
                        runTask?.cancel()
                        unfinishedStep = currentStep
                        isRunning = false
                        currentStep = -1
                    } label: {
                        Label("Stop", systemImage: "stop.fill")
                    }
                } else {
                    Button {
                        run()
                    } label: {
                        Label(hasRun ? "Run again" : "Run", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canRun)
                }
            }

            VStack(alignment: .leading, spacing: 0) {
                RequestFilesRow(files: files, text: input) { if canRun { run() } }
            }

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                    if !hasRun {
                        Text("Each step's output feeds the next. Results appear here as they stream.")
                            .font(AppTheme.Typography.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.top, AppTheme.Spacing.xl)
                    } else {
                        ForEach(Array(pipeline.steps.enumerated()), id: \.element.id) { index, step in
                            stepOutputView(index: index, step: step)
                        }
                    }
                    if let runError {
                        Label(runError, systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(AppTheme.Colors.accentOrange)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if hasOutput {
                HStack {
                    if let step = unfinishedStep, step > 0 {
                        Button {
                            run(from: step)
                        } label: {
                            Label("Carry on from step \(step + 1)", systemImage: "arrow.clockwise")
                        }
                        .disabled(aiManager.currentService == nil)
                        .help("Keeps the steps before it and runs the rest")
                    }
                    Spacer()
                    if finishedSuccessfully {
                        Button {
                            copyFinalOutput()
                        } label: {
                            Label("Copy final output", systemImage: "doc.on.doc")
                        }
                    }
                    Button {
                        saveAsChat()
                    } label: {
                        Label("Open as chat", systemImage: "bubble.left.and.text.bubble.right")
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(AppTheme.Spacing.lg)
        .frame(minWidth: 620, idealWidth: 680, minHeight: 480, idealHeight: 540)
        .onAppear { inputFocused = true }
        // Esc closes a sheet by itself, past the question Close asks.
        .interactiveDismissDisabled(isRunning || hasOutput)
        .modifier(TakesFiles(files: files, isTargeted: $isTargetedByDrop) { inputFocused = true })
        .overlay {
            if isTargetedByDrop {
                RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadiusLarge)
                    .stroke(AppTheme.Colors.accentPrimary, lineWidth: 2)
            }
        }
        .onDisappear {
            runTask?.cancel()
            files.readings.clear()
        }
    }

    private var stepsSummary: String {
        pipeline.steps.enumerated().map { index, step in
            let name = dataStore.agent(withID: step.agentID)?.name ?? "LocalMind"
            return "\(index + 1). \(name)"
        }.joined(separator: " → ")
    }

    private var canRun: Bool {
        (!input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !files.isEmpty)
            && !pipeline.steps.isEmpty
            && !isRunning
            && aiManager.currentService != nil
    }

    @ViewBuilder
    private func stepOutputView(index: Int, step: PipelineStep) -> some View {
        let agent = dataStore.agent(withID: step.agentID)
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            HStack(spacing: 6) {
                Text("\(index + 1)")
                    .font(.system(size: 10, weight: .bold))
                    .frame(width: 16, height: 16)
                    .background(Circle().fill(AppTheme.Colors.accentPrimary.opacity(0.15)))
                    .foregroundStyle(AppTheme.Colors.accentPrimary)
                Text("\(agent?.emoji ?? "🤖") \(agent?.name ?? "LocalMind")")
                    .font(.system(size: 12, weight: .semibold))
                if !step.instruction.isEmpty {
                    Text("— \(step.instruction)")
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                if currentStep == index {
                    ProgressView().controlSize(.mini)
                } else if index < stepStats.count, let seconds = stepStats[index]?.seconds {
                    Text(AgentPipeline.durationLabel(seconds))
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                if currentStep != index, index < stepOutputs.count, !stepOutputs[index].isEmpty {
                    Button {
                        copy(stepOutputs[index])
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .buttonStyle(.borderless)
                    .help("Copy this step's output")
                    .accessibilityLabel("Copy step \(index + 1) output")
                }
            }
            if index < stepInputs.count, !stepInputs[index].isEmpty {
                DisclosureGroup(isExpanded: Binding(
                    get: { expandedInputs.contains(index) },
                    set: { if $0 { expandedInputs.insert(index) } else { expandedInputs.remove(index) } }
                )) {
                    ScrollView {
                        Text(stepInputs[index])
                            .font(.system(size: 11, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 160)
                    .padding(AppTheme.Spacing.sm)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(AppTheme.Colors.backgroundSecondary.opacity(0.5))
                    )
                } label: {
                    Text("What this step was sent")
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(.secondary)
                }
            }
            if index < stepToolRuns.count, !stepToolRuns[index].isEmpty {
                ToolRunTranscript(runs: stepToolRuns[index])
            }
            // A reasoning model streams its thinking inside <think> tags;
            // show only the answer, as the chat does.
            let raw = index < stepOutputs.count ? stepOutputs[index] : ""
            let shown = raw.strippingThinkBlocks
            if !shown.isEmpty {
                SourcedAnswer(text: shown, sources: index < stepSources.count ? stepSources[index] : [])
                    .environment(\.isTextArriving, isRunning)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(AppTheme.Spacing.sm)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(AppTheme.Colors.backgroundSecondary.opacity(0.5))
                    )
                // The next step works from what's here, so it matters more
                // than in a chat that it isn't all of it.
                if currentStep != index, index < stepStats.count, stepStats[index]?.usage?.reachedLengthLimit == true {
                    LengthLimitNote()
                }
            } else if currentStep == index {
                Text(raw.contains("<think>") ? "Thinking…" : "Working…")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// Runs the steps from `start` on. Past the first, the ones before keep
    /// what they wrote, and the request stays the one they worked on.
    private func run(from start: Int = 0) {
        // It goes with the files, once they're read.
        guard start > 0 || files.readyToSend() else { return }
        runTask?.cancel()
        runError = nil
        unfinishedStep = nil
        let count = pipeline.steps.count
        stepOutputs = AgentPipeline.keeping(start, of: stepOutputs, count: count, empty: "")
        stepToolRuns = AgentPipeline.keeping(start, of: stepToolRuns, count: count, empty: [])
        stepSources = AgentPipeline.keeping(start, of: stepSources, count: count, empty: [])
        stepInputs = AgentPipeline.keeping(start, of: stepInputs, count: count, empty: "")
        stepStats = AgentPipeline.keeping(start, of: stepStats, count: count, empty: nil)
        stepReasoning = AgentPipeline.keeping(start, of: stepReasoning, count: count, empty: nil)
        expandedInputs = []
        isRunning = true
        AnswerNotifier.shared.runStarted()
        let request = start > 0 ? askedRequest : files.message(with: input)
        askedRequest = request
        if start == 0 { askedImages = files.images }
        let runID = UUID()
        activeRunID = runID
        let personalContext = ProfileStore.currentBackground()

        runTask = Task {
            var previousOutput = start > 0 ? stepOutputs[start - 1] : request
            for (index, step) in pipeline.steps.enumerated() where index >= start {
                if Task.isCancelled || activeRunID != runID { break }
                currentStep = index

                let agent = dataStore.agent(withID: step.agentID)
                guard let service = await aiManager.service(matching: agent?.backend) else {
                    if activeRunID == runID {
                        runError = AIServiceError.noBackendAvailable.localizedDescription
                    }
                    break
                }

                var systemPrompt = agent.flatMap { $0.systemPrompt.isEmpty ? nil : $0.systemPrompt }
                    ?? AgentPipeline.defaultStepSystemPrompt
                if !personalContext.isEmpty {
                    systemPrompt = personalContext + "\n\n---\n\n" + systemPrompt
                }
                // An agent that answers from the user's documents does so
                // here too. Steps used to run without them, so a pipeline
                // built around one made up what the documents say.
                var sources: [MessageSource] = []
                let documentsOn = UserDefaults.standard.bool(forKey: "useKnowledgeBase")
                if AgentPipeline.looksInDocuments(step: index, agent: agent, documentsOn: documentsOn) {
                    let hits = await KnowledgeBaseStore.shared.retrieve(
                        AgentPipeline.stepSearch(request: request, instruction: step.instruction),
                        collections: agent?.knowledgeCollections,
                        onlyIfAbout: agent?.useKnowledgeBase == true ? nil : DocumentTalk.subject(of: request)
                    )
                    if Task.isCancelled || activeRunID != runID { break }
                    systemPrompt = KnowledgeHit.grounding(systemPrompt, in: hits)
                    sources = hits.map(\.source)
                }
                // A long draft with the request before it and the task after
                // could be more than the model reads, which lost the request.
                let model = aiManager.model(for: agent, on: service)
                let loadedWindow = await aiManager.loadedWindow(of: model, on: service)
                let window = loadedWindow ?? aiManager.knownWindow(of: service.backend, model: model)
                let fixed = TokenEstimator.estimate(systemPrompt) + TokenEstimator.estimate(step.instruction) + 50
                // The files of the request make room for the draft first.
                let draft = index == 0 ? 0 : min(TokenEstimator.estimate(previousOutput), (window ?? 0) / 2)
                let given = ToolResultFitting.fittingFiles(in: request, promptTokens: fixed + draft, window: window)
                let handedOn = index == 0 ? previousOutput : ToolResultFitting.sharing(
                    [previousOutput],
                    promptTokens: fixed + TokenEstimator.estimate(given),
                    window: window
                )[0]
                let userContent = AgentPipeline.stepPrompt(
                    index: index,
                    request: given,
                    previousOutput: handedOn,
                    instruction: step.instruction
                )
                stepInputs[index] = userContent
                var message = ChatMessage(role: .user, content: userContent)
                // The first step looks at the pictures; the rest have what it wrote.
                if index == 0 { message.images = askedImages }
                let started = Date()
                let pacer = TextPacer { text in
                    if activeRunID == runID { stepOutputs[index] += text }
                }

                let parameters: AIParameters = {
                    var params = aiManager.aiParameters
                    if let temperature = agent?.temperature {
                        params.temperature = temperature
                    }
                    return params
                }()

                do {
                    // Steps run agents, and agents carry tool settings — so a
                    // step has to honour them. Passing no tools here meant a
                    // pipeline built around a web-search agent quietly did no
                    // searching.
                    let outcome = try await aiManager.streamChatWithTools(
                        service: service,
                        messages: [message],
                        systemPrompt: systemPrompt,
                        modelOverride: model,
                        parameters: parameters,
                        tools: aiManager.tools(for: agent),
                        serverWindow: loadedWindow,
                        shouldContinue: { !Task.isCancelled },
                        onDelta: { pacer.add($0) }
                    )
                    pacer.flush()
                    // Stopped mid-step: that's the user's doing, not an empty step.
                    if Task.isCancelled || activeRunID != runID { break }
                    // Keep the clean text for the next step; the markers the
                    // user watched stay out of what gets handed downstream.
                    let parts = outcome.text.separatingThinkBlocks
                    stepOutputs[index] = parts.answer
                    stepReasoning[index] = parts.reasoning
                    stepToolRuns[index] = outcome.toolRuns
                    stepSources[index] = sources
                    let seconds = Date().timeIntervalSince(started)
                    stepStats[index] = StepStats(
                        seconds: seconds,
                        model: model ?? aiManager.defaultModelLabel(for: service.backend),
                        usage: outcome.usage,
                        tokensPerSecond: ChatGenerationService.tokensPerSecond(
                            usage: outcome.usage, wallSeconds: seconds - outcome.toolSeconds, displayText: outcome.displayText
                        )
                    )
                } catch {
                    pacer.flush()
                    if !Task.isCancelled, activeRunID == runID {
                        runError = AIServiceError.message(for: error)
                    }
                    break
                }

                stepOutputs[index] = stepOutputs[index].strippingThinkBlocks
                if stepOutputs[index].isEmpty {
                    runError = Self.emptyStep(index + 1, thought: stepReasoning[index] != nil)
                    break
                }
                previousOutput = stepOutputs[index]
            }
            guard activeRunID == runID else { return }
            // A step that failed part-way still has its thinking and the
            // "🔧 name" lines in it, which were copied and saved as output.
            stepOutputs = stepOutputs.map { ChatGenerationService.withoutToolMarkers($0.strippingThinkBlocks) }
            if runError != nil { unfinishedStep = currentStep }
            if !Task.isCancelled {
                AnswerNotifier.shared.runFinished(pipeline.name, answer: runError ?? stepOutputs.last ?? "")
            }
            currentStep = -1
            isRunning = false
        }
    }

    /// Why a step left nothing for the next one, as far as can be told.
    static func emptyStep(_ number: Int, thought: Bool) -> String {
        thought
            ? "Step \(number) finished thinking but didn't write an answer. Try it again, or raise the response length limit in Settings."
            : "The model wrote nothing for step \(number). Try it again, or give its agent another model."
    }

    private func copyFinalOutput() {
        guard let final = stepOutputs.last, !final.isEmpty else { return }
        copy(final)
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// Saves the whole run as a conversation — the request, then every step's
    /// output as an attributed assistant message — and opens it.
    private func saveAsChat() {
        let request = askedRequest
        var asked = ChatMessage(role: .user, content: request)
        asked.images = askedImages
        var messages = [asked]
        for (index, step) in pipeline.steps.enumerated() where index < stepOutputs.count && !stepOutputs[index].isEmpty {
            let agent = dataStore.agent(withID: step.agentID)
            var message = ChatMessage(role: .assistant, content: stepOutputs[index])
            // "LocalMind" for the default assistant, as the chat names it.
            message.agentName = "\(agent?.name ?? "LocalMind") (step \(index + 1))"
            message.agentEmoji = agent?.emoji
            if index < stepReasoning.count { message.reasoning = stepReasoning[index] }
            if index < stepStats.count, let stats = stepStats[index] {
                message.generationSeconds = stats.seconds
                message.modelUsed = stats.model
                message.tokensPerSecond = stats.tokensPerSecond
                message.promptTokens = stats.usage?.promptTokens
                message.completionTokens = stats.usage?.completionTokens
                if stats.usage?.reachedLengthLimit == true { message.stoppedAtLengthLimit = true }
            }
            // Keep what each step ran, so the saved chat shows the tools too.
            if index < stepToolRuns.count, !stepToolRuns[index].isEmpty {
                message.toolRuns = stepToolRuns[index]
            }
            if index < stepSources.count, !stepSources[index].isEmpty {
                message.sources = stepSources[index]
            }
            messages.append(message)
        }
        var conversation = Conversation(
            // On one line, like any chat title: a request with line breaks
            // used to give the sidebar a multi-line title.
            title: "\(pipeline.emoji) " + (Conversation.provisionalTitle(from: request) ?? pipeline.name),
            messages: messages,
            toolType: .chat,
            emoji: pipeline.emoji
        )
        conversation.updatedAt = Date()
        dataStore.saveConversation(conversation)
        NotificationCenter.default.post(name: .openConversation, object: conversation.id)
        onClose()
    }
}

/// Under an answer in a team or a pipeline that ran into the limit set for
/// answers. It just ended there, mid-sentence.
struct LengthLimitNote: View {
    var body: some View {
        Label("Cut off at the response length limit. You can raise it in Settings.", systemImage: "scissors")
            .font(AppTheme.Typography.captionSecondary)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
