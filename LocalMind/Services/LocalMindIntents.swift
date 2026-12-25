//
//  LocalMindIntents.swift
//  LocalMind
//
//  Shortcuts / App Intents support.
//
//  The localmind:// URL scheme could already start an ask, but it's
//  fire-and-forget: a Shortcut can hand LocalMind a prompt and gets nothing
//  back, so the answer can't feed the rest of the workflow. These intents
//  return their result, which is what makes the app composable with the rest
//  of macOS — summarise the selected text and paste it, ask a question and
//  save the answer to a note, search your documents from Spotlight.
//
//  Asks run through the normal generation pipeline, so an automated ask gets
//  the same agent persona, project context, knowledge base, memory, and tools
//  as one typed into the app.
//

import AppIntents
import AppKit
import Foundation
import UniformTypeIdentifiers

// MARK: - Ask

struct AskLocalMindIntent: AppIntent {
    static var title: LocalizedStringResource = "Ask LocalMind"
    static var description = IntentDescription(
        "Ask your local AI a question and get the answer back, entirely on this Mac.",
        categoryName: "Chat"
    )

    /// The app has to be running to answer: generation goes through the live
    /// backend connection and the user's stores.
    static var openAppWhenRun: Bool = true

    @Parameter(title: "Prompt", requestValueDialog: "What should I ask?")
    var prompt: String

    @Parameter(
        title: "Agent",
        description: "An agent to answer as. Leave empty for the default assistant.",
        optionsProvider: AgentNameOptions()
    )
    var agentName: String?

    @Parameter(
        title: "Save to History",
        description: "Keep the exchange in LocalMind's conversation list.",
        default: true
    )
    var keepInHistory: Bool

    @Parameter(
        title: "Without Markdown",
        description: "Return the answer as plain text, without the asterisks, pound signs and backticks of its formatting — for a message, an email or a note.",
        default: false
    )
    var plainText: Bool

    @Parameter(
        title: "Chat",
        description: "Ask in this chat, so the answer builds on it. Leave empty for a new chat."
    )
    var conversation: ConversationEntity?

    @Parameter(
        title: "Project",
        description: "Start the chat in this project, with its files, context and agent. A chat picked above keeps its own."
    )
    var project: ProjectEntity?

    @Parameter(
        title: "Tool",
        description: "Answer as this custom tool, such as a translator, does. A chat picked above keeps its own."
    )
    var tool: ToolEntity?

    @Parameter(
        title: "Pipeline",
        description: "Have this pipeline work on it, one step after another. The answer is what its last step wrote."
    )
    var pipeline: PipelineEntity?

    @Parameter(
        title: "Files",
        description: "Documents, pictures or recordings to ask about, such as the files a Quick Action was run on."
    )
    var files: [IntentFile]?

    static var parameterSummary: some ParameterSummary {
        Summary("Ask LocalMind \(\.$prompt)") {
            \.$files
            \.$conversation
            \.$project
            \.$tool
            \.$pipeline
            \.$agentName
            \.$keepInHistory
            \.$plainText
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw AutomationIntentError.emptyPrompt
        }
        await AppServices.waitUntilReady(needsBackend: true)
        guard AppServices.isReadyForAutomation, let generation = AppServices.generationService else {
            throw AutomationIntentError.notReady
        }

        if let conversation, AppServices.dataStore?.belongsToActiveProfile(conversation.id) != true {
            throw AutomationIntentError.noSuchChat
        }
        let read = try await IntentFileReader.read(files ?? [])
        let answer = try await generation.generateForAutomation(
            prompt: trimmed,
            attachments: read.attachments,
            images: read.pictures,
            agentName: agentName,
            keepInHistory: keepInHistory,
            continuing: conversation?.id,
            projectID: try project?.current().id,
            toolID: try tool?.current().id,
            pipeline: try pipeline?.current()
        )
        // What Siri shows or reads out is always plain: it would say the
        // asterisks.
        let plain = MarkdownPlainText.convert(answer)
        return .result(value: plainText ? plain : answer, dialog: IntentDialog(stringLiteral: plain))
    }
}

/// The agents to choose from. Its name had to be typed, exactly.
struct AgentNameOptions: DynamicOptionsProvider {
    func results() async throws -> [String] {
        await AppServices.waitUntilReady(needsBackend: false, timeout: .seconds(5))
        return await MainActor.run {
            guard AppServices.isReadyForAutomation else { return [] }
            return (AppServices.dataStore?.agents ?? []).map(\.name)
        }
    }
}

