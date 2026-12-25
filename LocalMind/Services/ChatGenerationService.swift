//
//  ChatGenerationService.swift
//  LocalMind
//
//  Created by Radoslav Slavov on 14.07.26.
//

import Foundation

/// Picks which agent should answer a message in auto-route mode.
/// Pure functions so routing behaviour is unit-testable.
nonisolated enum AgentRouter {
    /// Builds the classification prompt listing every agent.
    static func routingPrompt(question: String, agents: [Agent]) -> String {
        let menu = agents.map { agent in
            "- \(agent.name): \(about(agent))"
        }.joined(separator: "\n")
        return """
        Pick the single best specialist to answer the user's message.

        Specialists:
        \(menu)

        User message: "\(ChatGenerationService.retrievalQuery(from: question, limit: 400))"

        Reply with EXACTLY one specialist name from the list, nothing else.
        """
    }

    /// The tagline and how the instructions begin. By taglines alone, "why
    /// does my loop skip every second element" went to the Researcher.
    private static func about(_ agent: Agent) -> String {
        let instructions = agent.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let sentence = instructions.prefix { !".!?\n".contains($0) }.prefix(100)
        return [agent.tagline.trimmingCharacters(in: CharacterSet(charactersIn: " .")), String(sentence)]
            .filter { !$0.isEmpty }.joined(separator: ". ")
    }

    /// Maps the model's (possibly chatty) reply back to an agent.
    ///
    /// Tries an exact match first; otherwise finds agent names mentioned in
    /// the reply and picks the one that appears *last* — reasoning models
    /// often think out loud about several candidates before naming their
    /// final choice at the end.
    static func match(reply: String, agents: [Agent]) -> Agent? {
        // Only the answer counts: a reasoning model's thinking weighs up
        // several agents by name before it picks one.
        let cleaned = reply.strippingThinkBlocks.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleaned.isEmpty else { return nil }

        if let exact = agents.first(where: { $0.name.lowercased() == cleaned }) {
            return exact
        }

        // By where the name ends, the longer of two that end together: in
        // "The Copywriter." both "Copywriter" and "Writer" are found, and
        // "Writer", starting later, used to win.
        var best: (agent: Agent, end: String.Index, isWord: Bool)?
        for agent in agents {
            let name = agent.name.lowercased()
            guard !name.isEmpty, let range = cleaned.range(of: name, options: .backwards) else { continue }
            let isWord = !(range.lowerBound > cleaned.startIndex && cleaned[cleaned.index(before: range.lowerBound)].isLetter)
                && !(range.upperBound < cleaned.endIndex && cleaned[range.upperBound].isLetter)
            guard let current = best else {
                best = (agent, range.upperBound, isWord)
                continue
            }
            // A name on its own over one found inside another word.
            if isWord != current.isWord {
                if isWord { best = (agent, range.upperBound, isWord) }
            } else if range.upperBound > current.end
                || (range.upperBound == current.end && name.count > current.agent.name.count) {
                best = (agent, range.upperBound, isWord)
            }
        }
        return best?.agent
    }
}

/// Runs chat generations in the background, keyed by conversation ID.
///
/// ChatView used to own the streaming state, which meant switching
/// conversations (or closing the view) killed an in-flight answer. Moving
/// the pipeline here lets any number of conversations generate in parallel:
/// the view just renders `live[conversation.id]`, and finished answers are
/// appended to the conversation in `DataStore` whether or not it's on screen.
@Observable
@MainActor
final class ChatGenerationService {
    /// Streaming state for one conversation's in-flight generation.
    struct LiveGeneration {
        var isStreaming = true
        /// When it was asked, for how long the first word has taken.
        let started = Date()
        /// Attribution for the streaming bubble (set when an agent answers).
        var agentName: String?
        var agentEmoji: String?
        /// What the answer already comes with — its sources, model and the
        /// tools it has run — for when it's stopped or fails part-way. Tools
        /// run real programs, and stopping used to erase the record of them.
        var details = AnswerDetails()
        /// The server asked and what it was asked with; nil while the
        /// question is still being put together.
        var asked: Asked?
        /// Which part of a long text is being read, of how many.
        var reading: ReadingPlace?
        /// Which section of a report is being written; 0 while it's planned.
        var writing: WritingPlace?
    }

    struct WritingPlace: Equatable {
        var section: Int
        var count: Int
        var title = ""
    }

    struct ReadingPlace: Equatable {
        var part: Int
        var count: Int
    }

    struct Asked {
        let service: any AIServiceProtocol
        let model: String?
        let contextLength: Int?
    }

    /// Returns true once the model writing the chat's answer is in memory,
    /// false when that can't be told.
    func waitUntilLoaded(_ conversationID: UUID) async -> Bool {
        guard let asked = live[conversationID]?.asked else { return false }
        return await asked.service.waitUntilLoaded(model: asked.model, contextLength: asked.contextLength)
    }

    /// In-flight generations by conversation ID. Empty entry = nothing running.
    private(set) var live: [UUID: LiveGeneration] = [:]
    /// The text of each answer coming in, kept apart from `live` so that a
    /// new word redraws only what shows the text. The sidebar and tab strip,
    /// which only ask whether a chat is answering, were drawn again with
    /// every word of every answer.
    private(set) var liveText: [UUID: String] = [:]
    /// What feeds `liveText`, a batch at a time.
    @ObservationIgnored private var pacers: [UUID: TextPacer] = [:]

    /// Conversations whose generation finished while the user was elsewhere.
    /// The sidebar shows these with an unread dot; ChatView clears its own
    /// entry whenever it's visible. Kept across launches, so an automation's
    /// answer still shows as new after LocalMind restarts.
    private(set) var unseenFinished: Set<UUID> = [] {
        didSet {
            guard unseenFinished != oldValue else { return }
            dataStore.defaults.set(unseenFinished.map(\.uuidString).sorted(), forKey: Self.unseenKey)
        }
    }
    nonisolated static let unseenKey = "unseenConversationIDs"

    private var tasks: [UUID: Task<Void, Never>] = [:]
    /// Which run owns each conversation's entry in `tasks`. A stopped run is
    /// still unwinding when a new one starts (stop, then regenerate), and
    /// used to clear the new run's handle on its way out, which left the new
    /// run impossible to stop.
    private var runIDs: [UUID: UUID] = [:]
    /// Earlier answers to carry into the next generation as per-turn variants
    /// (set when the user re-rolls the latest answer).
    private var pendingVariants: [UUID: [AnswerVersion]] = [:]
    /// Which of them was showing, for a new try that's stopped at once.
    private var shownVariants: [UUID: Int] = [:]
    /// Chats answering anew what was bookmarked. The bookmark went with the
    /// old answer, though that's still there as an earlier version.
    private var bookmarkedConversations: Set<UUID> = []
    @ObservationIgnored private var partNotes: [UUID: PartNotes] = [:]
    /// Conversations with a rolling-summary refresh in flight.
    private var summaryTasks: Set<UUID> = []

    /// Told when an answer lands, for the Dock badge and notification while
    /// LocalMind is in the background.
    @ObservationIgnored var onAnswerFinished: ((_ conversation: Conversation, _ answer: String) -> Void)?
    /// Chats whose answer goes to whoever asked (a shortcut, the quick
    /// panel): nothing to announce.
    @ObservationIgnored private var quietConversations: Set<UUID> = []
    /// Chats whose answer now is one of a talk in Voice Mode.
    @ObservationIgnored private var spokenConversations: Set<UUID> = []

    private let dataStore: DataStore
    private let aiManager: AIServiceManager

    init(dataStore: DataStore, aiManager: AIServiceManager) {
        self.dataStore = dataStore
        self.aiManager = aiManager
        // Only chats that still exist; a stale ID would never be cleared.
        let stored = (dataStore.defaults.array(forKey: Self.unseenKey) as? [String] ?? [])
            .compactMap(UUID.init(uuidString:))
        let live = Set(dataStore.conversations.map(\.id))
        unseenFinished = Set(stored.filter(live.contains))
        // What was still to be sent goes back in the message box.
        if let data = dataStore.defaults.data(forKey: Self.unsentKey),
           let unsent = try? JSONDecoder().decode([UUID: ChatMessage].self, from: data) {
            returned = unsent.filter { live.contains($0.key) }
        }
        dataStore.onConversationsDeleted = { [weak self] ids in
            for id in ids { self?.discard(conversationID: id) }
            AttachmentReadings.forget(ids)
        }
        NotificationCenter.default.addObserver(forName: .profileSignedOut, object: nil, queue: .main) { [weak self] note in
            guard let profile = note.object as? UUID else { return }
            MainActor.assumeIsolated { self?.stopAll(ownedBy: profile) }
        }
    }

    /// Stops the answers being written in a profile's chats, keeping what
    /// they had written as the Stop button does. Called when the profile
    /// signs out.
    func stopAll(ownedBy profile: UUID) {
        let owned = Set(dataStore.conversations.filter { $0.profileID == profile }.map(\.id))
        for id in Array(live.keys) where owned.contains(id) && live[id]?.isStreaming == true {
            stop(conversationID: id)
        }
    }

    /// Ends whatever is running for a conversation that has been deleted,
    /// keeping nothing. Its answer used to be saved when it finished, which
    /// brought the deleted chat back.
    func discard(conversationID: UUID) {
        AnswerNotifier.shared.withdraw(conversationID: conversationID)
        tasks[conversationID]?.cancel()
        tasks[conversationID] = nil
        runIDs[conversationID] = nil
        endLive(conversationID)
        pendingVariants[conversationID] = nil
        waiting[conversationID] = nil
        returned[conversationID] = nil
        unseenFinished.remove(conversationID)
    }

    // MARK: - View-facing State

    private func endLive(_ conversationID: UUID) {
        live[conversationID] = nil
        liveText[conversationID] = nil
        pacers.removeValue(forKey: conversationID)?.discard()
    }

    func isStreaming(_ conversationID: UUID) -> Bool {
        live[conversationID]?.isStreaming ?? false
    }

    func streamingText(_ conversationID: UUID) -> String {
        liveText[conversationID] ?? ""
    }

    func liveAttribution(_ conversationID: UUID) -> (name: String?, emoji: String?) {
        let state = live[conversationID]
        return (state?.agentName, state?.agentEmoji)
    }

    func hasUnseenReply(_ conversationID: UUID) -> Bool {
        unseenFinished.contains(conversationID)
    }

    func markSeen(_ conversationID: UUID) {
        if unseenFinished.remove(conversationID) != nil {
            AnswerNotifier.shared.withdraw(conversationID: conversationID)
        }
    }

    /// Clears the unread dot on whichever of these chats have one.
    func markAllSeen(_ conversationIDs: Set<UUID>) {
        let seen = unseenFinished.intersection(conversationIDs)
        guard !seen.isEmpty else { return }
        unseenFinished.subtract(seen)
        for id in seen { AnswerNotifier.shared.withdraw(conversationID: id) }
    }

    /// How many conversations are generating right now.
    var activeGenerationCount: Int {
        live.values.filter(\.isStreaming).count
    }

    /// When each model was last asked to get ready.
    private var warmedUp: [String: Date] = [:]

