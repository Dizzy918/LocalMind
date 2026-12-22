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
import Foundation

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
        description: "Name of an agent to answer as. Leave empty for the default assistant."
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

    static var parameterSummary: some ParameterSummary {
        Summary("Ask LocalMind \(\.$prompt)") {
            \.$conversation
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
        let answer = try await generation.generateForAutomation(
            prompt: trimmed,
            agentName: agentName,
            keepInHistory: keepInHistory,
            continuing: conversation?.id
        )
        // What Siri shows or reads out is always plain: it would say the
        // asterisks.
        let plain = MarkdownPlainText.convert(answer)
        return .result(value: plainText ? plain : answer, dialog: IntentDialog(stringLiteral: plain))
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

    static var parameterSummary: some ParameterSummary {
        Summary("Search LocalMind documents for \(\.$query)") {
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

        let hits = await KnowledgeBaseStore.shared.retrieve(trimmed, topK: limit)
        // Each passage names its document so the result is usable on its own
        // once it's out of the app and in a note or a message.
        let passages = hits.map { "\($0.documentName): \($0.text)" }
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
    case noSuchChat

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
        case .noSuchChat:
            return "That chat isn't in LocalMind any more, or belongs to another profile."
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
    }
}