// MARK: - Search the knowledge base

struct SearchKnowledgeBaseIntent: AppIntent {
    static var title: LocalizedStringResource = "Search LocalMind Documents"
    static var description = IntentDescription(
        "Search your indexed documents and get the passages that match, without generating an answer.",
        categoryName: "Knowledge"
    )

    static var openAppWhenRun: Bool = true

    @Parameter(title: "Query", requestValueDialog: "What should I look for?")
    var query: String

    @Parameter(title: "Number of Passages", default: 4, inclusiveRange: (1, 10))
    var limit: Int

    @Parameter(
        title: "Project",
        description: "Search only this project's files. Leave empty to search all your documents."
    )
    var project: ProjectEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("Search LocalMind documents for \(\.$query)") {
            \.$project
            \.$limit
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<[String]> {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AutomationIntentError.emptyPrompt }
        // As every other action does. Without it, passages of your documents
        // were handed over with nobody signed in.
        await AppServices.waitUntilReady(needsBackend: false)
        guard AppServices.isReadyForAutomation else { throw AutomationIntentError.notReady }

        let collections = try project?.current().knowledgeCollections ?? []
        // No collections would be all of them.
        if project != nil, collections.isEmpty { return .result(value: []) }
        let hits = await KnowledgeBaseStore.shared.retrieve(trimmed, topK: limit, collections: collections)
        // Each passage names its document so the result is usable on its own
        // once it's out of the app and in a note or a message.
        let passages = hits.map { "\($0.place): \($0.text)" }
        return .result(value: passages)
    }
}

// MARK: - Add a web page to the knowledge base

struct AddWebPageIntent: AppIntent {
    static var title: LocalizedStringResource = "Add Web Page to LocalMind"
    static var description = IntentDescription(
        "Download a web page once and add its text to your LocalMind documents, so chats can cite it.",
        categoryName: "Knowledge"
    )

    static var openAppWhenRun: Bool = true

    @Parameter(title: "Web Page", requestValueDialog: "Which page should I add?")
    var address: URL

    @Parameter(
        title: "Collection",
        description: "A collection to file the page in. Leave empty to add it ungrouped."
    )
    var collection: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Add \(\.$address) to LocalMind documents") {
            \.$collection
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        guard let url = WebPageImporter.webAddress(from: address.absoluteString) else {
            throw AutomationIntentError.notAWebAddress
        }
        await AppServices.waitUntilReady(needsBackend: false)
        guard AppServices.isReadyForAutomation else { throw AutomationIntentError.notReady }

        let page: WebPageImporter.Page
        do {
            page = try await WebPageImporter.fetch(url)
        } catch {
            throw AutomationIntentError.couldNotAdd(error.localizedDescription)
        }
        let trimmedCollection = collection?.trimmingCharacters(in: .whitespacesAndNewlines)
        let added = await KnowledgeBaseStore.shared.addDocument(
            name: page.name,
            text: page.text,
            collection: trimmedCollection?.isEmpty == false ? trimmedCollection : nil,
            webAddress: url.absoluteString
        )
        guard added > 0 else {
            throw AutomationIntentError.couldNotAdd("The embedding model isn't available right now.")
        }
        // As adding one in the app does: documents are only useful switched on.
        UserDefaults.standard.set(true, forKey: "useKnowledgeBase")
        return .result(value: page.name)
    }
}

// MARK: - Notes

struct AddNoteIntent: AppIntent {
    static var title: LocalizedStringResource = "Add Note to LocalMind"
    static var description = IntentDescription("Save a text as a note in LocalMind.", categoryName: "Notes")

    static var openAppWhenRun: Bool = true

    @Parameter(title: "Text", inputOptions: String.IntentInputOptions(multiline: true), requestValueDialog: "What should the note say?")
    var text: String

    static var parameterSummary: some ParameterSummary {
        Summary("Add \(\.$text) to LocalMind notes")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw AutomationIntentError.emptyPrompt }
        await AppServices.waitUntilReady(needsBackend: false)
        guard AppServices.isReadyForAutomation, let dataStore = AppServices.dataStore else { throw AutomationIntentError.notReady }
        let note = Note(page: WritingPage(text: text))
        dataStore.saveNote(note)
        return .result(value: note.title)
    }
}

// MARK: - Files