    /// Has the model that will answer `conversation` loaded while the question
    /// is being typed. A model that isn't in memory takes from a few seconds
    /// to a minute to load, all of it spent waiting after pressing Return.
    func warmUp(for conversation: Conversation, at now: Date = Date(), memoryIsShort: Bool? = nil) {
        // Loading one model can push out another that's in the middle of an
        // answer, and with memory short, neither has room.
        guard activeGenerationCount == 0 else { return }
        guard !(memoryIsShort ?? MemoryPressureMonitor.shared.isUnderPressure) else {
            readAhead(conversation, onlyIfLoaded: true, at: now)
            return
        }
        // Who answers is decided by the question where that's automatic.
        let agent = conversation.autoRouteAgent ? nil : assignedAgent(for: conversation)
        let chosen = conversation.modelOverride.flatMap { aiManager.allAvailableModelIDs.contains($0) ? $0 : nil }
        let backend = chosen == nil ? agent?.backend : nil
        let answering = backend ?? aiManager.currentBackend
        let key = "\(answering.rawValue) \(chosen ?? agent?.modelID ?? aiManager.defaultModelLabel(for: answering) ?? "")"
        defer { readAhead(conversation, onlyIfLoaded: false, at: now) }
        if let last = warmedUp[key], now.timeIntervalSince(last) < 120 { return }
        warmedUp[key] = now
        let contextLength = aiManager.aiParameters.contextLength
        gettingReady = Task {
            guard let service = await aiManager.service(matching: backend) else { return }
            await service.warmUp(model: chosen ?? aiManager.model(for: agent, on: service), contextLength: contextLength)
        }
    }

    @ObservationIgnored private var gettingReady: Task<Void, Never>?
    /// What's being read ahead of its next question.
    @ObservationIgnored private var readingAhead: (what: String, task: Task<Void, Never>)?
    /// What was read ahead last, and when.
    @ObservationIgnored private var lastRead: (what: String, at: Date)?
    /// Shorter ones are read in the time it takes to send them.
    nonisolated static let worthReadingAhead = 500

    /// Has the model read the chat so far while the question is typed. A
    /// server keeps what it has read, and goes on from there: on a Mac a long
    /// chat, or a few tool servers' descriptions, took twenty seconds before
    /// the first word, every second of it after pressing Return.
    var isReadingAhead: Bool { readingAhead != nil }

    private func readAhead(_ conversation: Conversation, onlyIfLoaded: Bool, at now: Date) {
        let what = Self.whatIsRead(before: nil, in: conversation)
        guard !conversation.autoRouteAgent, readingAhead?.what != what else { return }
        if let lastRead, lastRead.what == what, now.timeIntervalSince(lastRead.at) < 600 { return }
        // Another chat's isn't needed any more.
        readingAhead?.task.cancel()
        lastRead = (what, now)
        let loading = gettingReady
        let task = Task {
            if !onlyIfLoaded { await loading?.value }
            let isRead = Task.isCancelled ? false : await read(conversation, onlyIfLoaded: onlyIfLoaded)
            guard !Task.isCancelled else { return }
            readingAhead = nil
            if !isRead, lastRead?.what == what { lastRead = nil }
        }
        readingAhead = (what, task)
    }

    /// Stands for all a server reads before the question. New chats have an
    /// id of their own with every key pressed in the quick panel, and all
    /// begin the same.
    nonisolated static func whatIsRead(before question: Int?, in conversation: Conversation) -> String {
        let count = question ?? conversation.messages.count
        let chat = count == 0 ? "new" : "\(conversation.id) \(count)"
        return [
            chat, conversation.modelOverride ?? "", conversation.agentID?.uuidString ?? "", conversation.projectID?.uuidString ?? "",
            conversation.customToolID ?? "", conversation.systemPromptOverride ?? "",
        ].joined(separator: "\n")
    }

    /// False when it failed.
    private func read(_ conversation: Conversation, onlyIfLoaded: Bool) async -> Bool {
        let agent = assignedAgent(for: conversation)
        let chosen = conversation.modelOverride.flatMap { aiManager.allAvailableModelIDs.contains($0) ? $0 : nil }
        guard let service = await aiManager.service(matching: chosen == nil ? agent?.backend : nil) else { return true }
        let model = chosen ?? aiManager.model(for: agent, on: service)
        guard await service.canReadAhead(model: model) else { return true }
        let serverWindow = await aiManager.loadedWindow(of: model, on: service)
        if onlyIfLoaded, serverWindow == nil { return false }
        let tools = aiManager.tools(for: agent)
        var toolTokens = 0
        if let tools, service.backend != .openAICompatible || serverWindow != nil, await service.offersTools(to: model) {
            toolTokens = ToolResultFitting.cost(of: ToolChoice(
                tools, window: AIServiceManager.windowForTools(on: service.backend, parameters: aiManager.aiParameters, serverWindow: serverWindow)
            ).offered)
        }
        // The question isn't known yet. One that needs nothing looked up
        // stands in for it, so that all before it is sent as it will be.
        var conversation = conversation
        conversation.messages.append(ChatMessage(role: .user, content: "Hi"))
        guard var request = await prepare(
            conversation, agent: agent, backend: service.backend, toolTokens: toolTokens, serverWindow: serverWindow
        ), !Task.isCancelled else { return false }
        if service.backend == aiManager.currentBackend, aiManager.isKnownNotToSeePictures(model) {
            request.messages = Self.withoutEarlierPictures(request.messages)
        }
        request.messages = Self.takingTurns(request.messages)
        let length = toolTokens + TokenEstimator.estimate(request.systemPrompt)
            + request.messages.reduce(0) { $0 + TokenEstimator.estimate($1.content) }
        guard length >= Self.worthReadingAhead else { return true }
        request.parameters.maxTokens = 1
        aiManager.beginRequest()
        defer { aiManager.endRequest() }
        let systemPrompt = await AIServiceManager.systemPrompt(request.systemPrompt, offering: tools, by: service, model: model)
        // What it answers is of no use, and a tool it asks for isn't run.
        do {
            for try await _ in service.streamChat(
                messages: request.messages, systemPrompt: systemPrompt, modelOverride: model, parameters: request.parameters,
                tools: tools.map {
                    ToolChoice($0, window: AIServiceManager.windowForTools(
                        on: service.backend, parameters: request.parameters, serverWindow: serverWindow
                    ), first: ToolChoice.used(in: request.messages)).offered
                }
            ) {}
            return true
        } catch {
            return false
        }
    }

    /// Before a question is sent: if its chat is still being read, that's
    /// waited for, since a server throws away what was read of a request
    /// that's broken off. Another chat's is stopped, to be out of the way.
    private func finishReadingAhead(of what: String) async {
        guard let reading = readingAhead else { return }
        readingAhead = nil
        if reading.what != what { reading.task.cancel() }
        await withTaskCancellationHandler { await reading.task.value } onCancel: { reading.task.cancel() }
    }

    /// Whether a detected backend can serve a generation right now. Lets
    /// callers that fire autonomously (scheduled runs) hold off instead of
    /// burning their attempt on a guaranteed "no backend" failure.
    var hasAvailableBackend: Bool {
        aiManager.currentService != nil
    }

    /// Stops every in-flight generation, keeping partial answers.
    func stopAll() {
        for id in Array(live.keys) where live[id]?.isStreaming == true {
            stop(conversationID: id)
        }
    }

    // MARK: - Control

    /// Starts generating the next assistant turn for a conversation. The
    /// conversation (including the just-appended user message) must already
    /// be saved in the data store.
    ///
    /// - Parameter assistant: stands in for the default assistant's
    ///   instructions, for this answer only. A chat with an agent, a tool or
    ///   instructions of its own keeps those.
    /// - Parameter quietly: whoever asked shows or takes the answer itself,
    ///   so there's no notification and no unread dot.
    /// - Parameter aloud: the answer is one of a talk in Voice Mode.
    /// - Parameter wish: what should be different from the answer before.
    /// - Parameter isBookmarked: the answer it takes the place of was.
    /// - Parameter shownVariant: which of `carryVariants` was showing.
    /// - Parameter pipeline: answers instead, with a message for each step.
    func start(
        conversationID: UUID,
        oneShotModel: String? = nil,
        carryVariants: [AnswerVersion]? = nil,
        showing shownVariant: Int? = nil,
        assistant: String? = nil,
        quietly: Bool = false,
        aloud: Bool = false,
        wish: AnswerWish? = nil,
        isBookmarked: Bool = false,
        pipeline: AgentPipeline? = nil
    ) {
        guard !isStreaming(conversationID) else { return }
        if isBookmarked {
            bookmarkedConversations.insert(conversationID)
        } else {
            bookmarkedConversations.remove(conversationID)
        }
        if aloud {
            spokenConversations.insert(conversationID)
        } else {
            spokenConversations.remove(conversationID)
        }
        if quietly {
            quietConversations.insert(conversationID)
        } else {
            quietConversations.remove(conversationID)
        }
        // Before the answer can land in the background, so its notice isn't
        // dropped while the permission prompt waits for a reply.
        if !quietly, UserDefaults.standard.object(forKey: AnswerNotifier.enabledKey) as? Bool ?? true {
            NotificationPermission.ask()
        }
        if let carryVariants {
            pendingVariants[conversationID] = carryVariants
        }
        shownVariants[conversationID] = shownVariant
        live[conversationID] = LiveGeneration()
        liveText[conversationID] = ""
        pacers.removeValue(forKey: conversationID)?.discard()
        pacers[conversationID] = TextPacer { [weak self] text in
            self?.liveText[conversationID]? += text
        }
        let runID = UUID()
        runIDs[conversationID] = runID
        tasks[conversationID] = Task {
            await CodeRunner.$files.withValue(tablesForCode(in: conversationID)) {
                if let pipeline {
                    await run(pipeline, in: conversationID)
                } else {
                    await run(conversationID: conversationID, oneShotModel: oneShotModel ?? wish?.model, assistant: assistant, wish: wish)
                }
            }
            guard runIDs[conversationID] == runID else { return }
            if waiting[conversationID] != nil {
                // The answer is seen, and read aloud to its end, before the
                // next question comes under it.
                try? await Task.sleep(for: .milliseconds(300))
                guard runIDs[conversationID] == runID else { return }
            }
            tasks[conversationID] = nil
            runIDs[conversationID] = nil
            sendWaiting(in: conversationID)
        }
    }

    // MARK: - Messages sent while an answer is being written

    /// The message that goes once the answer being written is done, by chat.
    private(set) var waiting: [UUID: ChatMessage] = [:] { didSet { saveUnsent() } }
    /// Those whose answer was stopped or failed first, to go back in the
    /// message box.
    private(set) var returned: [UUID: ChatMessage] = [:] { didSet { saveUnsent() } }

    private static let unsentKey = "unsentMessages"

    /// Both kinds are on disk as soon as they change. They were kept only on
    /// quitting, by the chat on screen: one queued in another window, in the
    /// bubble with the main window closed, or before a crash was lost.
    private func saveUnsent() {
        let kept = returned.merging(waiting, uniquingKeysWith: { Self.joined($0, $1) }).filter { id, _ in
            dataStore.conversations.contains { $0.id == id && !$0.isTemporary }
        }
        if kept.isEmpty {
            if dataStore.defaults.object(forKey: Self.unsentKey) != nil {
                dataStore.defaults.removeObject(forKey: Self.unsentKey)
            }
        } else {
            dataStore.defaults.set(try? JSONEncoder().encode(kept), forKey: Self.unsentKey)
        }
    }

    /// Keeps `message` to be sent after the current answer. A second one
    /// joins the first: they are answered together.
    func sendNext(_ message: ChatMessage, in conversationID: UUID) {
        waiting[conversationID] = waiting[conversationID].map { Self.joined($0, message) } ?? message
    }

    func takeWaiting(in conversationID: UUID) -> ChatMessage? { waiting.removeValue(forKey: conversationID) }
    func takeReturned(in conversationID: UUID) -> ChatMessage? { returned.removeValue(forKey: conversationID) }

