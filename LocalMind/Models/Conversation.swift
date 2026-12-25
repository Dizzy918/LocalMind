//
//  Conversation.swift
//  LocalMind
//
//  Created by Radoslav Slavov on 20.06.26.
//

import Foundation

nonisolated enum ToolType: String, Codable, Sendable, CaseIterable {
    // The core default tool
    case chat = "Chat"

    var icon: String {
        switch self {
        case .chat: return "bubble.left.and.text.bubble.right"
        }
    }

    var displayName: String { rawValue }

    /// Default emoji for this tool type (used as fallback when AI hasn't assigned one)
    var emoji: String {
        switch self {
        case .chat: return "💬"
        }
    }
    
    // Custom decoder prevents crashes when loading old files containing 
    // removed tools (like "Summarizer"), gracefully converting them to standard Chat.
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let rawValue = try container.decode(String.self)
        self = ToolType(rawValue: rawValue) ?? .chat
    }
}

/// A saved-off version of a conversation's message list, captured the moment
/// the user forked it (by editing a message or regenerating). Lets them get
/// back a path that would otherwise have been discarded.
nonisolated struct ConversationBranch: Identifiable, Codable, Sendable {
    let id: UUID
    let createdAt: Date
    var label: String
    var messages: [ChatMessage]

    init(id: UUID = UUID(), createdAt: Date = Date(), label: String, messages: [ChatMessage]) {
        self.id = id
        self.createdAt = createdAt
        self.label = label
        self.messages = messages
    }

    /// The message that tells this version from the chat as it is now: the
    /// first that isn't the same. Its last is often much like the chat's.
    func tellingMessage(besides current: [ChatMessage]) -> ChatMessage? {
        for (index, message) in messages.enumerated()
        where index >= current.count || current[index].content != message.content {
            return message
        }
        return messages.last
    }
}