/// Reads the files a shortcut hands over, as the chat reads attached ones.
@MainActor
enum IntentFileReader {
    static func read(_ files: [IntentFile]) async throws -> (attachments: [ComposerAttachment], pictures: [Data]) {
        var attachments: [ComposerAttachment] = []
        var pictures: [Data] = []
        for file in files {
            try Task.checkCancellation()
            try await onDisk(file) { url in
                let type = UTType(filenameExtension: url.pathExtension)
                if type?.conforms(to: .image) == true, let image = ModelImage.picture(at: url),
                   let picture = ModelImage.jpegData(from: image) {
                    guard pictures.count < ChatMessage.maximumImages else { throw AutomationIntentError.tooManyPictures }
                    pictures.append(picture)
                } else {
                    let text = try await text(of: url, named: file.filename)
                    attachments.append(ComposerAttachment(name: file.filename, fullText: text))
                }
            }
        }
        return (attachments, pictures)
    }

    /// The text in the file; it throws, with the reason, when there is none.
    static func text(of url: URL, named name: String, keepingPages: Bool = false) async throws -> String {
        let text = await DocumentImporter.extractTextInBackground(from: url, keepingPages: true)
            .map { keepingPages ? $0 : DocumentPages.labelled($0, name: name) }
        try Task.checkCancellation()
        guard let text, case let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            throw AutomationIntentError.couldNotRead(
                name, DocumentImporter.isPasswordProtected(url) ? "It needs a password to open."
                    : DocumentImporter.isLockedBook(url) ? "It’s locked by the shop it’s from."
                    : RecordingText.isRecording(url) ? RecordingText.failureReason
                    : "LocalMind couldn’t find any text in it."
            )
        }
        // Trimming would take the marks of empty first pages with it.
        return keepingPages ? text : trimmed
    }

    /// Calls `use` with the file where it is, or with a copy when the
    /// shortcut made it itself and it's nowhere on the disk.
    static func onDisk(_ file: IntentFile, use: (URL) async throws -> Void) async throws {
        if let url = file.fileURL {
            let isScoped = url.startAccessingSecurityScopedResource()
            defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
            if FileManager.default.isReadableFile(atPath: url.path) { return try await use(url) }
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("shortcut-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // Only the last part of it: a name isn't to choose the folder.
        let name = (file.filename as NSString).lastPathComponent
        var copy = folder.appendingPathComponent(name.isEmpty || name == ".." ? "File" : name)
        if copy.pathExtension.isEmpty, let ending = file.type?.preferredFilenameExtension {
            copy.appendPathExtension(ending)
        }
        try file.data.write(to: copy)
        try await use(copy)
    }
}

struct AddFilesIntent: AppIntent {
    static var title: LocalizedStringResource = "Add Files to LocalMind"
    static var description = IntentDescription(
        "Add documents, pictures of text or recordings to your LocalMind documents, so chats can cite them.",
        categoryName: "Knowledge"
    )

    static var openAppWhenRun: Bool = true

    @Parameter(title: "Files", requestValueDialog: "Which files should I add?")
    var files: [IntentFile]

    @Parameter(
        title: "Collection",
        description: "A collection to file them in. Leave empty to add them ungrouped."
    )
    var collection: String?

    @Parameter(
        title: "Project",
        description: "Add them to this project's files, for its chats to answer from, instead of to a collection."
    )
    var project: ProjectEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("Add \(\.$files) to LocalMind documents") {
            \.$project
            \.$collection
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<[String]> {
        await AppServices.waitUntilReady(needsBackend: false)
        guard AppServices.isReadyForAutomation else { throw AutomationIntentError.notReady }
        let owner = try project?.current()
        let store = KnowledgeBaseStore.shared
        let named = collection?.trimmingCharacters(in: .whitespacesAndNewlines)
        let group = owner.map { DocumentImport.collection(for: $0, existing: store.collections) }
            ?? (named?.isEmpty == false ? named : nil)
        var added: [String] = []
        // As adding them in the app does: documents are only useful switched
        // on. A project uses its files whatever the switch says.
        defer { if !added.isEmpty, owner == nil { UserDefaults.standard.set(true, forKey: "useKnowledgeBase") } }
        // One that can't be read doesn't keep the rest out.
        var failures: [AutomationIntentError] = []
        for file in files {
            try Task.checkCancellation()
            do {
                try await IntentFileReader.onDisk(file) { url in
                    let text = try await IntentFileReader.text(of: url, named: file.filename, keepingPages: true)
                    guard await store.addDocument(
                        name: file.filename, text: text, collection: group,
                        // Not the copy of a file the shortcut made: that's gone in a moment.
                        addedFrom: file.fileURL?.path
                    ) > 0 else {
                        throw AutomationIntentError.couldNotRead(file.filename, "The embedding model isn't available right now.")
                    }
                    added.append(file.filename)
                    if let owner, let group { AppServices.dataStore?.keep(group, forOwner: owner.id) }
                }
            } catch let failure as AutomationIntentError {
                failures.append(failure)
            }
        }
        if let first = failures.first {
            throw files.count == 1 ? first : .someNotAdded(failures.compactMap(\.fileName), added: added.count, first.reason)
        }
        return .result(value: added)
    }
}

// MARK: - Projects

/// A project, as Shortcuts lists and searches them: the signed-in profile's.
nonisolated struct ProjectEntity: AppEntity, Sendable {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Project"
    static let defaultQuery = ProjectEntityQuery()

    let id: UUID
    let name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }

    /// The project as it is now. A shortcut keeps the one it was made with,
    /// which may be gone.
    @MainActor
    func current() throws -> Project {
        guard let project = AppServices.dataStore?.projectsForActiveProfile.first(where: { $0.id == id }) else {
            throw AutomationIntentError.noSuchProject
        }
        return project
    }
}

nonisolated struct ProjectEntityQuery: EntityStringQuery {
    func entities(for identifiers: [UUID]) async throws -> [ProjectEntity] {
        await Self.projects().filter { identifiers.contains($0.id) }
    }

    func entities(matching string: String) async throws -> [ProjectEntity] {
        await Self.projects().filter { $0.name.localizedStandardContains(string) }
    }

    func suggestedEntities() async throws -> [ProjectEntity] { await Self.projects() }

    private static func projects() async -> [ProjectEntity] {
        await AppServices.waitUntilReady(needsBackend: false, timeout: .seconds(5))
        return await MainActor.run {
            guard AppServices.isReadyForAutomation else { return [] }
            return (AppServices.dataStore?.projectsForActiveProfile ?? []).map { ProjectEntity(id: $0.id, name: $0.name) }
        }
    }
}

// MARK: - Custom tools

/// A custom tool, as Shortcuts lists and searches them.
nonisolated struct ToolEntity: AppEntity, Sendable {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Custom Tool"
    static let defaultQuery = ToolEntityQuery()

    /// Its name, which is what a tool goes by.
    let id: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(id)") }

    /// The tool as it is now; it may be gone, or have another name.
    @MainActor
    func current() throws -> CustomTool {
        guard let tool = AppServices.dataStore?.customTools.first(where: { $0.id == id }) else {
            throw AutomationIntentError.noSuchTool(id)
        }
        return tool
    }
}

nonisolated struct ToolEntityQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [ToolEntity] {
        await Self.tools().filter { identifiers.contains($0.id) }
    }

    func entities(matching string: String) async throws -> [ToolEntity] {
        await Self.tools().filter { $0.id.localizedStandardContains(string) }
    }

    func suggestedEntities() async throws -> [ToolEntity] { await Self.tools() }

    private static func tools() async -> [ToolEntity] {
        await AppServices.waitUntilReady(needsBackend: false, timeout: .seconds(5))
        return await MainActor.run {
            guard AppServices.isReadyForAutomation else { return [] }
            return (AppServices.dataStore?.customTools ?? []).map { ToolEntity(id: $0.id) }
        }
    }
}