    /// Both messages as one: files first, then what was typed, in order.
    nonisolated static func joined(_ first: ChatMessage, _ second: ChatMessage) -> ChatMessage {
        let parts = [first, second].map { ComposerAttachment.split($0.content) }
        let typed = parts.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        var both = ChatMessage(role: .user, content: ComposerAttachment.message(
            text: typed.joined(separator: "\n\n"), attachments: parts.flatMap(\.attachments)
        ))
        both.wholeReading = first.wholeReading ?? second.wholeReading
        both.images = Array((first.images + second.images).prefix(ChatMessage.maximumImages))
        return both
    }

    private func returnWaiting(in conversationID: UUID) {
        if let message = waiting.removeValue(forKey: conversationID) { returned[conversationID] = message }
    }

    private func sendWaiting(in conversationID: UUID) {
        guard waiting[conversationID] != nil else { return }
        guard var conversation = dataStore.conversations.first(where: { $0.id == conversationID }) else {
            waiting[conversationID] = nil
            return
        }
        // It would most likely fail the same way.
        guard conversation.messages.last?.isFailureNotice != true, let message = takeWaiting(in: conversationID) else {
            returnWaiting(in: conversationID)
            return
        }
        conversation.messages.append(message)
        conversation.updatedAt = Date()
        dataStore.saveConversation(conversation)
        start(conversationID: conversationID)
    }

    /// Returns once the conversation has nothing left to answer, or at once
    /// when nothing is running.
    func waitUntilFinished(_ conversationID: UUID) async {
        while let task = tasks[conversationID] { await task.value }
    }

    /// Cancels a conversation's in-flight generation, keeping any partial
    /// text as a "[Generation stopped]" message.
    func stop(conversationID: UUID) {
        tasks[conversationID]?.cancel()
        tasks[conversationID] = nil
        runIDs[conversationID] = nil
        pacers[conversationID]?.flush()

        if let state = live[conversationID],
           case let split = (liveText[conversationID] ?? "").separatingThinkBlocks, !split.answer.isEmpty,
           var conversation = dataStore.conversations.first(where: { $0.id == conversationID }) {
            // Without the "🔧 name" lines, as a finished answer is saved: the
            // model read them back as its own words and wrote more like them
            // instead of calling the tool.
            var partial = ChatMessage(role: .assistant, content: Self.withoutToolMarkers(split.answer) + ChatMessage.stoppedMarker)
            partial.details = state.details
            partial.reasoning = split.reasoning
            partial.agentName = state.agentName
            partial.agentEmoji = state.agentEmoji
            partial.addEarlierVersions(pendingVariants[conversationID] ?? [])
            if bookmarkedConversations.contains(conversationID) { partial.isBookmarked = true }
            conversation.messages.append(partial)
            conversation.updatedAt = Date()
            dataStore.saveConversation(conversation)
        } else if var restored = ChatMessage.answer(from: pendingVariants[conversationID] ?? []),
                  var conversation = dataStore.conversations.first(where: { $0.id == conversationID }) {
            // A re-roll stopped before it wrote anything. The answers it was
            // re-rolling were taken off the conversation when it started, so
            // without this they were simply gone.
            if let shown = shownVariants[conversationID], restored.variants?.indices.contains(shown) == true {
                restored.showVersion(at: shown)
            }
            if bookmarkedConversations.contains(conversationID) { restored.isBookmarked = true }
            conversation.messages.append(restored)
            conversation.updatedAt = Date()
            dataStore.saveConversation(conversation)
        }
        pendingVariants[conversationID] = nil
        endLive(conversationID)
        returnWaiting(in: conversationID)
    }

    // MARK: - Naming

    /// Chats named since launch, so one whose name didn't come out isn't
    /// asked about with every message.
    private var named: Set<UUID> = []

    /// Gives a new chat its icon and title once its answer is in. Asked for
    /// first, they came ahead of the answer on servers that run one request
    /// at a time (Ollama's default), which then waited for them.
    func nameWhenAnswered(_ conversationID: UUID) {
        Task {
            await waitUntilFinished(conversationID)
            await name(conversationID)
        }
    }

    func name(_ conversationID: UUID) async {
        guard !named.contains(conversationID),
              let conversation = dataStore.conversations.first(where: { $0.id == conversationID }),
              let question = conversation.messages.first(where: { $0.role == .user })?.content,
              // A server that just failed to answer won't name it either; the
              // next answer will.
              conversation.messages.last?.role == .assistant, conversation.messages.last?.isFailureNotice == false,
              let service = aiManager.currentService else { return }
        // A name the user gave the chat (renamed before or while it was
        // answered) stays; only the stand-in title is replaced.
        let titleAtStart = conversation.title
        let needsTitle = Conversation.isStandInTitle(titleAtStart, firstMessage: question)
        guard needsTitle || conversation.emoji == nil else { return }
        named.insert(conversationID)

        aiManager.beginRequest()
        defer { aiManager.endRequest() }
        // The question, then the start of any attached file: a message opens
        // with its files, and the title is about the question.
        func ask(temperature: Double) async -> ConversationName? {
            let reply = try? await service.generateOnce(
                prompt: ConversationName.prompt(for: Self.retrievalQuery(from: question, limit: 300)),
                systemPrompt: ConversationName.instructions,
                modelOverride: aiManager.housekeepingModel(for: conversation),
                parameters: aiManager.parameters(temperature: temperature),
                tools: nil
            )
            return reply.map(ConversationName.init)
        }
        guard var name = await ask(temperature: 0.3) else {
            named.remove(conversationID)
            return
        }
        // "Яденia с тиквички": a slip that's seldom made twice.
        if let title = name.title, StrayWords.mixesLetters(title) {
            let again = await ask(temperature: 0)?.title
            name.title = again.flatMap { StrayWords.mixesLetters($0) ? nil : $0 }
        }
        // The name arrives seconds after it was asked for: with the chat
        // deleted meanwhile, saving it put an empty one in the sidebar.
        guard var stored = dataStore.conversations.first(where: { $0.id == conversationID }) else { return }
        if stored.emoji == nil { stored.emoji = name.emoji ?? stored.toolType.emoji }
        if needsTitle, stored.title == titleAtStart {
            stored.title = name.title ?? Conversation.provisionalTitle(from: question) ?? titleAtStart
        }
        dataStore.saveConversation(stored)
    }

    // MARK: - Automation