nonisolated struct Conversation: Identifiable, Codable, Sendable {
    let id: UUID
    var title: String
    var messages: [ChatMessage]
    let toolType: ToolType
    var customToolID: String?    // Used if toolType == .chat but it's a custom tool
    var emoji: String?           // AI-generated topic emoji for easy recognition
    var isPinned: Bool           // Pinned conversations float to the top of the sidebar
    var isArchived: Bool         // Archived conversations are hidden by default
    var systemPromptOverride: String?  // Per-conversation prompt; nil falls back to the global default
    var modelOverride: String?         // Per-conversation model id; nil = use the globally selected model
    var temperatureOverride: Double?   // Per-conversation temperature; nil = use the global parameter
    var thinksFirstOverride: Bool?     // Whether the model thinks before answering here; nil = as in Settings
    var thinksBrieflyOverride: Bool?   // Whether only for a short while; nil = as in Settings
    var agentID: UUID?                 // Assigned agent persona; nil = the default assistant
    var autoRouteAgent: Bool = false   // Auto-pick the best agent for each message (overrides agentID)
    var projectID: UUID?               // Owning project (workspace); nil = loose conversation
    var contextSummary: String?        // Rolling summary of messages that no longer fit the context window
    var summarizedMessageCount: Int = 0 // How many leading messages contextSummary covers
    var branches: [ConversationBranch] = []  // Earlier versions, saved when the user edits/regenerates
    var profileID: UUID?               // Owning profile. nil = orphan (pre-profiles legacy data).
    /// Free-form labels for organising loose chats without forcing them into a
    /// project. Stored lowercased and de-duplicated via `setTags`.
    var tags: [String] = []
    /// The text worked on beside the chat.
    var page: WritingPage?
    /// A chat that's never written to disk nor remembered, and is gone when
    /// the app quits. Not in the coding keys: one that is saved isn't this.
    var isTemporary: Bool = false
    let createdAt: Date
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        title: String = "New Conversation",
        messages: [ChatMessage] = [],
        toolType: ToolType = .chat,
        customToolID: String? = nil,
        emoji: String? = nil,
        isPinned: Bool = false,
        isArchived: Bool = false,
        systemPromptOverride: String? = nil,
        modelOverride: String? = nil,
        temperatureOverride: Double? = nil,
        agentID: UUID? = nil,
        projectID: UUID? = nil,
        profileID: UUID? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.messages = messages
        self.toolType = toolType
        self.customToolID = customToolID
        self.emoji = emoji
        self.isPinned = isPinned
        self.isArchived = isArchived
        self.systemPromptOverride = systemPromptOverride
        self.modelOverride = modelOverride
        self.temperatureOverride = temperatureOverride
        self.agentID = agentID
        self.projectID = projectID
        self.profileID = profileID
        self.createdAt = createdAt
        self.updatedAt = createdAt
    }

    // Backward-compatible decoding — old files won't have isPinned/isArchived/profileID.
    enum CodingKeys: String, CodingKey {
        case id, title, messages, toolType, customToolID, emoji
        case isPinned, isArchived, systemPromptOverride, profileID, createdAt, updatedAt
        case modelOverride, temperatureOverride, thinksFirstOverride, thinksBrieflyOverride, branches, agentID, autoRouteAgent
        case contextSummary, summarizedMessageCount, projectID, tags, page
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.title = try c.decode(String.self, forKey: .title)
        self.messages = try c.decode([ChatMessage].self, forKey: .messages)
        self.toolType = try c.decode(ToolType.self, forKey: .toolType)
        self.customToolID = try c.decodeIfPresent(String.self, forKey: .customToolID)
        self.emoji = try c.decodeIfPresent(String.self, forKey: .emoji)
        self.isPinned = try c.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        self.isArchived = try c.decodeIfPresent(Bool.self, forKey: .isArchived) ?? false
        self.systemPromptOverride = try c.decodeIfPresent(String.self, forKey: .systemPromptOverride)
        self.modelOverride = try c.decodeIfPresent(String.self, forKey: .modelOverride)
        self.temperatureOverride = try c.decodeIfPresent(Double.self, forKey: .temperatureOverride)
        self.thinksFirstOverride = try c.decodeIfPresent(Bool.self, forKey: .thinksFirstOverride)
        self.thinksBrieflyOverride = try c.decodeIfPresent(Bool.self, forKey: .thinksBrieflyOverride)
        self.agentID = try c.decodeIfPresent(UUID.self, forKey: .agentID)
        self.autoRouteAgent = try c.decodeIfPresent(Bool.self, forKey: .autoRouteAgent) ?? false
        self.contextSummary = try c.decodeIfPresent(String.self, forKey: .contextSummary)
        self.summarizedMessageCount = try c.decodeIfPresent(Int.self, forKey: .summarizedMessageCount) ?? 0
        self.projectID = try c.decodeIfPresent(UUID.self, forKey: .projectID)
        self.branches = try c.decodeIfPresent([ConversationBranch].self, forKey: .branches) ?? []
        self.profileID = try c.decodeIfPresent(UUID.self, forKey: .profileID)
        self.tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        self.page = try c.decodeIfPresent(WritingPage.self, forKey: .page)
        self.createdAt = try c.decode(Date.self, forKey: .createdAt)
        self.updatedAt = try c.decode(Date.self, forKey: .updatedAt)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(messages, forKey: .messages)
        try c.encode(toolType, forKey: .toolType)
        try c.encodeIfPresent(customToolID, forKey: .customToolID)
        try c.encodeIfPresent(emoji, forKey: .emoji)
        try c.encode(isPinned, forKey: .isPinned)
        try c.encode(isArchived, forKey: .isArchived)
        try c.encodeIfPresent(systemPromptOverride, forKey: .systemPromptOverride)
        try c.encodeIfPresent(modelOverride, forKey: .modelOverride)
        try c.encodeIfPresent(temperatureOverride, forKey: .temperatureOverride)
        try c.encodeIfPresent(thinksFirstOverride, forKey: .thinksFirstOverride)
        try c.encodeIfPresent(thinksBrieflyOverride, forKey: .thinksBrieflyOverride)
        try c.encodeIfPresent(agentID, forKey: .agentID)
        if autoRouteAgent { try c.encode(autoRouteAgent, forKey: .autoRouteAgent) }
        try c.encodeIfPresent(contextSummary, forKey: .contextSummary)
        if summarizedMessageCount > 0 { try c.encode(summarizedMessageCount, forKey: .summarizedMessageCount) }
        try c.encodeIfPresent(projectID, forKey: .projectID)
        if !branches.isEmpty { try c.encode(branches, forKey: .branches) }
        if !tags.isEmpty { try c.encode(tags, forKey: .tags) }
        try c.encodeIfPresent(page, forKey: .page)
        try c.encodeIfPresent(profileID, forKey: .profileID)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(updatedAt, forKey: .updatedAt)
    }

    /// Returns the conversation's emoji, falling back to the tool type's default
    var displayEmoji: String {
        emoji ?? toolType.emoji
    }

    /// True when the first `count` messages of both lists are the same
    /// messages with the same text — i.e. a summary of that stretch still
    /// describes it.
    static func sharePrefix(_ old: [ChatMessage], _ new: [ChatMessage], count: Int) -> Bool {
        guard count > 0 else { return true }
        guard old.count >= count, new.count >= count else { return false }
        for i in 0..<count where old[i].id != new[i].id || old[i].content != new[i].content {
            return false
        }
        return true
    }

    /// Auto-generate title from first user message
    mutating func updateTitleIfNeeded() {
        guard title == "New Conversation",
              let firstUserMessage = messages.first(where: { $0.role == .user }),
              let provisional = Self.provisionalTitle(from: firstUserMessage.content) else { return }
        title = provisional
    }

    /// A name typed for a chat, on one line; nil if it's blank.
    static func chosenName(_ input: String) -> String? {
        let name = input
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return name.isEmpty ? nil : name
    }

    /// "Trip copy", then "Trip copy 2" for a copy of that; it was
    /// "Trip copy copy".
    nonisolated static func copyTitle(for title: String) -> String {
        guard let mark = title.range(of: #" copy( \d{1,4})?$"#, options: .regularExpression) else { return title + " copy" }
        let number = Int(title[mark].split(separator: " ").last ?? "") ?? 1
        return "\(title[..<mark.lowerBound]) copy \(number + 1)"
    }

    /// A new chat holding this one's messages — all of them, or those up to
    /// and including `messageID` — with the same agent, model, prompt, tags
    /// and project, so a conversation can go two ways without losing either.
    /// Earlier versions kept from edits stay behind, and the copy isn't
    /// pinned or archived. The rolling summary goes along only when every
    /// message it stands in for does.
    func copy(through messageID: UUID? = nil, now: Date = Date()) -> Conversation {
        var kept = messages
        if let messageID, let index = messages.firstIndex(where: { $0.id == messageID }) {
            kept = Array(messages[...index])
        }
        var copy = Conversation(
            title: Self.copyTitle(for: title),
            messages: kept,
            toolType: toolType,
            customToolID: customToolID,
            emoji: emoji,
            systemPromptOverride: systemPromptOverride,
            modelOverride: modelOverride,
            temperatureOverride: temperatureOverride,
            agentID: agentID,
            projectID: projectID,
            profileID: profileID,
            createdAt: now
        )
        copy.thinksFirstOverride = thinksFirstOverride
        copy.thinksBrieflyOverride = thinksBrieflyOverride
        copy.autoRouteAgent = autoRouteAgent
        copy.tags = tags
        copy.isTemporary = isTemporary
        if summarizedMessageCount > 0, summarizedMessageCount <= kept.count {
            copy.contextSummary = contextSummary
            copy.summarizedMessageCount = summarizedMessageCount
        }
        return copy
    }

    /// The messages that open a new day in a chat that spans several, each
    /// with that day's heading — Today, Yesterday, a weekday this past week,
    /// else the date. None when the whole chat is from one day.
    static func dayDividers(in messages: [ChatMessage], now: Date = Date(), calendar: Calendar = .current) -> [UUID: String] {
        var dividers: [UUID: String] = [:]
        var previousDay: Date?
        for message in messages where message.role == .user || message.role == .assistant {
            let day = calendar.startOfDay(for: message.timestamp)
            guard day != previousDay else { continue }
            previousDay = day
            dividers[message.id] = dayHeading(for: message.timestamp, now: now, calendar: calendar)
        }
        return dividers.count > 1 ? dividers : [:]
    }

    static func dayHeading(for date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date),
                                           to: calendar.startOfDay(for: now)).day ?? 0
        if days <= 0 { return "Today" }
        if days == 1 { return "Yesterday" }
        let style = Date.FormatStyle(locale: calendar.locale ?? .current, calendar: calendar, timeZone: calendar.timeZone)
        if days < 7 { return date.formatted(style.weekday(.wide)) }
        if calendar.isDate(date, equalTo: now, toGranularity: .year) {
            return date.formatted(style.weekday(.wide).day().month(.wide))
        }
        return date.formatted(style.weekday(.wide).day().month(.wide).year())
    }

    /// The heading a chat is listed under in the sidebar: Pinned, then by
    /// when it was last active — Today, Yesterday, Previous 7 Days, Previous
    /// 30 Days, then its month this year and its year before that.
    static func listGroup(lastActive date: Date, isPinned: Bool, now: Date = Date(), calendar: Calendar = .current) -> String {
        ListGrouper(now: now, calendar: calendar).group(lastActive: date, isPinned: isPinned)
    }

    /// `listGroup` for a whole list: the day boundaries are worked out once,
    /// so each chat costs a few comparisons. The sidebar is drawn again with
    /// every word of an answer coming in.
    nonisolated struct ListGrouper {
        private let calendar: Calendar
        private let today: Date
        private let yesterday: Date
        private let weekAgo: Date
        private let monthAgo: Date
        private let thisYear: Date

        init(now: Date = Date(), calendar: Calendar = .current) {
            self.calendar = calendar
            today = calendar.startOfDay(for: now)
            yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today
            weekAgo = calendar.date(byAdding: .day, value: -6, to: today) ?? today
            monthAgo = calendar.date(byAdding: .day, value: -29, to: today) ?? today
            thisYear = calendar.dateInterval(of: .year, for: now)?.start ?? today
        }

        func group(lastActive date: Date, isPinned: Bool) -> String {
            if isPinned { return "Pinned" }
            if date >= today { return "Today" }
            if date >= yesterday { return "Yesterday" }
            if date >= weekAgo { return "Previous 7 Days" }
            if date >= monthAgo { return "Previous 30 Days" }
            if date >= thisYear {
                return calendar.standaloneMonthSymbols[calendar.component(.month, from: date) - 1]
            }
            return String(calendar.component(.year, from: date))
        }
    }

    /// Whether `title` is one LocalMind put there (the default, or the start
    /// of the first message) rather than a name the user chose.
    static func isStandInTitle(_ title: String, firstMessage: String) -> Bool {
        title == "New Conversation" || title == provisionalTitle(from: firstMessage)
    }

    /// A title to show until a better one is generated: the start of the
    /// first message, on one line — a message that opened with a blank line
    /// or spanned several made a title that started empty or broke across
    /// lines. nil when there's no text. A message that's only attached
    /// files is named after them, not after "📄" and a fence of their text.
    static func provisionalTitle(from text: String) -> String? {
        let parts = ComposerAttachment.split(text)
        let source = parts.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? parts.attachments.map(\.name).joined(separator: ", ")
            : parts.text
        let flattened = PageAddresses.shortening(source)
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !flattened.isEmpty else { return nil }
        return String(flattened.prefix(50)) + (flattened.count > 50 ? "..." : "")
    }
}

/// A link that opens a chat, for keeping one at hand in Notes, a reminder or
/// another app: localmind://open?id=… Opening it only shows the chat; links
/// in answers still never open (see MarkdownHTML.isOpenableLink).
nonisolated enum ConversationLink {
    static func url(for id: UUID) -> URL {
        var components = URLComponents()
        components.scheme = "localmind"
        components.host = "open"
        components.queryItems = [URLQueryItem(name: "id", value: id.uuidString)]
        return components.url ?? URL(string: "localmind://open")!
    }

    /// The chat a localmind://open link names; nil for any other link.
    static func conversationID(from url: URL) -> UUID? {
        guard url.scheme?.lowercased() == "localmind", url.host?.lowercased() == "open" else { return nil }
        let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "id" }?.value
        return id.flatMap(UUID.init(uuidString:))
    }
}