// MARK: - Pipelines

/// A pipeline, as Shortcuts lists and searches them.
nonisolated struct PipelineEntity: AppEntity, Sendable {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Pipeline"
    static let defaultQuery = PipelineEntityQuery()

    let id: UUID
    let name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }

    /// The pipeline as it is now; it may be gone.
    @MainActor
    func current() throws -> AgentPipeline {
        guard let pipeline = AppServices.dataStore?.pipelines.first(where: { $0.id == id && !$0.steps.isEmpty }) else {
            throw AutomationIntentError.noSuchPipeline(name)
        }
        return pipeline
    }
}

nonisolated struct PipelineEntityQuery: EntityStringQuery {
    func entities(for identifiers: [UUID]) async throws -> [PipelineEntity] {
        await Self.pipelines().filter { identifiers.contains($0.id) }
    }

    func entities(matching string: String) async throws -> [PipelineEntity] {
        await Self.pipelines().filter { $0.name.localizedStandardContains(string) }
    }

    func suggestedEntities() async throws -> [PipelineEntity] { await Self.pipelines() }

    private static func pipelines() async -> [PipelineEntity] {
        await AppServices.waitUntilReady(needsBackend: false, timeout: .seconds(5))
        return await MainActor.run {
            guard AppServices.isReadyForAutomation else { return [] }
            return (AppServices.dataStore?.pipelines ?? []).filter { !$0.steps.isEmpty }
                .map { PipelineEntity(id: $0.id, name: $0.name) }
        }
    }
}