    enum AutomationError: Error, LocalizedError {
        case noBackend
        case timedOut
        case empty
        /// The generation failed; carries the reason the chat would have shown.
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .noBackend: return "No AI backend is connected. Start Ollama or another local server and try again."
            case .timedOut: return "The model took too long to answer."
            case .empty: return "The model didn't return an answer."
            case .failed(let reason): return reason
            }
        }

        /// The failure in a chat notice ("⚠️ reason\n\n💡 tip"), as an error.
        /// Every failure used to be reported as "no backend", which sent
        /// people looking at the wrong thing when the model itself had failed.
        static func from(notice: String) -> AutomationError {
            var reason = notice
            if let tip = reason.range(of: "\n\n💡") {
                reason = String(reason[..<tip.lowerBound])
            }
            if reason.hasPrefix("⚠️") {
                reason = String(reason.dropFirst("⚠️".count))
            }
            reason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
            return reason.isEmpty ? .empty : .failed(reason)
        }
    }

    /// Runs one prompt to completion and returns the answer text, for callers
    /// with no UI to stream into (App Intents, Shortcuts).
    ///
    /// This deliberately goes through the normal `start` pipeline rather than
    /// calling the service directly, so an automated ask gets the same
    /// treatment as a typed one: the agent's persona, project and personal
    /// context, knowledge-base retrieval, cross-chat memory, and tool calls.
    /// A one-shot `generateOnce` would quietly skip all of it.
    ///
    /// - Parameter keepInHistory: when false the conversation is removed once
    ///   the answer is read, so a Shortcut that runs on a loop doesn't fill the
    ///   sidebar.
    /// - Parameter attachments: files' text, and `images`, that go with it.
    /// - Parameter existingID: a chat to ask in, instead of a new one.
    /// - Parameter projectID: where a new one is made.
    /// - Parameter toolID: the custom tool a new one is made with.
    /// - Parameter pipeline: answers instead of an agent; what its last step
    ///   wrote is the answer.
    /// - Parameter timeout: how long nothing may arrive. Counted from the
    ///   start, it cut off long answers of slow models while they were being
    ///   written, and the shortcut got none of it.
    func generateForAutomation(
        prompt: String,
        attachments: [ComposerAttachment] = [],
        images: [Data] = [],
        agentName: String? = nil,
        keepInHistory: Bool = true,
        continuing existingID: UUID? = nil,
        projectID: UUID? = nil,
        toolID: String? = nil,
        pipeline: AgentPipeline? = nil,
        timeout: TimeInterval = 300
    ) async throws -> String {
        // A Shortcut that launches LocalMind cold runs before backend
        // detection has finished — the first probe is still in flight, or
        // hasn't started (the window that kicks it off may never open). Give
        // detection one real chance before reporting there's no backend.
        if !hasAvailableBackend {
            await aiManager.detectAndConnect()
        }
        guard hasAvailableBackend else { throw AutomationError.noBackend }

        var question = ChatMessage(role: .user, content: ComposerAttachment.message(text: prompt, attachments: attachments))
        question.images = images

        // Asked in a chat already there: the answer builds on what was said
        // there, as the chat's agent, and the chat is kept whatever
        // `keepInHistory` says.
        if let existingID {
            guard var existing = dataStore.conversations.first(where: { $0.id == existingID }) else {
                throw AutomationError.failed("That chat isn't in LocalMind any more.")
            }
            guard !isStreaming(existingID) else {
                throw AutomationError.failed("That chat is still answering. Try again when it's done.")
            }
            existing.messages.append(question)
            existing.updatedAt = Date()
            dataStore.saveConversation(existing)
            return try await awaitAutomationAnswer(in: existingID, to: question.id, with: pipeline, removeAfter: false, timeout: timeout)
        }

        var conversation = Conversation(
            title: Conversation.provisionalTitle(from: prompt) ?? "New Conversation",
            messages: [question],
            customToolID: toolID,
            projectID: projectID
        )
        let requestedAgent = agentName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !requestedAgent.isEmpty {
            // A misspelt agent used to be ignored, so the shortcut quietly
            // answered as the default assistant.
            guard let agent = dataStore.agents.first(where: { $0.name.caseInsensitiveCompare(requestedAgent) == .orderedSame }) else {
                throw AutomationError.failed("There's no agent named “\(requestedAgent)”. Check the name in LocalMind → Settings → Agents.")
            }
            conversation.agentID = agent.id
            conversation.emoji = agent.emoji
        }
        dataStore.saveConversation(conversation)
        return try await awaitAutomationAnswer(in: conversation.id, to: question.id, with: pipeline,
                                               removeAfter: !keepInHistory, timeout: timeout)
    }

    /// Runs the chat's answer to `questionID` and waits for it. With
    /// `removeAfter`, the chat goes once it's done.
    private func awaitAutomationAnswer(
        in id: UUID, to questionID: UUID, with pipeline: AgentPipeline?, removeAfter: Bool, timeout: TimeInterval
    ) async throws -> String {
        let keepInHistory = !removeAfter
        start(conversationID: id, quietly: true, pipeline: pipeline)

        var deadline = Date().addingTimeInterval(timeout)
        var written = 0
        while isStreaming(id) {
            let length = streamingText(id).utf8.count
            if length != written {
                written = length
                deadline = Date().addingTimeInterval(timeout)
            }
            // The shortcut was stopped. Task.sleep returns at once in a
            // cancelled task, so without this the loop spun flat out until
            // the answer finished or the timeout passed.
            if Task.isCancelled {
                stop(conversationID: id)
                if !keepInHistory { removeAutomationConversation(id) }
                throw CancellationError()
            }
            if Date() >= deadline {
                stop(conversationID: id)
                if !keepInHistory { removeAutomationConversation(id) }
                throw AutomationError.timedOut
            }
            try? await Task.sleep(for: .milliseconds(120))
        }

        // The answer to this question: in a chat with history, an earlier
        // answer mustn't stand in for one that never came.
        let messages = dataStore.conversations.first { $0.id == id }?.messages ?? []
        let asked = messages.firstIndex { $0.id == questionID } ?? messages.endIndex
        // Nor may the answer to a message that was waiting behind this one.
        let reply = messages[asked...].dropFirst().prefix { $0.role != .user }.last { $0.role == .assistant }
        // Stopped in the app, what it had written, without the note.
        let answer = reply?.forModel.content ?? ""

        // The pipeline reports failures as an assistant message rather than by
        // throwing, so an automation caller has to be told it actually failed
        // instead of receiving "⚠️ …" as if it were an answer. An answer of
        // the model's own that opens with ⚠️ is still an answer.
        if reply?.isFailureNotice == true {
            if !keepInHistory { removeAutomationConversation(id) }
            throw AutomationError.from(notice: answer)
        }

        if !keepInHistory { removeAutomationConversation(id) }
        markSeen(id)

        guard !answer.isEmpty else { throw AutomationError.empty }
        return answer
    }

    private func removeAutomationConversation(_ id: UUID) {
        guard let conversation = dataStore.conversations.first(where: { $0.id == id }) else { return }
        dataStore.deleteConversation(conversation)
    }

    // MARK: - Prompt Resolution

    /// What Settings → Chat → Global Chat Rules says until it's changed.
    nonisolated static let standardRules = "You are LocalMind, a helpful, concise AI assistant. Provide clear, actionable responses. Use markdown formatting when appropriate."

    /// Builds the effective system prompt for a conversation: global default
    /// (or custom-tool prompt), replaced by the agent's instructions, replaced
    /// by the per-conversation override — with the active profile's Personal
    /// Context and today's date prepended and the owning project's context appended. Shared
    /// with the compare view so alternatives are produced under identical
    /// conditions.
    func resolvedSystemPrompt(for conversation: Conversation, agent: Agent?, assistant: String? = nil) -> String {
        var systemPrompt = UserDefaults.standard.string(forKey: "defaultSystemPrompt") ?? ""
        if systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { systemPrompt = Self.standardRules }
        if let assistant { systemPrompt = assistant }

        if let customToolID = conversation.customToolID,
           let customTool = dataStore.customTools.first(where: { $0.id == customToolID }) {
            systemPrompt = customTool.systemPrompt
        }

        if let agent, !agent.systemPrompt.isEmpty {
            systemPrompt = agent.systemPrompt
        }

        if let override = conversation.systemPromptOverride, !override.isEmpty {
            systemPrompt = override
        }

        // Project context composes (appends) rather than replaces — the
        // persona stays whoever is answering; the project supplies standing
        // background every chat inside should know.
        if let project = dataStore.project(withID: conversation.projectID),
           let projectPrompt = project.systemPrompt, !projectPrompt.isEmpty {
            systemPrompt += "\n\nProject context (\(project.name)):\n\(projectPrompt)"
        }

        return ProfileStore.currentBackground() + "\n\n---\n\n" + systemPrompt
    }

    /// The agent that will answer the next turn of this conversation —
    /// the conversation's own, falling back to its project's default.
    func assignedAgent(for conversation: Conversation) -> Agent? {
        if let own = dataStore.agent(withID: conversation.agentID) {
            return own
        }
        return dataStore.agent(withID: dataStore.project(withID: conversation.projectID)?.agentID)
    }

    // MARK: - Generation Pipeline

    /// What a chat's next answer is asked with.
    struct PreparedRequest {
        var systemPrompt: String
        var messages: [ChatMessage]
        var parameters: AIParameters
        var sources: [MessageSource]
        /// What was worked out for the question.
        var figures: [String] = []
        /// Earlier messages that didn't fit the context window.
        var excludedCount: Int

        /// For a talk in Voice Mode. A model that thinks first left a long
        /// silence, and lists and tables were read out piece by piece.
        /// `asIs`: the chat has a setting of its own for thinking.
        mutating func answerAloud(thinkingAsIs asIs: Bool) {
            if !asIs { parameters.thinksFirst = false }
            systemPrompt += "\n\nThe user is talking with you by voice, and your answer is read aloud. "
                + "Answer as in a conversation, in a few short sentences, without lists, tables, headings or code unless asked for them."
        }
    }

    /// Puts together what the next answer in `conversation` is asked with:
    /// instructions, documents, memories, and the messages that fit. Shared
    /// with Compare Models, whose alternative used to be asked without the
    /// documents the original had read. nil when cancelled meanwhile.
    /// `toolTokens` is what the tools offered along with it take up, and
    /// `serverWindow` the context size the server loaded the model with, if
    /// it says. LM Studio's was taken to be the app's own setting: a model
    /// loaded with 32K got 4K of the chat, and one with less was overrun.
    func prepare(
        _ conversation: Conversation, agent: Agent?, backend: AIBackend, assistant: String? = nil, toolTokens: Int = 0,
        serverWindow: Int? = nil, translatingWith service: (any AIServiceProtocol)? = nil, model: String? = nil
    ) async -> PreparedRequest? {
        let original = conversation
        var conversation = conversation
        let isReadWhole = conversation.messages.last { $0.role == .user }?.wholeReading?.notes != nil
        // The notes stand in for the text, in this question and in those
        // before it.
        for index in conversation.messages.indices { conversation.messages[index] = withNotes(conversation.messages[index]) }
        let lastUserMessage = original.messages.last(where: { $0.role == .user })?.content ?? ""
        var systemPrompt = resolvedSystemPrompt(for: conversation, agent: agent, assistant: assistant)

        // Retrieval-augmented generation, enabled globally or by the agent.
        // Agents can narrow retrieval to their subscribed collections.
        var hits: [KnowledgeHit] = []
        // A project that subscribes to collections implies its chats want the
        // knowledge base even when the global toggle is off. Empty (a legacy
        // save of "restrict to nothing") doesn't count — retrieval would treat
        // it as unrestricted.
        let project = dataStore.project(withID: conversation.projectID)
        let isMadeForDocuments = (agent?.useKnowledgeBase ?? false) || project?.knowledgeCollections?.isEmpty == false
        let knowledgeEnabled = UserDefaults.standard.bool(forKey: "useKnowledgeBase") || isMadeForDocuments
        // Notes on the whole of it need no passages beside them.
        let searchQuery = isReadWhole ? "" : SmallTalk.isAll(of: lastUserMessage) ? "" : Self.retrievalQuery(from: lastUserMessage)
        if knowledgeEnabled, !searchQuery.isEmpty {
            let collections = agent?.knowledgeCollections ?? project?.knowledgeCollections
            let translated = await inDocumentsLanguage(searchQuery, asked: original, collections: collections, service: service, model: model)
            var inTheirs: [KnowledgeHit] = []
            if let translated {
                inTheirs = await KnowledgeBaseStore.shared.retrieve(
                    translated.question, topK: translated.isBesides ? 3 : 4, collections: collections,
                    onlyIfAbout: isMadeForDocuments ? nil : translated.question
                )
            }
            // Some are in the question's own language: both are looked
            // through, or a Bulgarian lease hid the English insurance.
            if inTheirs.isEmpty || translated?.isBesides == true {
                hits = await KnowledgeBaseStore.shared.retrieve(
                    searchQuery, context: Self.followUpQuery(in: conversation.messages), collections: collections,
                    onlyIfAbout: isMadeForDocuments ? nil : DocumentTalk.subject(of: lastUserMessage)
                )
            }
            hits = inTheirs + hits.filter { hit in !inTheirs.contains { $0.documentID == hit.documentID && $0.text == hit.text } }
            if !inTheirs.isEmpty { hits = Array(hits.prefix(6)) }
        }
        if Task.isCancelled { return nil }

        let earlier = Self.earlierQuestions(in: original)
        let (figures, plans, emails) = await figuresAndPlans(for: lastUserMessage, after: earlier, in: original, hits: hits)
        if Task.isCancelled { return nil }

        var recalled = ""
        // Cross-conversation memory: recall similar exchanges from other
        // chats (opt-in), so "as we discussed last week" actually works.
        if UserDefaults.standard.bool(forKey: "rememberPastChats"), !conversation.isTemporary, !searchQuery.isEmpty {
            let visible = Set(dataStore.conversationsForActiveProfile(includeArchived: true).map(\.id))
            let memories = await ChatMemoryStore.shared.recall(
                searchQuery,
                excluding: conversation.id,
                within: visible
            )
            if !memories.isEmpty {
                recalled = memories
                    .map { "- [\($0.title), \($0.date.formatted(date: .abbreviated, time: .omitted))] \($0.text)" }
                    .joined(separator: "\n")
            }
        }
        if Task.isCancelled { return nil }

        var effectiveParameters = aiManager.aiParameters
        if let temperature = conversation.temperatureOverride ?? agent?.temperature {
            effectiveParameters.temperature = temperature
        } else if effectiveParameters.temperature == AIParameters.default.temperature,
                  StrayWords.isInOtherLetters(ComposerAttachment.split(lastUserMessage).text) {
            // Nobody chose it.
            effectiveParameters.temperature = StrayWords.steadyTemperature
        }
        if let thinksFirst = conversation.thinksFirstOverride { effectiveParameters.thinksFirst = thinksFirst }
        if let thinksBriefly = conversation.thinksBrieflyOverride { effectiveParameters.thinksBriefly = thinksBriefly }
        if let serverWindow {
            effectiveParameters.contextLength = serverWindow
        } else if backend == .openAICompatible {
            effectiveParameters.contextLength = aiManager.windowOfAnUnknownServer
        }
        // Apple's on-device model reads what it reads whatever the setting
        // says; budgeting for more sent prompts it rejected outright.
        if backend == .appleFoundationModels {
            effectiveParameters.contextLength = min(
                effectiveParameters.contextLength ?? 4096, AppleIntelligence.contextWindow
            )
        }

        // Context selection: the user's message cap AND the model's token
        // budget both apply, so a handful of huge messages can't overflow the
        // context window (which used to silently truncate mid-prompt).
        let contextLimit = UserDefaults.standard.integer(forKey: "contextMessageLimit")
        let maxMessages = contextLimit > 0 ? contextLimit : Self.defaultMessageLimit
        let tokenBudget = max(
            512,
            (effectiveParameters.contextLength ?? 4096) - TokenEstimator.estimate(systemPrompt)
                - TokenEstimator.estimate(KnowledgeHit.question("", with: hits, memories: recalled)) - toolTokens - 1024
        )
        let selection = Self.startingAtAQuestion(Self.selectSteadyContext(
            messages: Self.shorteningFiles(
                in: conversation.messages, question: tokenBudget,
                earlier: max(512, (effectiveParameters.contextLength ?? 4096) - 1024) * 6 / 10
            ),
            summarized: conversation.summarizedMessageCount,
            maxMessages: maxMessages,
            tokenBudget: tokenBudget
        ))
        // Failure notices are for the user, not part of the conversation.
        var recentMessages = selection.included.filter { !$0.isFailureNotice }.map(\.forModel)
        if let question = recentMessages.lastIndex(where: { $0.role == .user }) {
            recentMessages[question].content = KnowledgeHit.question(
                recentMessages[question].content, with: hits, memories: recalled
            ) + (Arithmetic.note(for: lastUserMessage, after: earlier, tables: figures, plans: plans, emails: emails) ?? "")
        }

        // When older turns fell out of the window, stand in for them with the
        // rolling summary (refreshed in the background after each answer).
        if selection.excludedCount > 0,
           let summary = conversation.contextSummary,
           conversation.summarizedMessageCount > 0 {
            systemPrompt += """


            Earlier in this conversation (summary of older messages that no longer fit the context window):
            \(summary)
            """
        }
        return PreparedRequest(
            systemPrompt: systemPrompt,
            messages: recentMessages,
            parameters: effectiveParameters,
            sources: hits.map(\.source),
            figures: Arithmetic.figures(for: lastUserMessage, after: earlier, tables: figures),
            excludedCount: selection.excludedCount
        )
    }

    /// The question as the documents would put it that are in another
    /// language, and whether there are others; nil when none is.
    private func inDocumentsLanguage(
        _ query: String, asked conversation: Conversation, collections: [String]?, service: (any AIServiceProtocol)?, model: String?
    ) async -> (question: String, isBesides: Bool)? {
        guard let service, query.count <= 600 else { return nil }
        let beginnings = KnowledgeBaseStore.shared.beginnings(in: collections)
        guard let (language, isBesides) = await Task.detached(priority: .userInitiated, operation: {
            QuestionLanguage.toSearchIn(for: query, texts: beginnings)
        }).value else { return nil }
        var parameters = aiManager.parameters(temperature: 0)
        parameters.thinksFirst = false
        let before = Self.earlierQuestions(in: conversation).last.map { String($0.prefix(300)) }
        let reply = try? await service.generateOnce(
            prompt: QuestionLanguage.prompt(query, before: before, into: language), systemPrompt: QuestionLanguage.instructions,
            modelOverride: model, parameters: parameters, tools: nil
        )
        return reply.flatMap(QuestionLanguage.read).map { ($0, isBesides) }
    }

    /// The few questions before the last, as they were typed.
    static func earlierQuestions(in conversation: Conversation) -> [String] {
        conversation.messages.filter { $0.role == .user }.dropLast().suffix(4).map { ComposerAttachment.split($0.content).text }
    }

    /// What the rows a question names add up to, in the tables attached to
    /// the chat and those its passages are from, and what's in the calendars
    /// and mailboxes among them on the days it asks about.
    private func figuresAndPlans(
        for question: String, after earlier: [String], in conversation: Conversation, hits: [KnowledgeHit]
    ) async -> (figures: [String], plans: [String], emails: [String]) {
        let attached = conversation.messages.reversed().filter { $0.role == .user }.map(\.content)
        let passages = KnowledgeBaseStore.shared.passages(ofDocuments: Set(hits.compactMap(\.documentID)))
        var own: [String] = []
        if MacCalendar.shared.isConnected, CalendarQuestions.isAsking(ComposerAttachment.split(question).text, after: earlier), var agenda = await MacCalendar.wholeAgenda() {
            agenda.tasks += dataStore.plansForActiveProfile.flatMap { plan in
                plan.steps.filter { !$0.isDone }.map { Agenda.Task(id: $0.id.uuidString, title: "\($0.title) (\(plan.goal))", due: $0.due) }
            }
            own = [agenda.text(named: "")]
        }
        return await Task.detached(priority: .userInitiated) {
            let typed = ComposerAttachment.split(question).text
            let files = attached.filter { TableQuestions.hasTables($0) || CalendarQuestions.hasCalendar($0) || MailboxQuestions.hasMailbox($0) || ChatLogQuestions.hasChat($0) }
                .flatMap { ComposerAttachment.split($0).attachments.map(\.text) }
            let documents = passages.map { KnowledgeBaseStore.stitch($0) }
            return (
                TableQuestions.results(for: typed, after: earlier, in: files + documents),
                CalendarQuestions.results(for: typed, after: earlier, in: files, attached: true)
                    + CalendarQuestions.results(for: typed, after: earlier, in: own + documents),
                MailboxQuestions.results(for: typed, after: earlier, in: files + documents)
                    + ChatLogQuestions.results(for: typed, after: earlier, in: files + documents)
            )
        }.value
    }

    /// The attached files with tables, for a model that works with code.
    private func tablesForCode(in conversationID: UUID) -> [String] {
        guard UserDefaults.standard.bool(forKey: CodeRunner.settingsKey), let chat = dataStore.conversations.first(where: { $0.id == conversationID }) else { return [] }
        return chat.messages.filter { $0.role == .user && TableQuestions.hasTables($0.content) }
            .flatMap { ComposerAttachment.split($0.content).attachments.map(\.text) }
    }

    private func run(conversationID: UUID, oneShotModel: String?, assistant: String?, wish: AnswerWish?) async {
        guard var conversation = dataStore.conversations.first(where: { $0.id == conversationID }) else {
            endLive(conversationID)
            return
        }

        func appendFailure(_ text: String, reasoning: String? = nil, toolRuns: [ToolRun] = []) {
            // Deleted while it ran: there's nothing to report the failure in.
            guard let fresh = dataStore.conversations.first(where: { $0.id == conversationID }) else {
                endLive(conversationID)
                pendingVariants[conversationID] = nil
                return
            }
            // As it is now: a chat renamed while a long text was read got its
            // old name back with the failure.
            conversation = fresh
            var failure = ChatMessage(role: .assistant, content: text)
            failure.reasoning = reasoning
            failure.agentName = live[conversationID]?.agentName
            failure.agentEmoji = live[conversationID]?.agentEmoji
            if !toolRuns.isEmpty { failure.toolRuns = toolRuns }
            // A failed re-roll keeps the answers it was adding to. They were
            // taken off the conversation when it started, and used to be lost
            // with the attempt; now they're a click away in the ‹ › navigator.
            failure.addEarlierVersions(pendingVariants[conversationID] ?? [])
            if bookmarkedConversations.contains(conversationID) { failure.isBookmarked = true }
            conversation.messages.append(failure)
            conversation.updatedAt = Date()
            dataStore.saveConversation(conversation)
            // Said like an answer: someone who had switched to another chat
            // or app was left waiting for one that wasn't coming.
            if !quietConversations.contains(conversationID) {
                unseenFinished.insert(conversationID)
                onAnswerFinished?(conversation, text)
            }
            endLive(conversationID)
            pendingVariants[conversationID] = nil
        }

        let lastUserMessage = conversation.messages.last(where: { $0.role == .user })?.content ?? ""

        // Resolve who answers: auto-routing picks a specialist per message,
        // otherwise the conversation's assigned agent (or none).
        var agent = assignedAgent(for: conversation)
        if conversation.autoRouteAgent, dataStore.agents.count >= 1, !lastUserMessage.isEmpty {
            if let routed = await routeAgent(for: lastUserMessage, model: aiManager.housekeepingModel(for: conversation)) {
                agent = routed
            }
        }
        if Task.isCancelled { return }

        live[conversationID]?.agentName = agent?.name
        live[conversationID]?.agentEmoji = agent?.emoji

        // Resolve the service, honouring a cross-backend pin.
        // A model picked for this chat, or for this one answer, comes from
        // the current backend's list and is asked for there: an agent's own
        // backend used to be sent the name, and didn't know it.
        let chosenModel = oneShotModel ?? conversation.modelOverride
        let isOffered = chosenModel.map { aiManager.allAvailableModelIDs.contains($0) } ?? false
        guard let service = await aiManager.service(matching: isOffered ? nil : agent?.backend) else {
            let error = AIServiceError.noBackendAvailable
            appendFailure("⚠️ \(error.localizedDescription)\n\n💡 \(error.recoverySuggestion ?? "")")
            return
        }
        if Task.isCancelled { return }

        // Model resolution, most specific first: one-shot > conversation pin >
        // agent pin > global.
        // A chat's pin that the connected backend doesn't have gives way: it
        // was picked while another was connected, and every answer failed.
        let knownModels = aiManager.allAvailableModelIDs
        let pinned = knownModels.isEmpty || isOffered ? chosenModel : nil
        let effectiveModel = pinned ?? aiManager.model(for: agent, on: service)

        // Tools: agents can disable them outright or limit them to a named
        // subset. MCP execution is backend-independent, so cross-backend
        // agents keep their tools.
        let tools = aiManager.tools(for: agent)

        // Their descriptions are read with the chat and take thousands of
        // tokens with a few servers on. They weren't counted, so the oldest
        // messages were dropped by Ollama without being summarized. Unless
        // it says, another server's window is unknown, and often far larger.
        var serverWindow = await aiManager.loadedWindow(of: effectiveModel, on: service)
        // LM Studio says how much a model reads once it's loaded, and it's
        // loaded by the first question: with more tools than fit, that one
        // was refused.
        if serverWindow == nil, let tools, ToolResultFitting.cost(of: tools) > ToolChoice.room(window: 4096) {
            live[conversationID]?.asked = Asked(service: service, model: effectiveModel, contextLength: aiManager.aiParameters.contextLength)
            await service.warmUp(model: effectiveModel, contextLength: aiManager.aiParameters.contextLength)
            serverWindow = await aiManager.loadedWindow(of: effectiveModel, on: service)
            if Task.isCancelled { return }
        }

        /// An error that ended the answer, with what there was of it.
        func fail(with error: Error) {
            var description = Self.notice(for: error)
            // What it had written before the connection dropped is kept as
            // the version before the failure; it used to vanish with it.
            pacers[conversationID]?.flush()
            let details = live[conversationID]?.details ?? AnswerDetails()
            let split = (liveText[conversationID] ?? "").separatingThinkBlocks
            let written = Self.withoutToolMarkers(split.answer)
            if !written.isEmpty {
                var kept = details
                kept.reasoning = split.reasoning
                kept.agentName = agent?.name
                kept.agentEmoji = agent?.emoji
                pendingVariants[conversationID, default: []].append(
                    AnswerVersion(content: written + ChatMessage.stoppedMarker, details: kept)
                )
                description += "\n\nWhat it had written is kept: press ‹ below to see it."
            }
            appendFailure(description, toolRuns: details.toolRuns ?? [])
        }

        /// Puts a finished answer in the chat. False when that's gone.
        func add(_ answer: ChatMessage) -> Bool {
            var answer = answer
            answer.addEarlierVersions(pendingVariants[conversationID] ?? [])
            if bookmarkedConversations.contains(conversationID) { answer.isBookmarked = true }
            // Re-read the conversation: the user may have renamed it
            // (or the title/emoji tasks may have written) mid-stream.
            // Gone means deleted mid-answer — saving the copy taken at
            // the start would bring it back.
            guard let fresh = dataStore.conversations.first(where: { $0.id == conversationID }) else { return false }
            conversation = fresh
            conversation.messages.append(answer)
            conversation.updatedAt = Date()
            dataStore.saveConversation(conversation)
            if !quietConversations.contains(conversationID) {
                unseenFinished.insert(conversationID)
                onAnswerFinished?(conversation, answer.content)
            }
            let finished = conversation
            Task { await ChatMemoryStore.shared.indexConversation(finished) }
            return true
        }

        if let question = conversation.messages.last(where: { $0.role == .user }), let report = question.report {
            live[conversationID]?.details.modelUsed = effectiveModel ?? aiManager.defaultModelLabel(for: service.backend)
            let start = Date()
            do {
                let text = try await write(
                    report, on: ReportWriting.topic(of: ComposerAttachment.split(question.content).text), wish: wish,
                    in: conversationID, service: service, model: effectiveModel, serverWindow: serverWindow
                )
                guard !Task.isCancelled else { return }
                var answer = ChatMessage(role: .assistant, content: text)
                answer.details = live[conversationID]?.details ?? AnswerDetails()
                answer.agentName = agent?.name
                answer.agentEmoji = agent?.emoji
                answer.generationSeconds = Date().timeIntervalSince(start)
                _ = add(answer)
                pendingVariants[conversationID] = nil
                endLive(conversationID)
            } catch {
                if !Task.isCancelled { fail(with: error) }
            }
            return
        }

        var toolTokens = 0
        if let tools, service.backend != .openAICompatible || serverWindow != nil, await service.offersTools(to: effectiveModel) {
            toolTokens = ToolResultFitting.cost(of: ToolChoice(
                tools, window: AIServiceManager.windowForTools(on: service.backend, parameters: aiManager.aiParameters, serverWindow: serverWindow)
            ).offered)
        }
        do {
            guard try await readWhole(&conversation, service: service, model: effectiveModel, serverWindow: serverWindow) else {
                // The question was deleted while its text was read. The chat
                // went on answering, with nothing to end it.
                if !Task.isCancelled { stop(conversationID: conversationID) }
                return
            }
        } catch {
            if !Task.isCancelled { appendFailure(Self.notice(for: error)) }
            return
        }
        guard var request = await prepare(
            conversation, agent: agent, backend: service.backend, assistant: assistant, toolTokens: toolTokens,
            serverWindow: serverWindow, translatingWith: service, model: effectiveModel
        ) else { return }
        if service.backend == aiManager.currentBackend, aiManager.isKnownNotToSeePictures(effectiveModel) {
            request.messages = Self.withoutEarlierPictures(request.messages)
        }
        // With tools, it may have one that reads pages.
        if tools == nil, let note = PageAddresses.note(for: lastUserMessage),
           let question = request.messages.lastIndex(where: { $0.role == .user }) {
            request.messages[question].content += note
        }
        if let wish { request.messages = wish.added(to: request.messages) }
        request.messages = Self.takingTurns(request.messages)
        if spokenConversations.contains(conversationID) {
            request.answerAloud(thinkingAsIs: conversation.thinksFirstOverride != nil)
        }
        let retrievedSources = request.sources

        live[conversationID]?.details.modelUsed = effectiveModel ?? aiManager.defaultModelLabel(for: service.backend)
        if !retrievedSources.isEmpty { live[conversationID]?.details.sources = retrievedSources }
        if !request.figures.isEmpty { live[conversationID]?.details.figures = request.figures }

        live[conversationID]?.asked = Asked(
            service: service, model: effectiveModel, contextLength: request.parameters.contextLength
        )
        await finishReadingAhead(of: Self.whatIsRead(
            before: conversation.messages.lastIndex { $0.role == .user }, in: conversation
        ))
        if Task.isCancelled { return }
        let generationStart = Date()

        do {
            // Streams the answer and runs any MCP tools the model calls,
            // feeding results back for a follow-up turn until it answers
            // without tools. The visible text lands in `live` via onDelta.
            // Tool calls are approval-gated downstream in MCPService.callTool.
            let outcome = try await aiManager.streamChatWithTools(
                service: service,
                messages: request.messages,
                systemPrompt: request.systemPrompt,
                modelOverride: effectiveModel,
                parameters: request.parameters,
                tools: tools,
                serverWindow: serverWindow,
                shouldContinue: { !Task.isCancelled },
                onToolRuns: { runs in
                    // A stopped run's last tool can finish after a new run
                    // has started here; its record isn't the new one's.
                    guard !Task.isCancelled, !runs.isEmpty else { return }
                    let earlier = self.live[conversationID]?.details.toolRuns ?? []
                    self.live[conversationID]?.details.toolRuns = earlier + runs
                },
                onDelta: { delta in
                    // Nor are its last words the new one's.
                    if !Task.isCancelled { self.pacers[conversationID]?.add(delta) }
                }
            )
            // The persisted answer excludes the live tool markers — the
            // message's tool transcript renders those properly instead.
            let rawText = outcome.text

            // Past the stream everything is gated on cancellation: stop()
            // already appended the partial message and cleared the live state,
            // so a late return must not produce a second, orphaned message.
            if !Task.isCancelled {
                let (reasoning, finalText) = rawText.separatingThinkBlocks
                if !finalText.isEmpty {
                    var assistantMessage = ChatMessage(role: .assistant, content: finalText)
                    assistantMessage.reasoning = reasoning
                    if !retrievedSources.isEmpty {
                        assistantMessage.sources = retrievedSources
                    }
                    if !request.figures.isEmpty { assistantMessage.figures = request.figures }
                    assistantMessage.agentName = agent?.name
                    assistantMessage.agentEmoji = agent?.emoji
                    assistantMessage.modelUsed = effectiveModel ?? aiManager.defaultModelLabel(for: service.backend)
                    if !outcome.toolRuns.isEmpty {
                        assistantMessage.toolRuns = outcome.toolRuns
                    }

                    // Performance stats. Prefer the backend's own token counts
                    // and generation time — TokenEstimator is a heuristic, and
                    // wall-clock includes prompt evaluation and tool time that
                    // aren't generation. Fall back to the estimate only when
                    // the backend reported nothing.
                    let seconds = Date().timeIntervalSince(generationStart)
                    assistantMessage.generationSeconds = seconds
                    assistantMessage.promptTokens = outcome.usage?.promptTokens
                    assistantMessage.completionTokens = outcome.usage?.completionTokens
                    if outcome.usage?.reachedLengthLimit == true {
                        assistantMessage.stoppedAtLengthLimit = true
                    }

                    assistantMessage.tokensPerSecond = Self.tokensPerSecond(
                        usage: outcome.usage, wallSeconds: seconds - outcome.toolSeconds, displayText: outcome.displayText
                    )

                    if add(assistantMessage) {
                        // Off the critical path, as remembering it is: older
                        // messages may have fallen out of the window.
                        scheduleRollingSummary(conversationID: conversationID, excludedCount: request.excludedCount)
                    }
                } else {
                    // Nothing to show. Saving nothing left the user's message
                    // hanging with no reply and no reason; say what happened.
                    if let fresh = dataStore.conversations.first(where: { $0.id == conversationID }) {
                        conversation = fresh
                    }
                    appendFailure(
                        Self.emptyAnswerNotice(hadReasoning: reasoning != nil),
                        reasoning: reasoning,
                        toolRuns: outcome.toolRuns
                    )
                }
                pendingVariants[conversationID] = nil
                endLive(conversationID)
            }
        } catch {
            if !Task.isCancelled { fail(with: error) }
        }
    }

    /// Answers a chat's question with a pipeline: a message for each step, as
    /// a run saved from its sheet has. Only the last is announced.
    private func run(_ pipeline: AgentPipeline, in id: UUID) async {
        guard let question = dataStore.conversations.first(where: { $0.id == id })?.messages.last(where: { $0.role == .user }) else {
            return endLive(id)
        }
        let personalContext = ProfileStore.currentBackground()
        var outputs: [String] = []

        /// Puts a step's message in the chat. False when that's gone.
        func add(_ message: ChatMessage, isLast: Bool) -> Bool {
            guard var conversation = dataStore.conversations.first(where: { $0.id == id }) else { return false }
            conversation.messages.append(message)
            conversation.updatedAt = Date()
            dataStore.saveConversation(conversation)
            if isLast, !quietConversations.contains(id) {
                unseenFinished.insert(id)
                onAnswerFinished?(conversation, message.content)
            }
            return true
        }

        for index in pipeline.steps.indices {
            let agent = dataStore.agent(withID: pipeline.steps[index].agentID)
            var message = ChatMessage(role: .assistant, content: "")
            // "LocalMind" for the default assistant, as the chat names it.
            message.agentName = "\(agent?.name ?? "LocalMind") (step \(index + 1))"
            message.agentEmoji = agent?.emoji
            var state = LiveGeneration()
            state.agentName = message.agentName
            state.agentEmoji = message.agentEmoji
            live[id] = state
            liveText[id] = ""

            /// Ends it here, saying why in the chat.
            func fail(_ text: String) {
                message.content = text
                _ = add(message, isLast: true)
                endLive(id)
            }
            guard let asked = await PipelineStepRequest(
                step: index, of: pipeline, request: question.content, images: question.images, earlier: outputs,
                personalContext: personalContext, dataStore: dataStore, aiManager: aiManager
            ) else {
                if !Task.isCancelled { fail(Self.notice(for: AIServiceError.noBackendAvailable)) }
                return
            }
            let model = asked.model ?? aiManager.defaultModelLabel(for: asked.service.backend)
            live[id]?.details.modelUsed = model
            if !asked.sources.isEmpty { live[id]?.details.sources = asked.sources }
            let started = Date()
            do {
                let outcome = try await asked.answer(with: aiManager, onToolRuns: { runs in
                    guard !Task.isCancelled, !runs.isEmpty else { return }
                    live[id]?.details.toolRuns = (live[id]?.details.toolRuns ?? []) + runs
                }, onDelta: { delta in
                    if !Task.isCancelled { pacers[id]?.add(delta) }
                })
                guard !Task.isCancelled else { return }
                pacers[id]?.flush()
                let (reasoning, text) = outcome.text.separatingThinkBlocks
                message.reasoning = reasoning
                if !outcome.toolRuns.isEmpty { message.toolRuns = outcome.toolRuns }
                guard !text.isEmpty else { return fail(Self.emptyAnswerNotice(hadReasoning: reasoning != nil)) }
                message.content = text
                message.modelUsed = model
                if !asked.sources.isEmpty { message.sources = asked.sources }
                let seconds = Date().timeIntervalSince(started)
                message.generationSeconds = seconds
                message.promptTokens = outcome.usage?.promptTokens
                message.completionTokens = outcome.usage?.completionTokens
                if outcome.usage?.reachedLengthLimit == true { message.stoppedAtLengthLimit = true }
                message.tokensPerSecond = Self.tokensPerSecond(
                    usage: outcome.usage, wallSeconds: seconds - outcome.toolSeconds, displayText: outcome.displayText
                )
                outputs.append(text)
                guard add(message, isLast: index == pipeline.steps.count - 1) else { break }
            } catch {
                if !Task.isCancelled {
                    pacers[id]?.flush()
                    fail(Self.notice(for: error))
                }
                return
            }
        }
        endLive(id)
    }

    private nonisolated static func notice(for error: Error) -> String {
        if let error = error as? AIServiceError {
            return "⚠️ \(error.localizedDescription)\n\n💡 \(error.recoverySuggestion ?? "")"
        }
        if (error as NSError).code == NSURLErrorTimedOut {
            let timeout = AIServiceError.timeout
            return "⚠️ \(timeout.localizedDescription)\n\n💡 \(timeout.recoverySuggestion ?? "")"
        }
        return "⚠️ Error: \(error.localizedDescription)"
    }

    // MARK: - Reports

    private enum ReportError: LocalizedError {
        case nothingFound, noPlan, emptySection

        var errorDescription: String? {
            switch self {
            case .nothingFound: "None of your documents say anything about this. Add some that do, or write the report from what the model knows."
            case .noPlan: "The model didn't come up with a plan for the report. Try again, or choose a larger model."
            case .emptySection: "The model stopped writing. Try again, or choose a larger model."
            }
        }
    }

    /// Plans a report, then looks up and writes one section after another.
    /// The text goes to the chat as it comes, and the sources with it, so a
    /// report that's stopped has what it was written from too.
    private func write(
        _ report: ReportRequest, on topic: String, wish: AnswerWish?, in id: UUID,
        service: any AIServiceProtocol, model: String?, serverWindow: Int?
    ) async throws -> String {
        let window = serverWindow ?? (service.backend == .openAICompatible
            ? aiManager.windowOfAnUnknownServer : aiManager.knownWindow(of: service.backend, model: model) ?? 4096)
        var parameters = aiManager.parameters(temperature: 0.4)
        parameters.contextLength = window
        // Before every section, it would be a long wait each time.
        parameters.thinksFirst = false
        let passageCount = ReportWriting.passageCount(window: window)

        func passages(on query: String, context: String? = nil, count: Int) async -> [KnowledgeHit] {
            guard report.usesDocuments else { return [] }
            return await KnowledgeBaseStore.shared.retrieve(
                query, context: context, topK: count, collections: report.collection.map { [$0] }
            )
        }
        func ask(_ prompt: String, onDelta: (String) -> Void = { _ in }) async throws -> String {
            let question = ChatMessage(role: .user, content: prompt)
            let reply = try await aiManager.streamChatWithTools(
                service: service, messages: wish?.added(to: [question]) ?? [question],
                systemPrompt: ReportWriting.instructions, modelOverride: model, parameters: parameters, tools: nil,
                serverWindow: serverWindow, shouldContinue: { !Task.isCancelled }, onDelta: onDelta
            ).text
            try Task.checkCancellation()
            return reply
        }
        var text = ""
        func show(_ piece: String) {
            guard !Task.isCancelled else { return }
            text += piece
            pacers[id]?.add(piece)
        }

        live[id]?.writing = WritingPlace(section: 0, count: report.sections)
        let known = await passages(on: topic, count: passageCount)
        if report.usesDocuments, known.isEmpty { throw ReportError.nothingFound }
        let language = WritingLanguage.name(of: topic)
        let plan = ReportWriting.outline(in: try await ask(ReportWriting.outlinePrompt(
            topic: topic, passages: known.isEmpty ? nil : KnowledgeHit.numbered(known), sections: report.sections,
            language: language
        )), limit: report.sections)
        guard plan.sections.count > 1 else { throw ReportError.noPlan }
        let title = plan.title ?? topic
        show("# \(title)\n\n")

        var cited: [KnowledgeHit] = []
        /// A passage has one number throughout, given when it's first cited.
        func number(of hit: KnowledgeHit) -> Int {
            if let index = cited.firstIndex(where: { $0.documentID == hit.documentID && $0.text == hit.text }) { return index + 1 }
            cited.append(hit)
            live[id]?.details.sources = cited.map(\.source)
            return cited.count
        }
        for (index, section) in plan.sections.enumerated() {
            let isLast = index == plan.sections.count - 1
            live[id]?.writing = WritingPlace(section: index + 1, count: plan.sections.count, title: section.title)
            // The last sums up what's there, numbers and all.
            let hits = isLast ? [] : await passages(
                on: section.title + " " + section.about, context: topic + " " + section.title, count: passageCount
            )
            let room = window * (isLast ? 55 : 12) / 100
            var written = ReportWriting.ending(of: text, characters: room * 3)
            if TokenEstimator.estimate(written) > room { written = ReportWriting.ending(of: written, characters: written.count * room / TokenEstimator.estimate(written)) }
            let prompt = ReportWriting.sectionPrompt(
                topic: topic, title: title, sections: plan.sections, index: index,
                passages: hits.isEmpty ? nil : KnowledgeHit.numbered(hits), written: index == 0 ? "" : written, language: language
            )
            var incoming = ReportSectionText(title: section.title, number: !report.usesDocuments ? nil : { given in
                if isLast { return (1...max(cited.count, 1)).contains(given) && !cited.isEmpty ? given : nil }
                return hits.indices.contains(given - 1) ? number(of: hits[given - 1]) : nil
            })
            show("## \(section.title)\n\n")
            let before = text.count
            _ = try await ask(prompt) { show(incoming.add($0)) }
            show(incoming.finish())
            guard text.count > before + 1 else { throw ReportError.emptySection }
            show("\n")
        }
        live[id]?.writing = nil
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Reading a long text to its end

    /// The files and documents a question is to be answered from in full.
    private func texts(for message: ChatMessage) -> [(name: String, text: String)] {
        let documents = (message.wholeReading?.documentIDs ?? []).compactMap { id in
            KnowledgeBaseStore.shared.documents.first { $0.id == id }
        }
        return ComposerAttachment.split(message.content).attachments.map { ($0.name, $0.text) }
            + documents.map { ($0.name, KnowledgeBaseStore.shared.text(of: $0)) }
    }

    /// `message` as the model gets it: notes in place of the text they're on.
    private func withNotes(_ message: ChatMessage) -> ChatMessage {
        guard let reading = message.wholeReading, let notes = reading.notes else { return message }
        let parts = ComposerAttachment.split(message.content)
        var message = message
        let documents = KnowledgeBaseStore.shared.documents.filter { reading.documentIDs.contains($0.id) }.map(\.name)
        message.content = WholeReading.question(parts.text, notes: notes, on: parts.attachments.map(\.name) + documents)
        return message
    }

    /// Reads what the last question is about to its end, if that was asked
    /// for, and keeps the notes with the question. False when stopped.
    private func readWhole(
        _ conversation: inout Conversation, service: any AIServiceProtocol, model: String?, serverWindow: Int?
    ) async throws -> Bool {
        guard let index = conversation.messages.lastIndex(where: { $0.role == .user }) else { return true }
        let message = conversation.messages[index]
        guard message.wholeReading != nil, message.wholeReading?.notes == nil else { return true }

        let window = serverWindow ?? (service.backend == .openAICompatible
            ? aiManager.windowOfAnUnknownServer : aiManager.knownWindow(of: service.backend, model: model) ?? 4096)
        let texts = texts(for: message)
        guard !texts.isEmpty else {
            conversation.messages[index].wholeReading = nil
            return true
        }
        let whole = texts.count == 1 ? texts[0].text : texts.map { "── \($0.name) ──\n\($0.text)" }.joined(separator: "\n\n")
        let question = ComposerAttachment.split(message.content).text
        let size = WholeReading.partTokens(window: window), room = WholeReading.notesTokens(window: window)
        let id = conversation.id
        aiManager.beginRequest()
        defer { aiManager.endRequest() }

        func ask(_ prompt: String) async throws -> String {
            var parameters = aiManager.parameters(temperature: 0.2)
            parameters.contextLength = window
            return try await service.generateOnce(
                prompt: prompt, systemPrompt: WholeReading.instructions, modelOverride: model, parameters: parameters, tools: nil
            )
        }

        let (parts, fits) = await Task.detached(priority: .userInitiated) { () -> ([String], Bool) in
            // It may fit after all, with another model than it was sent to.
            TokenEstimator.estimate(whole) <= room ? ([], true)
                : (WholeReading.parts(of: whole, tokens: size, estimate: TokenEstimator.estimate), false)
        }.value
        var notes = whole
        if !fits {
            let model = model ?? ""
            // Where it was stopped or failed, it goes on.
            var noted = partNotes[message.id].flatMap { $0.model == model && $0.count == parts.count ? $0.notes : nil } ?? []
            for (number, part) in parts.enumerated().dropFirst(noted.count) {
                live[id]?.reading = ReadingPlace(part: number + 1, count: parts.count)
                let reply = try await ask(WholeReading.prompt(part: part, number: number + 1, of: parts.count, question: question))
                if Task.isCancelled { return false }
                noted.append(WholeReading.read(reply))
                partNotes[message.id] = PartNotes(model: model, count: parts.count, notes: noted)
            }
            notes = WholeReading.joined(noted)
            // Notes on a whole book can be too long themselves.
            for _ in 0..<4 where TokenEstimator.estimate(notes) > room {
                var shorter: [String] = []
                let pieces = WholeReading.parts(of: notes, tokens: size, estimate: TokenEstimator.estimate)
                for (number, piece) in pieces.enumerated() {
                    live[id]?.reading = ReadingPlace(part: number + 1, count: pieces.count)
                    let reply = try await ask(WholeReading.shorteningPrompt(notes: piece, question: question))
                    if Task.isCancelled { return false }
                    shorter.append(WholeReading.read(reply) ?? "")
                }
                let joined = shorter.filter { !$0.isEmpty }.joined(separator: "\n\n")
                guard !joined.isEmpty, joined.count < notes.count else { break }
                notes = joined
            }
            notes = ToolResultFitting.clipped(notes, toTokens: room)
        }
        if Task.isCancelled { return false }
        live[id]?.reading = nil
        partNotes[message.id] = nil
        // Renamed or changed while it was read.
        guard var fresh = dataStore.conversations.first(where: { $0.id == id }),
              let place = fresh.messages.firstIndex(where: { $0.id == message.id }) else { return false }
        fresh.messages[place].wholeReading?.notes = notes
        dataStore.saveConversation(fresh)
        conversation = fresh
        return true
    }

    /// What has been noted of texts not read to their end yet, by question.
    private struct PartNotes {
        let model: String
        let count: Int
        let notes: [String?]
    }

    /// The streamed text without the "🔧 name" lines that mark a tool running.
    nonisolated static func withoutToolMarkers(_ text: String) -> String {
        text.components(separatedBy: "\n\n")
            .filter { !($0.hasPrefix("_🔧 ") && $0.hasSuffix("_")) }
            .joined(separator: "\n\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Throughput for an answer's stats: the backend's own count over its
    /// generation time when it reports both, its count over wall-clock time
    /// next, and an estimate only when it reported nothing. nil for answers
    /// too quick to time meaningfully.
    nonisolated static func tokensPerSecond(usage: AIUsage?, wallSeconds: Double, displayText: String) -> Double? {
        if let completion = usage?.completionTokens, let generating = usage?.generationSeconds, generating > 0 {
            return Double(completion) / generating
        }
        guard wallSeconds > 0.2 else { return nil }
        if let completion = usage?.completionTokens {
            return Double(completion) / wallSeconds
        }
        return Double(TokenEstimator.estimate(displayText)) / wallSeconds
    }

    /// What to show when a generation finished without any answer text.
    nonisolated static func emptyAnswerNotice(hadReasoning: Bool) -> String {
        if hadReasoning {
            return "⚠️ The model finished thinking but didn't write an answer.\n\n💡 Try again. If it keeps happening, raise the response length limit in Settings → Chat → Generation Parameters, or pick a model that thinks less."
        }
        return "⚠️ The model returned an empty answer.\n\n💡 Try again, or pick a different model. The model server's own log may say why."
    }

    // MARK: - Context Selection

    /// What the knowledge base and past chats are searched with: the typed
    /// question first, then the start of any attached file. A whole attached
    /// book used to be embedded on every send: slow on this Mac, and past an
    /// Ollama embedding model's context.
    nonisolated static func retrievalQuery(from message: String, limit: Int = 2_000) -> String {
        let parts = ComposerAttachment.split(message)
        let pieces = [parts.text.trimmingCharacters(in: .whitespacesAndNewlines)]
            + parts.attachments.map { "\($0.name)\n\($0.text)" }
        return String(pieces.filter { !$0.isEmpty }.joined(separator: "\n\n").prefix(limit))
    }

    /// What a follow-up ("And how much is it?") is searched with as well:
    /// itself after the last answer and the questions it follows, back to one
    /// that says more. By its own words it found nothing about the subject,
    /// and the answer lost the document the one before it had read. nil for a
    /// question long enough to stand on its own, or the chat's first.
    nonisolated static func followUpQuery(in messages: [ChatMessage]) -> String? {
        guard let asked = messages.lastIndex(where: { $0.role == .user }), messages[asked].content.count <= 140 else { return nil }
        let question = retrievalQuery(from: messages[asked].content)
        guard !question.isEmpty else { return nil }
        let before = messages[..<asked]

        var parts = [question]
        // The start of the answer, which names what this is about.
        if let answer = before.last(where: { $0.role == .assistant && !$0.isFailureNotice }) {
            let text = answer.forModel.content.strippingThinkBlocks.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { parts.insert(String(text.prefix(400)), at: 0) }
        }
        for earlier in before.filter({ $0.role == .user }).suffix(3).reversed() {
            let text = retrievalQuery(from: earlier.content, limit: 500)
            guard !text.isEmpty else { continue }
            parts.insert(text, at: 0)
            if text.count > 80 { break }
        }
        return parts.count > 1 ? parts.joined(separator: "\n") : nil
    }

    /// What a picture costs a vision model, roughly: 256 to about 1,600
    /// tokens depending on the model. Counted as nothing, a few pictures in a
    /// chat overflowed a small context window.
    nonisolated static let imageTokenCost = 768

    /// The exchange as the rolling summary reads it: what the user asked and
    /// the assistant answered, each cut to 500 characters.
    nonisolated static func summarySource(_ messages: [ChatMessage]) -> String {
        messages
            .filter { ($0.role == .user || $0.role == .assistant) && !$0.isFailureNotice }
            .map(\.forModel)
            .map { message in
                // The question before any attached file, which comes first in
                // the message and used to push it out of the 500 characters.
                message.role == .user
                    ? "User: \(retrievalQuery(from: message.content, limit: 500))"
                    : "Assistant: \(message.content.strippingThinkBlocks.prefix(500))"
            }
            .joined(separator: "\n")
    }

    /// Picks the newest messages that fit both the message cap and the token
    /// budget. Always includes the newest message, even when it alone blows
    /// the budget — the backend truncating one message beats sending nothing.
    nonisolated static func selectContext(messages: [ChatMessage], maxMessages: Int, tokenBudget: Int) -> (included: [ChatMessage], excludedCount: Int) {
        var included: [ChatMessage] = []
        var usedTokens = 0
        for message in messages.suffix(maxMessages).reversed() {
            let cost = TokenEstimator.estimate(message.content) + message.images.count * imageTokenCost
            if !included.isEmpty && usedTokens + cost > tokenBudget { break }
            included.insert(message, at: 0)
            usedTokens += cost
        }
        return (included, messages.count - included.count)
    }

    /// `messages` with files too long for the model shortened: to `question`
    /// tokens in the one being answered, to `earlier` in those before. A
    /// long document was left out whole from the second question on, so the
    /// model answered a follow-up without it. `earlier` goes by the model's
    /// window alone, so the chat begins the same each time and isn't read
    /// all over again.
    nonisolated static func shorteningFiles(in messages: [ChatMessage], question: Int, earlier: Int) -> [ChatMessage] {
        let last = messages.lastIndex { $0.role == .user }
        return messages.enumerated().map { index, message in
            let limit = index == last ? question : earlier
            guard message.role == .user, TokenEstimator.estimate(message.content) > limit else { return message }
            var shorter = message
            shorter.content = ToolResultFitting.fittingFiles(in: message.content, toTokens: limit)
            return shorter
        }
    }

    /// How many past messages are sent at most until it's changed in
    /// Settings → Chat.
    nonisolated static let defaultMessageLimit = 20

    /// The same, starting at the same message for several questions in a row.
    ///
    /// A chat longer than what's sent used to lose its oldest messages one
    /// question at a time. Each time the model was sent a chat that began
    /// differently, so it read all of it again before its first word, and
    /// the summary was written anew after every answer. Now a chat that
    /// outgrows the limits is cut back further, to about half of them, and
    /// goes on from there (where its summary ends) until it's full again.
    nonisolated static func selectSteadyContext(
        messages: [ChatMessage], summarized: Int, maxMessages: Int, tokenBudget: Int
    ) -> (included: [ChatMessage], excludedCount: Int) {
        let full = selectContext(messages: messages, maxMessages: maxMessages, tokenBudget: tokenBudget)
        guard full.excludedCount > 0 else { return full }
        let half = selectContext(messages: messages, maxMessages: max(1, maxMessages / 2), tokenBudget: tokenBudget * 6 / 10)
        // The latest two exchanges stay whenever they fit, however long.
        let kept = max(half.included.count, min(full.included.count, 5))
        var start = messages.count - kept
        if summarized >= full.excludedCount { start = min(start, summarized) }
        return (Array(messages[start...]), start)
    }

    /// The selection without answers whose question didn't fit; they go to
    /// the summary with it. Gemma's and Mistral's chat templates refuse a
    /// chat that opens with an answer, so on LM Studio or llama.cpp every
    /// message failed once a chat was longer than what's sent.
    nonisolated static func startingAtAQuestion(
        _ selection: (included: [ChatMessage], excludedCount: Int)
    ) -> (included: [ChatMessage], excludedCount: Int) {
        guard selection.excludedCount > 0,
              let question = selection.included.firstIndex(where: { $0.role == .user }) else { return selection }
        return (Array(selection.included[question...]), selection.excludedCount + question)
    }

    /// `messages` with neighbours of the same role put together as one turn,
    /// and without turns that say nothing. The same templates want questions
    /// and answers to take turns: after an answer that failed, or was stopped
    /// before it began, the next question followed the last one, and it and
    /// everything after it failed too.
    nonisolated static func takingTurns(_ messages: [ChatMessage]) -> [ChatMessage] {
        var turns: [ChatMessage] = []
        for message in messages {
            let saysNothing = message.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if message.role == .assistant, saysNothing { continue }
            guard let last = turns.last, last.role == message.role,
                  message.role == .user || message.role == .assistant else {
                turns.append(message)
                continue
            }
            var joined = message
            joined.content = last.content + "\n\n" + message.content
            joined.images = last.images + message.images
            turns[turns.count - 1] = joined
        }
        return turns
    }

    /// `messages` with a note in place of each picture before the latest
    /// question. After switching a chat with a picture in it to a model that
    /// can't see, LM Studio refused every message for the old picture. One
    /// sent with the question itself stays, for the server to object to.
    nonisolated static func withoutEarlierPictures(_ messages: [ChatMessage]) -> [ChatMessage] {
        let question = messages.lastIndex { $0.role == .user }
        return messages.enumerated().map { index, message in
            let count = message.images.count
            guard count > 0, index != question else { return message }
            var message = message
            message.images = []
            message.content = "[\(count == 1 ? "A picture was" : "\(count) pictures were") attached here, which you can't see.]\n" + message.content
            return message
        }
    }

    /// Refreshes the rolling summary of messages that no longer fit the
    /// context window. Runs in the background after an answer lands; the next
    /// turn picks the summary up from the saved conversation.
    private func scheduleRollingSummary(conversationID: UUID, excludedCount: Int) {
        guard excludedCount > 0,
              !summaryTasks.contains(conversationID),
              let conversation = dataStore.conversations.first(where: { $0.id == conversationID }),
              excludedCount > conversation.summarizedMessageCount,
              excludedCount <= conversation.messages.count else { return }

        summaryTasks.insert(conversationID)
        Task {
            defer { summaryTasks.remove(conversationID) }
            // What one request holds was all that ever got summarized: of a
            // long chat's first fold only the earliest messages were read,
            // and the rest marked as covered. Now they're folded in batches,
            // and what a few of those don't reach waits for the next answer.
            for _ in 0..<Self.summaryBatchesPerAnswer {
                guard await foldNextBatch(conversationID: conversationID, excludedCount: excludedCount) else { return }
            }
        }
    }

    /// Folds the next messages not yet in the summary into it. False when
    /// there are none left, or it couldn't be done.
    private func foldNextBatch(conversationID: UUID, excludedCount: Int) async -> Bool {
        guard let service = aiManager.currentService,
              let conversation = dataStore.conversations.first(where: { $0.id == conversationID }),
              conversation.summarizedMessageCount < excludedCount,
              excludedCount <= conversation.messages.count else { return false }

        // Summarize incrementally: fold only the newly excluded messages
        // into the previous summary instead of re-reading everything.
        // Measured in tokens: 8,000 characters are half of a 4K window in
        // English, and in Chinese or Hindi more than all of it, so Ollama cut
        // off the start, with what the model was asked to do.
        var source = ""
        if let previous = conversation.contextSummary, !previous.isEmpty {
            source += "Summary so far:\n\(ToolResultFitting.clipped(previous, toTokens: 700, note: "…"))\n\nNewer messages to fold in:\n"
        }
        // Any inline thinking is left out so it can't crowd out the answer;
        // so are failure notices, stop notes and tool output, which the
        // summary used to report as things the assistant had said.
        let batch = Self.summaryBatch(
            Array(conversation.messages[conversation.summarizedMessageCount..<excludedCount]),
            limit: 2_000 - TokenEstimator.estimate(source)
        )
        let covered = conversation.summarizedMessageCount + batch.count
        guard !batch.source.isEmpty else {
            // Only notices or tool output: nothing to tell the model.
            var skipped = conversation
            skipped.summarizedMessageCount = covered
            dataStore.saveConversation(skipped)
            return true
        }
        source += batch.source

        let prompt = """
        Condense this conversation into a running summary under 200 words. \
        Keep concrete facts, names, decisions, and anything the user asked to remember. \
        Output only the summary.

        \(source)
        """
        aiManager.beginRequest()
        defer { aiManager.endRequest() }
        guard let reply = try? await service.generateOnce(
            prompt: prompt,
            systemPrompt: "You maintain a compact running summary of a conversation.",
            modelOverride: aiManager.housekeepingModel(for: conversation),
            parameters: aiManager.parameters(temperature: 0.2),
            tools: nil
        ) else { return false }

        let summary = reply.strippingThinkBlocks
        // The user may have edited or deleted one of the summarized
        // messages while this ran; then the summary is already stale.
        guard !summary.isEmpty,
              var fresh = dataStore.conversations.first(where: { $0.id == conversationID }),
              Conversation.sharePrefix(conversation.messages, fresh.messages, count: covered)
        else { return false }
        fresh.contextSummary = summary
        fresh.summarizedMessageCount = covered
        dataStore.saveConversation(fresh)
        return true
    }

    /// Requests spent on the summary after one answer, so a very long chat
    /// doesn't keep a local model busy for minutes.
    nonisolated static let summaryBatchesPerAnswer = 4

    /// As many of `messages`, from the first, as fit in `limit` tokens
    /// (at least one), and their text.
    nonisolated static func summaryBatch(_ messages: [ChatMessage], limit: Int) -> (source: String, count: Int) {
        var source = ""
        var count = 0
        var tokens = 0
        for message in messages {
            let line = summarySource([message])
            tokens += TokenEstimator.estimate(line)
            if count > 0, tokens > limit { break }
            source = source.isEmpty ? line : line.isEmpty ? source : source + "\n" + line
            count += 1
        }
        return (source, count)
    }

    /// Asks the current model which agent fits the question best. Fast, cheap
    /// classification — temperature 0, no tools.
    private func routeAgent(for question: String, model: String?) async -> Agent? {
        let agents = dataStore.agents
        guard !agents.isEmpty, let service = aiManager.currentService else { return nil }
        if agents.count == 1 { return agents[0] }

        let prompt = AgentRouter.routingPrompt(question: question, agents: agents)
        aiManager.beginRequest()
        defer { aiManager.endRequest() }
        guard let reply = try? await service.generateOnce(
            prompt: prompt,
            systemPrompt: "You are a router. Output only one name from the list, nothing else.",
            modelOverride: model,
            parameters: aiManager.parameters(temperature: 0.0),
            tools: nil
        ) else { return nil }
        return AgentRouter.match(reply: reply, agents: agents)
    }

    /// Human-readable default model for a backend, for message attribution
    /// when no explicit model was pinned.
}
