//
//  AgentTeamView.swift
//  LocalMind
//
//  Created by Radoslav Slavov on 14.07.26.
//

import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Run several agents against the same prompt at once.
///
/// Each selected agent streams its answer into its own column concurrently.
/// Afterwards the user can copy an answer, continue any column as a normal
/// chat with that agent pinned, or ask for a synthesis that merges all
/// answers into one.
struct AgentTeamView: View {
    let aiManager: AIServiceManager
    let dataStore: DataStore
    let onClose: () -> Void

    /// Per-agent streaming state for the current run.
    private struct TeamRun {
        /// Identifies the run so a stopped one finishing late can't write
        /// into (or mark finished) the run that replaced it.
        let id = UUID()
        var text = ""
        var error: String?
        var isStreaming = true
        /// What the answer came with — its sources, model, tools and
        /// thinking — for the chat it can be opened as.
        var details = AnswerDetails()
        /// The answer a debate round is to revise.
        var before: (text: String, details: AnswerDetails)?
        /// Whether this is that answer, put back.
        var isFromBefore = false

        /// The answer from before the round, when the round's own didn't
        /// come: stopping a debate used to lose every answer it was about.
        /// Under an ID of its own, so the round can't write into it.
        func puttingBack(because reason: String) -> TeamRun? {
            guard let before else { return nil }
            var run = TeamRun()
            run.text = before.text
            run.details = before.details
            run.error = "\(reason) This is the answer from before the round."
            run.isStreaming = false
            run.isFromBefore = true
            return run
        }
    }

    private static let maxAgents = 4

    // Ordered selection so columns keep the order the user picked.
    @State private var selectedAgentIDs: [UUID] = []
    /// "Use my documents" goes for a team as it does for a chat. The button for
    /// it stands right beside "Ask multiple agents", and the team ignored it.
    @AppStorage("useKnowledgeBase") private var documentsOn = false
    @State private var prompt: String
    /// What the answers on screen were asked. The next question typed into
    /// the field used to stand in for it in a debate, a verdict, a synthesis
    /// and "Continue as chat".
    @State private var askedQuestion = ""
    @State private var askedImages: [Data] = []
    /// Files that go to every agent with the prompt.
    @State private var files: RequestFiles
    @State private var isTargetedByDrop = false
    // Agents captured at launch time — editing the selection mid-run must not
    // reshuffle the columns.
    @State private var runAgents: [Agent] = []
    @State private var runs: [UUID: TeamRun] = [:]
    @State private var runTasks: [UUID: Task<Void, Never>] = [:]

    @State private var synthesisText = ""
    @State private var isSynthesizing = false
    @State private var synthesisTask: Task<Void, Never>?
    @State private var synthesisPacer: TextPacer?

    // Debate: 1 = first answers, 2+ = revision rounds where each agent has
    // seen (and argued against) the others' previous answers.
    @State private var round = 0
    @State private var verdictText = ""
    @State private var isJudging = false
    @State private var judgeTask: Task<Void, Never>?
    @State private var judgePacer: TextPacer?

    @State private var confirmingClose = false
    @FocusState private var promptFocused: Bool

    /// Answers on screen, or on their way, that closing would lose.
    private var hasAnswers: Bool {
        isRunning || runs.values.contains { !$0.text.isEmpty }
    }

    private var isRunning: Bool {
        runs.values.contains { $0.isStreaming }
    }

    private var allFinished: Bool {
        !runAgents.isEmpty && !isRunning
    }

    /// With what's in the message box it's opened from, if anything is.
    init(
        aiManager: AIServiceManager, dataStore: DataStore,
        prompt: String = "", files: RequestFiles? = nil, onClose: @escaping () -> Void
    ) {
        self.aiManager = aiManager
        self.dataStore = dataStore
        self.onClose = onClose
        _prompt = State(initialValue: prompt)
        _files = State(initialValue: files ?? RequestFiles())
    }