// MARK: - Focus

struct StartFocusIntent: AppIntent {
    static var title: LocalizedStringResource = "Start Focus Session in LocalMind"
    static var description = IntentDescription(
        "Start the Focus Timer. The menu bar shows the minutes left, and a notification says when it's over.",
        categoryName: "Focus"
    )

    /// Not brought to the front: the point is to get on with something else.
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Minutes", default: 25, inclusiveRange: (1, 180))
    var minutes: Int

    @Parameter(title: "Goal", description: "What you'll work on. It's kept with the session.")
    var goal: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Focus for \(\.$minutes) minutes") {
            \.$goal
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        await AppServices.waitUntilReady(needsBackend: false)
        guard AppServices.isReadyForAutomation, let dataStore = AppServices.dataStore else {
            throw AutomationIntentError.notReady
        }
        let focus = FocusTimerModel.shared
        // One already going is kept as far as it got, as Stop keeps it.
        focus.finish(completed: false)
        focus.start(
            minutes: minutes, goal: (goal ?? "").trimmingCharacters(in: .whitespacesAndNewlines), dataStore: dataStore
        )
        return .result(dialog: "\(minutes) minutes, starting now.")
    }
}

// MARK: - Open a chat

/// A chat, as Shortcuts lists and searches them: the signed-in profile's.
nonisolated struct ConversationEntity: AppEntity, Sendable {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Chat"
    static let defaultQuery = ConversationEntityQuery()

    let id: UUID
    let title: String
    let lastActive: Date

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(title)",
            subtitle: "\(lastActive.formatted(.relative(presentation: .named)))"
        )
    }
}

nonisolated struct ConversationEntityQuery: EntityStringQuery {
    func entities(for identifiers: [UUID]) async throws -> [ConversationEntity] {
        let wanted = Set(identifiers)
        return await Self.chats().filter { wanted.contains($0.id) }
    }

    /// Every word typed, in any order, as the ⌘T picker matches them.
    func entities(matching string: String) async throws -> [ConversationEntity] {
        let words = string.split(whereSeparator: \.isWhitespace).map(String.init)
        return await Self.chats().filter { chat in
            words.allSatisfy { chat.title.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }

    /// The most recent, as the sidebar lists them.
    func suggestedEntities() async throws -> [ConversationEntity] {
        Array(await Self.chats().prefix(30))
    }

    /// Shortcuts looks a saved chat up before the action runs, which can be
    /// while the app is still starting.
    private static func chats() async -> [ConversationEntity] {
        await AppServices.waitUntilReady(needsBackend: false, timeout: .seconds(5))
        return await MainActor.run {
            guard AppServices.isReadyForAutomation else { return [] }
            return (AppServices.dataStore?.conversationsForActiveProfile(includeArchived: true) ?? [])
                // Shortcuts keeps the names it's given; a temporary chat's
                // is to go when the chat does.
                .filter { !$0.isTemporary }
                .map { ConversationEntity(id: $0.id, title: $0.title, lastActive: $0.updatedAt) }
        }
    }
}

struct OpenConversationIntent: AppIntent {
    static var title: LocalizedStringResource = "Open LocalMind Chat"
    static var description = IntentDescription(
        "Open one of your LocalMind chats, to carry on with it.",
        categoryName: "Chat"
    )

    static var openAppWhenRun: Bool = true

    @Parameter(title: "Chat", requestValueDialog: "Which chat?")
    var conversation: ConversationEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Open \(\.$conversation)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        await AppServices.waitUntilReady(needsBackend: false)
        guard AppServices.isReadyForAutomation, let dataStore = AppServices.dataStore else {
            throw AutomationIntentError.notReady
        }
        guard dataStore.belongsToActiveProfile(conversation.id) else {
            throw AutomationIntentError.noSuchChat
        }
        // With no window open, the next one to open shows it.
        if FrontWindow.token == nil { FrontWindow.pendingConversationID = conversation.id }
        NotificationCenter.default.post(name: .openConversation, object: conversation.id)
        return .result()
    }
}

// MARK: - Start a new conversation

struct NewConversationIntent: AppIntent {
    static var title: LocalizedStringResource = "New LocalMind Chat"
    static var description = IntentDescription(
        "Open LocalMind with a fresh, empty conversation.",
        categoryName: "Chat"
    )

    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        await AppServices.waitUntilReady(needsBackend: false)
        guard AppServices.isReadyForAutomation else { throw AutomationIntentError.notReady }
        FrontWindow.requestNewChat()
        return .result()
    }
}

// MARK: - Errors

enum AutomationIntentError: Error, CustomLocalizedStringResourceConvertible {
    case notReady
    case emptyPrompt
    case notAWebAddress
    case couldNotAdd(String)
    case couldNotRead(String, String)
    case someNotAdded([String], added: Int, String)
    case tooManyPictures
    case noSuchChat
    case noSuchProject
    case noSuchTool(String)
    case noSuchPipeline(String)

    /// The file that couldn't be read, and why.
    var fileName: String? { if case .couldNotRead(let name, _) = self { name } else { nil } }
    var reason: String { if case .couldNotRead(_, let reason) = self { reason } else { "" } }

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .notReady:
            return "LocalMind isn't ready yet — open it and sign in, then try again."
        case .emptyPrompt:
            return "The prompt was empty."
        case .notAWebAddress:
            return "That isn't a web page address. Give it an http or https link."
        case .couldNotAdd(let reason):
            return "The page couldn't be added. \(reason)"
        case .couldNotRead(let name, let reason):
            return "“\(name)” couldn't be read. \(reason)"
        case .someNotAdded(let names, let added, let reason):
            return "\(added) added, but not \(names.map { "“\($0)”" }.formatted(.list(type: .and))). \(reason)"
        case .tooManyPictures:
            return "One question takes up to \(ChatMessage.maximumImages) pictures."
        case .noSuchChat:
            return "That chat isn't in LocalMind any more, or belongs to another profile."
        case .noSuchProject:
            return "That project isn't in LocalMind any more, or belongs to another profile."
        case .noSuchTool(let name):
            return "There's no custom tool named “\(name)” in LocalMind any more."
        case .noSuchPipeline(let name):
            return "The pipeline “\(name)” isn't in LocalMind any more, or has no steps."
        }
    }
}

// MARK: - Shortcuts gallery

/// Surfaces the intents in the Shortcuts app and Spotlight with spoken
/// phrases. `applicationName` resolves to the app's name, so the phrases read
/// naturally without hard-coding it.
struct LocalMindShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AskLocalMindIntent(),
            phrases: [
                "Ask \(.applicationName)",
                "Ask \(.applicationName) a question",
                "Question for \(.applicationName)"
            ],
            shortTitle: "Ask LocalMind",
            systemImageName: "brain.head.profile"
        )
        AppShortcut(
            intent: SearchKnowledgeBaseIntent(),
            phrases: [
                "Search \(.applicationName) documents",
                "Search my documents in \(.applicationName)"
            ],
            shortTitle: "Search Documents",
            systemImageName: "doc.text.magnifyingglass"
        )
        AppShortcut(
            intent: AddWebPageIntent(),
            phrases: [
                "Add a web page to \(.applicationName)",
                "Save this page to \(.applicationName)"
            ],
            shortTitle: "Add Web Page",
            systemImageName: "globe"
        )
        AppShortcut(
            intent: AddFilesIntent(),
            phrases: [
                "Add files to \(.applicationName)",
                "Add documents to \(.applicationName)"
            ],
            shortTitle: "Add Files",
            systemImageName: "doc.badge.plus"
        )
        AppShortcut(
            intent: NewConversationIntent(),
            phrases: [
                "New chat in \(.applicationName)",
                "Start a new \(.applicationName) chat"
            ],
            shortTitle: "New Chat",
            systemImageName: "square.and.pencil"
        )
        AppShortcut(
            intent: OpenConversationIntent(),
            phrases: [
                "Open a chat in \(.applicationName)",
                "Open a \(.applicationName) chat"
            ],
            shortTitle: "Open Chat",
            systemImageName: "bubble.left.and.bubble.right"
        )
        AppShortcut(
            intent: AddNoteIntent(),
            phrases: [
                "Add a note to \(.applicationName)",
                "New note in \(.applicationName)"
            ],
            shortTitle: "Add Note",
            systemImageName: "note.text"
        )
        AppShortcut(
            intent: StartFocusIntent(),
            phrases: [
                "Start a focus session in \(.applicationName)",
                "Focus with \(.applicationName)"
            ],
            shortTitle: "Start Focus Session",
            systemImageName: "timer"
        )
    }
}