    private var canRun: Bool {
        (!prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !files.isEmpty)
            && !selectedAgentIDs.isEmpty
            && !isRunning
            && aiManager.currentService != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            header
            agentChips
            promptRow
            Divider()
            if round >= 2 {
                HStack(spacing: 6) {
                    Image(systemName: "person.line.dotted.person")
                        .accessibilityHidden(true)
                        .font(.system(size: 11))
                    Text("Debate — round \(round): revised answers")
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(AppTheme.Colors.accentPrimary)
            }
            resultsArea
            if allFinished, runAgents.count >= 2 {
                postRunArea
            }
        }
        .padding(AppTheme.Spacing.lg)
        .frame(
            minWidth: 760, idealWidth: max(760, CGFloat(max(runAgents.count, 2)) * 340),
            maxWidth: .infinity, minHeight: 560, idealHeight: 640, maxHeight: .infinity
        )
        .onAppear {
            // Preselect the first two agents so a first run is one click away.
            if selectedAgentIDs.isEmpty {
                selectedAgentIDs = dataStore.agents.prefix(2).map(\.id)
            }
            promptFocused = true
        }
        .modifier(TakesFiles(files: files, isTargeted: $isTargetedByDrop) { promptFocused = true })
        .overlay {
            if isTargetedByDrop {
                RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadiusLarge)
                    .stroke(AppTheme.Colors.accentPrimary, lineWidth: 2)
            }
        }
        .onDisappear {
            cancelAll()
            files.readings.clear()
        }
        // Esc closes a sheet by itself, past the question Close asks.
        .interactiveDismissDisabled(hasAnswers)
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Agent Team")
                    .font(AppTheme.Typography.headline)
                Text("Send one prompt to several agents at once and compare — or combine — their answers.")
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Close") {
                // Esc threw every agent's answer away without a word.
                if hasAnswers { confirmingClose = true } else { onClose() }
            }
            .keyboardShortcut(.cancelAction)
            .confirmationDialog(
                isRunning ? "Stop the agents and close?" : "Close without keeping these answers?",
                isPresented: $confirmingClose
            ) {
                if !isRunning, !isJudging, !isSynthesizing {
                    Button("Open All as Chat") { openAllAsChat() }
                }
                Button(isRunning ? "Stop and Close" : "Close", role: .destructive) { onClose() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("An answer is kept only if you open it as a chat.")
            }
        }
    }

    // MARK: - Agent selection

    private var agentChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: AppTheme.Spacing.sm) {
                ForEach(dataStore.agents) { agent in
                    agentChip(agent)
                }
                if dataStore.agents.isEmpty {
                    Text("No agents yet — create some in Settings → Agents.")
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func agentChip(_ agent: Agent) -> some View {
        let isSelected = selectedAgentIDs.contains(agent.id)
        let selectionFull = selectedAgentIDs.count >= Self.maxAgents
        return Button {
            if isSelected {
                selectedAgentIDs.removeAll { $0 == agent.id }
            } else if !selectionFull {
                selectedAgentIDs.append(agent.id)
            }
        } label: {
            HStack(spacing: 4) {
                Text(agent.emoji)
                Text(agent.name)
                    .font(.system(size: 12, weight: .medium))
            }
            .padding(.horizontal, AppTheme.Spacing.md)
            .padding(.vertical, 5)
            .background {
                Capsule().fill(isSelected
                    ? AppTheme.Colors.accentPrimary.opacity(0.18)
                    : AppTheme.Colors.backgroundSecondary)
            }
            .overlay {
                Capsule().stroke(
                    isSelected ? AppTheme.Colors.accentPrimary : AppTheme.Colors.border,
                    lineWidth: 1
                )
            }
        }
        .buttonStyle(.plain)
        .opacity(!isSelected && selectionFull ? 0.4 : 1)
        .disabled(isRunning)
        .help(agent.tagline.isEmpty ? agent.name : agent.tagline)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: - Prompt

    private var promptRow: some View {
        VStack(alignment: .leading, spacing: 0) {
            promptField
            RequestFilesRow(files: files, text: prompt) { if canRun { run() } }
        }
    }

    private var promptField: some View {
        HStack(alignment: .center, spacing: AppTheme.Spacing.sm) {
            HoverIconButton(
                systemName: "paperclip",
                baseColor: AppTheme.Colors.textSecondary,
                hoverColor: AppTheme.Colors.accentPrimary,
                helpText: "Attach files or a folder"
            ) {
                AttachmentReadings.pick().forEach { files.attach($0) }
                promptFocused = true
            }

            TextField("Ask all selected agents…", text: $prompt, axis: .vertical)
                .textFieldStyle(.plain)
                .font(AppTheme.Typography.body)
                .lineLimit(1...4)
                .focused($promptFocused)
                .onSubmit { if canRun { run() } }
                .padding(.horizontal, AppTheme.Spacing.md)
                .padding(.vertical, AppTheme.Spacing.sm)
                .background {
                    RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadius)
                        .fill(AppTheme.Colors.backgroundSecondary)
                        .overlay {
                            RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadius)
                                .stroke(AppTheme.Colors.border, lineWidth: 1)
                        }
                }

            if isRunning {
                Button {
                    cancelAll()
                } label: {
                    Label("Stop", systemImage: "stop.fill")
                }
            } else {
                Button {
                    run()
                } label: {
                    Label(runAgents.isEmpty ? "Run" : "Run again", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canRun)
                .keyboardShortcut(.return, modifiers: .command)
            }
        }
    }

    private func looksInDocuments(_ agent: Agent) -> Bool { documentsOn || agent.useKnowledgeBase }

    // MARK: - Results

    /// Selected agents in selection order — the columns shown before a run.
    private var selectedAgents: [Agent] {
        selectedAgentIDs.compactMap { id in dataStore.agents.first { $0.id == id } }
    }

    @ViewBuilder
    private var resultsArea: some View {
        if runAgents.isEmpty && selectedAgents.isEmpty {
            VStack(spacing: AppTheme.Spacing.md) {
                Image(systemName: "person.3")
                    .accessibilityHidden(true)
                    .font(.system(size: 36, weight: .light))
                    .foregroundStyle(AppTheme.Colors.textTertiary)
                Text("Pick up to \(Self.maxAgents) agents, type a prompt, and run them side by side.")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if runAgents.isEmpty {
            // Selection preview — who's on the team and what each will run on,
            // shown before the first prompt goes out.
            HStack(alignment: .top, spacing: 0) {
                ForEach(Array(selectedAgents.enumerated()), id: \.element.id) { index, agent in
                    if index > 0 { Divider() }
                    agentPreviewColumn(agent)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                RoundedRectangle(cornerRadius: 8).stroke(AppTheme.Colors.border, lineWidth: 1)
            }
        } else {
            HStack(alignment: .top, spacing: 0) {
                ForEach(Array(runAgents.enumerated()), id: \.element.id) { index, agent in
                    if index > 0 { Divider() }
                    agentColumn(agent)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                RoundedRectangle(cornerRadius: 8).stroke(AppTheme.Colors.border, lineWidth: 1)
            }
        }
    }

    /// Pre-run column: the agent's card — persona, backend & model, abilities.
    private func agentPreviewColumn(_ agent: Agent) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            HStack(spacing: 6) {
                Text(agent.emoji)
                Text(agent.name)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(AppTheme.Colors.textPrimary)
                    .lineLimit(1)
                Spacer()
            }

            Text(aiManager.resolvedModelDescription(for: agent))
                .font(AppTheme.Typography.captionSecondary)
                .foregroundStyle(AppTheme.Colors.accentPrimary)
                .lineLimit(1)

            if !agent.tagline.isEmpty {
                Text(agent.tagline)
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text(String(agent.systemPrompt.prefix(160)) + (agent.systemPrompt.count > 160 ? "…" : ""))
                .font(AppTheme.Typography.captionSecondary)
                .foregroundStyle(AppTheme.Colors.textTertiary)
                .fixedSize(horizontal: false, vertical: true)

            Spacer()

            HStack(spacing: AppTheme.Spacing.sm) {
                if looksInDocuments(agent) {
                    Label("Knowledge", systemImage: "books.vertical")
                }
                if let temperature = agent.temperature {
                    Label(String(format: "%.2f", temperature), systemImage: "thermometer.medium")
                }
            }
            .font(.system(size: 10))
            .foregroundStyle(AppTheme.Colors.textTertiary)

            Text("Waiting for your prompt")
                .font(AppTheme.Typography.captionSecondary)
                .foregroundStyle(AppTheme.Colors.textTertiary)
                .italic()
        }
        .padding(AppTheme.Spacing.md)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func agentColumn(_ agent: Agent) -> some View {
        let run = runs[agent.id] ?? TeamRun(text: "", error: nil, isStreaming: false)
        return VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            HStack(spacing: 6) {
                Text(agent.emoji)
                Text(agent.name)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(AppTheme.Colors.textPrimary)
                    .lineLimit(1)
                Spacer()
                if run.isStreaming {
                    ProgressView().controlSize(.mini)
                } else {
                    // What did answer: with the agent's backend off, another
                    // one stood in, and this still named the agent's own.
                    Text(run.details.modelUsed ?? aiManager.resolvedModelDescription(for: agent))
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(AppTheme.Colors.textTertiary)
                        .lineLimit(1)
                        .help("The model this agent answered with")
                }
            }

            // A reasoning model streams its thinking in <think> tags first;
            // that showed up raw in the column until the answer finished.
            let visible = run.text.strippingThinkBlocks
            ScrollView {
                if visible.isEmpty && run.isStreaming {
                    HStack(spacing: AppTheme.Spacing.sm) {
                        ProgressView().controlSize(.small)
                        Text("Thinking…").foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    SourcedAnswer(
                        text: run.error.map { visible + "\n\n⚠️ \($0)" } ?? visible,
                        sources: run.isStreaming ? [] : run.details.sources ?? []
                    )
                        .environment(\.isTextArriving, run.isStreaming)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if !run.isStreaming, run.details.stoppedAtLengthLimit == true, !visible.isEmpty {
                        LengthLimitNote()
                    }
                }
            }

            HStack(spacing: AppTheme.Spacing.sm) {
                Button {
                    copyToPasteboard(run.text)
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
                .controlSize(.small)
                .disabled(run.text.isEmpty || run.isStreaming)

                Button {
                    continueAsChat(agent: agent, answer: run.text)
                } label: {
                    Label("Open as chat", systemImage: "bubble.left.and.text.bubble.right")
                }
                .controlSize(.small)
                .disabled(run.text.isEmpty || run.isStreaming)
                .help("Save this exchange as a conversation with \(agent.name) and keep talking")
            }
        }
        .padding(AppTheme.Spacing.md)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Synthesis

    /// Follow-up actions once a round has finished: argue another round,
    /// have a moderator pick a winner, or merge everything into one answer.
    private var postRunArea: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            HStack(spacing: AppTheme.Spacing.sm) {
                Button {
                    startDebateRound()
                } label: {
                    Label(round >= 2 ? "Another round" : "Debate round", systemImage: "person.line.dotted.person")
                }
                .help("Each agent reads the others' answers, critiques them, and revises its own")

                Button {
                    moderatorVerdict()
                } label: {
                    Label("Moderator verdict", systemImage: "checkmark.seal")
                }
                .disabled(isJudging)
                .help("An impartial moderator declares the winning answer")

                // Stays after a synthesis, as the verdict's does: one that
                // failed couldn't be tried again.
                Button {
                    synthesize()
                } label: {
                    Label("Synthesize", systemImage: "arrow.triangle.merge")
                }
                .disabled(isSynthesizing)
                .help("Combine all answers into one, resolving disagreements")
                Spacer()
                Button {
                    openAllAsChat()
                } label: {
                    Label("Open all as chat", systemImage: "bubble.left.and.text.bubble.right")
                }
                .disabled(isJudging || isSynthesizing)
                .help("Save the question, every answer, the verdict and the synthesis as one conversation")
            }

            if !verdictText.isEmpty || isJudging {
                resultPanel(
                    title: "Moderator verdict",
                    icon: "checkmark.seal",
                    text: verdictText,
                    isWorking: isJudging
                )
            }

            if !synthesisText.isEmpty || isSynthesizing {
                resultPanel(
                    title: "Synthesis",
                    icon: "arrow.triangle.merge",
                    text: synthesisText,
                    isWorking: isSynthesizing
                )
            }
        }
    }

    private func resultPanel(title: String, icon: String, text: String, isWorking: Bool) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            HStack {
                Label(title, systemImage: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(AppTheme.Colors.accentPrimary)
                if isWorking { ProgressView().controlSize(.mini) }
                Spacer()
                Button {
                    copyToPasteboard(text)
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
                .controlSize(.small)
                .disabled(text.isEmpty || isWorking)
            }
            ScrollView {
                let visible = text.strippingThinkBlocks
                MessageMarkdownView(text: visible.isEmpty ? "Working…" : visible)
                    .environment(\.isTextArriving, isWorking)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 160)
            .padding(AppTheme.Spacing.md)
            .background {
                RoundedRectangle(cornerRadius: 8)
                    .fill(AppTheme.Colors.accentPrimary.opacity(0.06))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(AppTheme.Colors.accentPrimary.opacity(0.4), lineWidth: 1)
                    }
            }
        }
    }

    // MARK: - Actions

    private func run() {
        guard aiManager.currentService != nil, files.readyToSend() else { return }
        cancelAll()

        let question = files.message(with: prompt)
        let agents = selectedAgentIDs.compactMap { id in dataStore.agents.first { $0.id == id } }
        guard !question.isEmpty, !agents.isEmpty else { return }

        askedQuestion = question
        askedImages = files.images
        runAgents = agents
        runs = [:]
        round = 1
        synthesisText = ""
        isSynthesizing = false
        verdictText = ""
        isJudging = false

        for agent in agents {
            launchAgentTask(agent: agent, userContent: question, searchedWith: question)
        }
    }

    /// Debate: each agent reads everyone's previous answers, critiques them,
    /// and streams a revised answer into a fresh round of columns.
    private func startDebateRound() {
        let question = askedQuestion
        let previous = runAgents.compactMap { agent -> (agent: Agent, answer: String)? in
            guard let text = runs[agent.id]?.text, !text.isEmpty else { return nil }
            return (agent, text)
        }
        guard previous.count >= 2 else { return }

        round += 1
        // A synthesis or verdict of the previous round would keep streaming
        // into the cleared panels.
        synthesisTask?.cancel()
        synthesisTask = nil
        synthesisPacer?.flush()
        isSynthesizing = false
        synthesisText = ""
        judgeTask?.cancel()
        judgeTask = nil
        judgePacer?.flush()
        isJudging = false
        verdictText = ""

        for agent in runAgents {
            // All of it has to fit what this agent's model reads at once.
            let window = aiManager.knownWindow(of: agent.backend, model: agent.modelID)
            let documents = looksInDocuments(agent) ? (window ?? 0) / 4 : 0
            let asked = Self.shortened(question, beside: previous.map(\.answer), window: window)
            let texts = ToolResultFitting.sharing(
                previous.map(\.answer),
                promptTokens: TokenEstimator.estimate(asked) + TokenEstimator.estimate(agent.systemPrompt) + documents + 150,
                window: window
            )
            let answers = zip(previous, texts).map { (agent: $0.agent, answer: $1) }
            let own = answers.first { $0.agent.id == agent.id }?.answer ?? "(you gave no answer)"
            let others = answers
                .filter { $0.agent.id != agent.id }
                .map { "[\($0.agent.name)]:\n\($0.answer)" }
                .joined(separator: "\n\n")
            let debatePrompt = """
            The question under debate: \(asked)

            Your previous answer:
            \(own)

            The other panelists answered:
            \(others)

            Point out where the other panelists are wrong — or concede where their \
            arguments are stronger — then give your single revised final answer. \
            Be direct, and change your position if a better argument exists.\(Self.language(of: question))
            """
            launchAgentTask(agent: agent, userContent: debatePrompt, searchedWith: question, revising: runs[agent.id])
        }
    }

    /// The question with its files cut to leave the answers their room, which
    /// is half of what the model reads if they need as much.
    private static func shortened(_ question: String, beside answers: [String], window: Int?) -> String {
        guard let window else { return question }
        let taken = answers.reduce(0) { $0 + TokenEstimator.estimate($1) }
        return ToolResultFitting.fittingFiles(in: question, promptTokens: min(taken, window / 2) + 400, window: window)
    }

    /// Streams one agent's answer to `userContent` into its column. Shared by
    /// the first run and every debate round. Documents are searched with
    /// `searchedWith`, the question: a debate round used to search with its
    /// instructions and everyone's answers, and found other passages.
    private func launchAgentTask(agent: Agent, userContent: String, searchedWith question: String, revising earlier: TeamRun? = nil) {
        AnswerNotifier.shared.runStarted()
        runTasks[agent.id]?.cancel()
        var run = TeamRun()
        if let earlier, !earlier.text.isEmpty { run.before = (earlier.text, earlier.details) }
        runs[agent.id] = run
        let runID = run.id

        let personalContext = ProfileStore.currentBackground()

        let parameters: AIParameters = {
            var params = aiManager.aiParameters
            if let temperature = agent.temperature {
                params.temperature = temperature
            }
            return params
        }()

        // Only tools with standing approval are exposed in team runs, so four
        // agents can't race each other through one approval dialog. The
        // agent's own allowlist narrows that set further.
        let preApproved = Set(aiManager.mcpService?.toolNamesNotRequiringApproval ?? [])
        var agentTools = agent.allowTools
            ? aiManager.getAvailableTools().filter { preApproved.contains($0.name) }
            : []
        if let allowed = agent.allowedToolIDs {
            agentTools = agentTools.filter { allowed.contains($0.name) }
        }
        let tools = agentTools.isEmpty ? nil : agentTools

        runTasks[agent.id] = Task {
            // Each agent resolves its own backend, so one team can mix
            // e.g. Ollama and Apple Intelligence and run them truly in
            // parallel. Unreachable pins fall back to the current service.
            guard let service = await aiManager.service(matching: agent.backend) else {
                if runs[agent.id]?.id == runID {
                    let reason = AIServiceError.noBackendAvailable.localizedDescription
                    runs[agent.id]?.error = reason
                    runs[agent.id]?.isStreaming = false
                    if let kept = runs[agent.id]?.puttingBack(because: reason) { runs[agent.id] = kept }
                    leaveEmptyRound()
                }
                return
            }
            var details = AnswerDetails()
            details.agentName = agent.name
            details.agentEmoji = agent.emoji
            var systemPrompt = agent.systemPrompt
            if !personalContext.isEmpty {
                systemPrompt = personalContext + "\n\n---\n\n" + systemPrompt
            }
            // Ground knowledge-base agents in their documents (respecting
            // their collection subscriptions), same as normal chats.
            if looksInDocuments(agent), !SmallTalk.isAll(of: question) {
                let hits = await KnowledgeBaseStore.shared.retrieve(
                    ChatGenerationService.retrievalQuery(from: question),
                    collections: agent.knowledgeCollections,
                    onlyIfAbout: agent.useKnowledgeBase ? nil : DocumentTalk.subject(of: question)
                )
                systemPrompt = KnowledgeHit.grounding(systemPrompt, in: hits)
                if !hits.isEmpty { details.sources = hits.map(\.source) }
            }
            let model = aiManager.model(for: agent, on: service)
            details.modelUsed = model ?? aiManager.defaultModelLabel(for: service.backend)
            let window = await aiManager.loadedWindow(of: model, on: service)
            var message = ChatMessage(role: .user, content: ToolResultFitting.fittingFiles(
                in: userContent, promptTokens: TokenEstimator.estimate(systemPrompt),
                window: window ?? aiManager.knownWindow(of: service.backend, model: model)
            ))
            message.images = askedImages
            let started = Date()
            let pacer = TextPacer { text in
                if runs[agent.id]?.id == runID { runs[agent.id]?.text += text }
            }

            do {
                // Streams the answer and runs any tools the agent calls,
                // feeding results back so the agent can actually use them (the
                // arena runs tools without a per-agent approval prompt).
                let outcome = try await aiManager.streamChatWithTools(
                    service: service,
                    messages: [message],
                    systemPrompt: systemPrompt,
                    modelOverride: model,
                    parameters: parameters,
                    tools: tools,
                    // What a tool returns is cut to fit, as in a chat.
                    serverWindow: window,
                    shouldContinue: { !Task.isCancelled },
                    onDelta: { pacer.add($0) }
                )
                pacer.flush()
                if !Task.isCancelled, runs[agent.id]?.id == runID {
                    let parts = outcome.text.separatingThinkBlocks
                    let seconds = Date().timeIntervalSince(started)
                    details.reasoning = parts.reasoning
                    if !outcome.toolRuns.isEmpty { details.toolRuns = outcome.toolRuns }
                    details.generationSeconds = seconds
                    details.promptTokens = outcome.usage?.promptTokens
                    details.completionTokens = outcome.usage?.completionTokens
                    details.tokensPerSecond = ChatGenerationService.tokensPerSecond(
                        usage: outcome.usage, wallSeconds: seconds - outcome.toolSeconds, displayText: outcome.displayText
                    )
                    if outcome.usage?.reachedLengthLimit == true { details.stoppedAtLengthLimit = true }
                    // Without the "🔧 name" lines: they were copied, saved
                    // and read by the other agents as part of the answer.
                    runs[agent.id]?.text = parts.answer
                    if parts.answer.isEmpty {
                        // A blank column said nothing about why.
                        runs[agent.id]?.error = parts.reasoning == nil
                            ? "The model returned an empty answer. Run it again, or give this agent another model."
                            : "The model finished thinking but didn't write an answer. Run it again, or raise the response length limit in Settings."
                    }
                }
            } catch {
                pacer.flush()
                if !Task.isCancelled, runs[agent.id]?.id == runID {
                    runs[agent.id]?.error = AIServiceError.message(for: error)
                }
            }
            guard runs[agent.id]?.id == runID else { return }
            // Drop hidden <think> reasoning so copies, saved chats, and
            // the synthesis prompt only carry the visible answer.
            if let raw = runs[agent.id]?.text {
                runs[agent.id]?.text = ChatGenerationService.withoutToolMarkers(raw.strippingThinkBlocks)
            }
            runs[agent.id]?.details = details
            runs[agent.id]?.isStreaming = false
            if let failure = runs[agent.id]?.error, let kept = runs[agent.id]?.puttingBack(because: failure) {
                runs[agent.id] = kept
            }
            leaveEmptyRound()
            // The last of them is in.
            if !isRunning, !Task.isCancelled {
                let count = runs.values.filter { !$0.text.isEmpty }.count
                AnswerNotifier.shared.runFinished(
                    "Agent Team",
                    answer: count == 0 ? "No agent could answer." : "\(count) \(count == 1 ? "answer is" : "answers are") ready."
                )
            }
        }
    }

    /// The answers on screen, cut where they'd be more together than the
    /// model that reads them takes in.
    private func quotedAnswers(to question: String) -> [(name: String, text: String)] {
        let given = runAgents.compactMap { agent -> (name: String, text: String)? in
            guard let text = runs[agent.id]?.text, !text.isEmpty else { return nil }
            return (agent.name, text)
        }
        let texts = ToolResultFitting.sharing(
            given.map(\.text),
            promptTokens: TokenEstimator.estimate(question) + 200,
            window: aiManager.knownWindow(of: nil)
        )
        return zip(given, texts).map { (name: $0.name, text: $1) }
    }

    /// An impartial moderator reads all answers and declares a winner.
    private func moderatorVerdict() {
        guard let service = aiManager.currentService, !isJudging else { return }
        let question = Self.shortened(askedQuestion, beside: runs.values.map(\.text), window: aiManager.knownWindow(of: nil))
        let answers = quotedAnswers(to: question).map { "<answer from=\"\($0.name)\">\n\($0.text)\n</answer>" }
        guard answers.count >= 2 else { return }

        isJudging = true
        verdictText = ""
        let judgePrompt = """
        You are an impartial debate moderator. The question: \(question)

        The panelists' answers:
        \(answers.joined(separator: "\n\n"))

        Declare the single best answer.\(Self.language(of: askedQuestion)) The first line is "🏆 " \
        and the name of whoever gave it. Then justify the call in under 100 words, \
        noting anything the winner still got wrong.
        """

        let pacer = TextPacer { verdictText += $0 }
        judgePacer = pacer
        judgeTask = Task {
            aiManager.beginRequest()
            defer { aiManager.endRequest() }
            do {
                for try await chunk in service.streamChat(
                    messages: [ChatMessage(role: .user, content: judgePrompt)],
                    systemPrompt: "You are a fair, decisive moderator. No fence-sitting.",
                    modelOverride: nil,
                    parameters: aiManager.parameters(temperature: 0.3),
                    tools: nil
                ) {
                    if Task.isCancelled { break }
                    if case .text(let text) = chunk { pacer.add(text) }
                }
            } catch {
                if !Task.isCancelled {
                    pacer.add("\n\n⚠️ \(AIServiceError.message(for: error))")
                }
            }
            // Cancelled: cancelAll has reset the state, and a new verdict may
            // already be streaming — this tail mustn't touch it.
            guard !Task.isCancelled else { return }
            pacer.flush()
            verdictText = Self.finished(verdictText)
            isJudging = false
        }
    }

    /// " Write in Bulgarian." With the task in English, and nothing said of
    /// it, a verdict on answers in Bulgarian came in English.
    private static func language(of question: String) -> String {
        AgentOutline.languageName(of: question).map { " Write in \($0)." } ?? ""
    }

    /// A verdict or synthesis as it's kept. One that came back empty, or was
    /// all thinking, made its panel vanish without a word.
    static func finished(_ text: String) -> String {
        let answer = text.strippingThinkBlocks.trimmingCharacters(in: .whitespacesAndNewlines)
        return answer.isEmpty ? nothingWritten : answer
    }

    private static let nothingWritten = "⚠️ The model didn't write an answer. Try again, or choose another model."

    private func cancelAll() {
        for task in runTasks.values { task.cancel() }
        runTasks = [:]
        synthesisTask?.cancel()
        synthesisTask = nil
        synthesisPacer?.flush()
        isSynthesizing = false
        judgeTask?.cancel()
        judgeTask = nil
        judgePacer?.flush()
        isJudging = false
        guard isRunning else { return }
        for (id, run) in runs where run.isStreaming {
            runs[id]?.isStreaming = false
            if let kept = run.puttingBack(because: "Stopped before it had finished revising.") { runs[id] = kept }
        }
        leaveEmptyRound()
    }

    /// A round nobody finished wasn't one: its number goes back too.
    private func leaveEmptyRound() {
        if round > 1, !isRunning, runs.values.allSatisfy({ $0.isFromBefore || $0.text.isEmpty }) { round -= 1 }
    }

    private func synthesize() {
        guard let service = aiManager.currentService, !isSynthesizing else { return }
        let question = Self.shortened(askedQuestion, beside: runs.values.map(\.text), window: aiManager.knownWindow(of: nil))
        let answers = quotedAnswers(to: question).map { "### \($0.name)\n\($0.text)" }
        guard answers.count >= 2 else { return }

        isSynthesizing = true
        synthesisText = ""
        let synthesisPrompt = """
        Several AI agents with different specialties each answered the same question. \
        Combine their answers into one final answer that keeps the best of each. Where \
        they disagree, say so explicitly and state which position is better supported and why. \
        Do not mention the agents' names or that multiple answers existed — just produce \
        the single best answer.\(Self.language(of: askedQuestion))

        Question: \(question)

        \(answers.joined(separator: "\n\n"))
        """

        let pacer = TextPacer { synthesisText += $0 }
        synthesisPacer = pacer
        synthesisTask = Task {
            aiManager.beginRequest()
            defer { aiManager.endRequest() }
            do {
                for try await chunk in service.streamChat(
                    messages: [ChatMessage(role: .user, content: synthesisPrompt)],
                    systemPrompt: "You are an expert editor who merges multiple drafts into one definitive answer.",
                    modelOverride: nil,
                    parameters: aiManager.aiParameters,
                    tools: nil
                ) {
                    if Task.isCancelled { break }
                    if case .text(let text) = chunk { pacer.add(text) }
                }
            } catch {
                if !Task.isCancelled {
                    pacer.add("\n\n⚠️ \(AIServiceError.message(for: error))")
                }
            }
            guard !Task.isCancelled else { return }
            pacer.flush()
            synthesisText = Self.finished(synthesisText)
            isSynthesizing = false
        }
    }

    /// Saves the exchange as a real conversation pinned to this agent, then
    /// asks the main window to open it so the user can keep talking.
    private func continueAsChat(agent: Agent, answer: String) {
        let question = askedQuestion
        var asked = ChatMessage(role: .user, content: question)
        asked.images = askedImages
        // Labelled with the agent, like the answers that follow; it used to
        // read "LocalMind" above the agent's own words.
        var reply = ChatMessage(role: .assistant, content: answer)
        // With the answer's sources, tools and model, as a chat answer has.
        reply.details = runs[agent.id]?.details ?? AnswerDetails()
        reply.agentName = agent.name
        reply.agentEmoji = agent.emoji
        var conversation = Conversation(
            title: Conversation.provisionalTitle(from: question) ?? "New Conversation",
            messages: [
                asked,
                reply
            ],
            toolType: .chat,
            emoji: agent.emoji,
            agentID: agent.id
        )
        conversation.updatedAt = Date()
        dataStore.saveConversation(conversation)
        NotificationCenter.default.post(name: .openConversation, object: conversation.id)
        onClose()
    }

    /// Everything on screen as one conversation. A synthesis or a verdict
    /// could only be copied, and opening one answer closed the others.
    private func openAllAsChat() {
        let answers = runAgents.compactMap { agent -> (agent: Agent, text: String, details: AnswerDetails)? in
            guard let run = runs[agent.id], !run.text.isEmpty else { return nil }
            return (agent, run.text, run.details)
        }
        guard !answers.isEmpty else { return }
        let conversation = Self.conversation(
            question: askedQuestion, images: askedImages, answers: answers, verdict: verdictText, synthesis: synthesisText
        )
        dataStore.saveConversation(conversation)
        NotificationCenter.default.post(name: .openConversation, object: conversation.id)
        onClose()
    }

    static func conversation(
        question: String,
        images: [Data] = [],
        answers: [(agent: Agent, text: String, details: AnswerDetails)],
        verdict: String,
        synthesis: String
    ) -> Conversation {
        var asked = ChatMessage(role: .user, content: question)
        asked.images = images
        var messages = [asked]
        for answer in answers {
            var reply = ChatMessage(role: .assistant, content: answer.text)
            reply.details = answer.details
            reply.agentName = answer.agent.name
            reply.agentEmoji = answer.agent.emoji
            messages.append(reply)
        }
        for (name, text) in [("Moderator", verdict), ("Synthesis", synthesis)] where !text.isEmpty && text != nothingWritten {
            var reply = ChatMessage(role: .assistant, content: text)
            reply.agentName = name
            messages.append(reply)
        }
        return Conversation(
            title: Conversation.provisionalTitle(from: question) ?? "Agent Team",
            messages: messages,
            toolType: .chat
        )
    }

    private func copyToPasteboard(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }
}
