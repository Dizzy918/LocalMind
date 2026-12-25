//
//  ChatMessage.swift
//  LocalAIHelper
//
//  Created by Radoslav Slavov on 20.06.26.
//

import Foundation

nonisolated enum MessageRole: String, Codable, Sendable {
    case user
    case assistant
    case system
    /// A tool's result, fed back to the model so it can answer using the
    /// output. Only used inside a single generation's working message list —
    /// tool turns are never persisted into a conversation's history.
    case tool
}

/// A tool the model ran while producing an answer, kept on the message so the
/// transcript survives a relaunch. MCPService's audit log covers the same
/// ground but is session-only and lives in Settings — this is what the chat
/// itself can show, in context, next to the answer the tool produced.
nonisolated struct ToolRun: Codable, Identifiable, Sendable {
    let id: UUID
    let name: String
    /// Arguments exactly as the model emitted them (a JSON string).
    let arguments: String
    let result: String
    let isError: Bool
    /// Wall-clock time the call took, when measured.
    let seconds: Double?
    /// Pictures it returned, such as a screenshot.
    let pictures: [Data]?

    init(
        id: UUID = UUID(),
        name: String,
        arguments: String,
        result: String,
        isError: Bool = false,
        seconds: Double? = nil,
        pictures: [Data] = []
    ) {
        self.pictures = pictures.isEmpty ? nil : pictures
        self.id = id
        self.name = name
        self.arguments = arguments
        self.result = result
        self.isError = isError
        self.seconds = seconds
    }

    /// Arguments pretty-printed for display, falling back to the raw string
    /// when the model emitted something that isn't valid JSON.
    var formattedArguments: String {
        guard let data = arguments.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) else { return arguments }
        // Code on one line, its line breaks written "\\n", can't be read.
        if name == CodeRunner.toolName, let code = (object as? [String: Any])?["code"] as? String { return code }
        guard
              let pretty = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]),
              let text = String(data: pretty, encoding: .utf8) else {
            return arguments
        }
        return text
    }
}

/// A knowledge-base passage an answer was grounded in (RAG citation).
nonisolated struct MessageSource: Codable, Identifiable, Sendable {
    let id: UUID
    let documentName: String
    let snippet: String
    /// The page a web document came from, so the citation can open it.
    var webAddress: String?
    /// These three are missing in answers from before they were kept.
    var documentID: UUID?
    /// The page of a PDF the passage is on.
    var page: Int?
    /// All of the passage; `snippet` is how it starts.
    var passage: String?

    init(
        id: UUID = UUID(), documentName: String, snippet: String, webAddress: String? = nil,
        documentID: UUID? = nil, page: Int? = nil, passage: String? = nil
    ) {
        self.id = id
        self.documentName = documentName
        self.snippet = snippet
        self.webAddress = webAddress
        self.documentID = documentID
        self.page = page
        self.passage = passage
    }
}

/// What an answer came with besides its text: who wrote it, its reasoning,
/// its sources and tools, and how long it took.
nonisolated struct AnswerDetails: Codable, Sendable {
    var reasoning: String?
    var sources: [MessageSource]?
    var figures: [String]?
    var toolRuns: [ToolRun]?
    var agentName: String?
    var agentEmoji: String?
    var modelUsed: String?
    var generationSeconds: Double?
    var tokensPerSecond: Double?
    var promptTokens: Int?
    var completionTokens: Int?
    var stoppedAtLengthLimit: Bool?
}

/// One of the versions of an answer. `details` is nil when it isn't known,
/// as for versions saved before it was kept.
nonisolated struct AnswerVersion: Sendable {
    var content: String
    var details: AnswerDetails?
}

nonisolated struct ChatMessage: Identifiable, Codable, Sendable {
    let id: UUID
    let role: MessageRole
    var content: String
    var imageData: Data? // Added to support Vision models
    /// The pictures after the first, for a message with several. Apart from
    /// it so chats saved before there could be more read as they did.
    var moreImages: [Data]?
    var attachedFileName: String? // e.g. "report.pdf"
    var attachedFileContent: String? // The extracted text from the file, sent to the AI
    let timestamp: Date

    /// Knowledge-base passages this answer cited (RAG). nil/empty = none.
    var sources: [MessageSource]?
    /// What LocalMind worked out for the question: "15% of 80 = 12".
    var figures: [String]?
    /// Alternative generations for this turn. When present, `content` mirrors
    /// `variants[activeVariantIndex]`; nil/≤1 means a single answer.
    var variants: [String]?
    var activeVariantIndex: Int?
    /// What each of `variants` came with, at the same positions. Only the
    /// text used to be kept, so switching versions showed one model's answer
    /// under another's name, reasoning, sources and speed.
    var variantDetails: [AnswerDetails?]?

    // Attribution: which persona/model produced an assistant message. Shown
    // as a small caption on the bubble so multi-agent chats stay legible.
    var agentName: String?
    var agentEmoji: String?
    var modelUsed: String?

    /// The model's chain-of-thought (<think> blocks), kept separate from the
    /// answer and shown in a collapsed disclosure. nil = no reasoning emitted.
    var reasoning: String?

    /// Tool calls the model requested on this assistant turn. Populated only on
    /// the ephemeral assistant messages the tool loop feeds back to the model;
    /// never set on persisted messages.
    var toolCalls: [AIToolCall]?
    /// Tools that ran while producing this answer, with their results. Persisted
    /// — this is the durable transcript the bubble renders.
    var toolRuns: [ToolRun]?
    /// For `.tool` messages, the id of the tool call this result answers, so
    /// OpenAI-compatible servers can correlate result → call.
    var toolCallID: String?
    /// Kept in File → Bookmarks; nil when it isn't.
    var isBookmarked: Bool?
    /// Set on a question whose files or documents are read to the end.
    var wholeReading: WholeReading?
    /// Set on a question that's answered with a report, section by section.
    var report: ReportRequest?

    // Performance stats for assistant messages.
    var generationSeconds: Double?
    var tokensPerSecond: Double?
    /// Token counts as reported by the backend. nil means the backend didn't
    /// say, and any displayed count is TokenEstimator's approximation.
    var promptTokens: Int?
    var completionTokens: Int?
    /// The answer was cut off by the response length limit (nil: it wasn't,
    /// or the backend didn't say).
    var stoppedAtLengthLimit: Bool?

    /// Whether the stats came from the backend rather than being estimated —
    /// lets the UI avoid presenting a guess as though it were measured.
    var hasMeasuredTokens: Bool { completionTokens != nil }

    /// A notice LocalMind wrote where an answer should be ("⚠️ Couldn't
    /// reach Ollama…"). It's for the user: sent back to the model as one of
    /// its own turns, the model would read that it had been offline, and
    /// apologize for it. A model's own answer names its model.
    var isFailureNotice: Bool {
        role == .assistant && modelUsed == nil && content.hasPrefix("⚠️")
    }

    /// Whether both would be drawn the same.
    func looksLike(_ other: ChatMessage) -> Bool {
        id == other.id && content == other.content && timestamp == other.timestamp && reasoning == other.reasoning
            && modelUsed == other.modelUsed && agentName == other.agentName && agentEmoji == other.agentEmoji
            && isBookmarked == other.isBookmarked && figures == other.figures
            && activeVariantIndex == other.activeVariantIndex && variants?.count == other.variants?.count
            && sources?.map(\.id) == other.sources?.map(\.id) && toolRuns?.map(\.id) == other.toolRuns?.map(\.id)
            && tokensPerSecond == other.tokensPerSecond && completionTokens == other.completionTokens
            && stoppedAtLengthLimit == other.stoppedAtLengthLimit
            && imageData?.count == other.imageData?.count && moreImages?.count == other.moreImages?.count
            && attachedFileName == other.attachedFileName
    }

    /// Ends an answer the user stopped, so the chat shows it was cut short.
    static let stoppedMarker = "\n\n*[Generation stopped]*"

    /// An answer the user stopped before it finished.
    var wasStopped: Bool { role == .assistant && content.hasSuffix(Self.stoppedMarker) }

    /// Whether this is an answer that has just come in whole, and so one to
    /// read aloud. Pressing Stop read out what there was, a failure read out
    /// its error, and undoing a deletion or restoring a version read out an
    /// old answer.
    func isNewAnswer(at now: Date = Date()) -> Bool {
        role == .assistant && !isFailureNotice && !wasStopped && abs(now.timeIntervalSince(timestamp)) < 10
    }

    /// This answer with `answer` added as its newest version and shown; the
    /// earlier ones stay a click away in the ‹ › navigator. The stats and
    /// model were the replaced answer's.
    func addingVersion(_ answer: String, details: AnswerDetails) -> ChatMessage {
        var message = addingVersion(answer, reasoning: details.reasoning, model: details.modelUsed)
        message.sources = details.sources
        message.figures = details.figures
        message.toolRuns = details.toolRuns
        return message
    }

    func addingVersion(_ answer: String, reasoning: String?, model: String?) -> ChatMessage {
        let earlier = versions
        var message = self
        message.content = answer
        message.reasoning = reasoning
        message.modelUsed = model
        message.tokensPerSecond = nil
        message.generationSeconds = nil
        message.promptTokens = nil
        message.completionTokens = nil
        message.stoppedAtLengthLimit = nil
        message.addEarlierVersions(earlier)
        return message
    }

    /// What this message came with, for keeping beside its text.
    var details: AnswerDetails {
        get {
            AnswerDetails(
                reasoning: reasoning, sources: sources, figures: figures, toolRuns: toolRuns,
                agentName: agentName, agentEmoji: agentEmoji, modelUsed: modelUsed,
                generationSeconds: generationSeconds, tokensPerSecond: tokensPerSecond,
                promptTokens: promptTokens, completionTokens: completionTokens,
                stoppedAtLengthLimit: stoppedAtLengthLimit
            )
        }
        set {
            reasoning = newValue.reasoning
            sources = newValue.sources
            figures = newValue.figures
            toolRuns = newValue.toolRuns
            agentName = newValue.agentName
            agentEmoji = newValue.agentEmoji
            modelUsed = newValue.modelUsed
            generationSeconds = newValue.generationSeconds
            tokensPerSecond = newValue.tokensPerSecond
            promptTokens = newValue.promptTokens
            completionTokens = newValue.completionTokens
            stoppedAtLengthLimit = newValue.stoppedAtLengthLimit
        }
    }

    /// Every version of this answer; just the one when it has no others.
    var versions: [AnswerVersion] {
        guard let variants, !variants.isEmpty else {
            return [AnswerVersion(content: content, details: details)]
        }
        let shown = activeVariantIndex ?? 0
        return variants.enumerated().map { index, text in
            // The one showing is described by the message itself.
            if index == shown { return AnswerVersion(content: text, details: details) }
            guard let kept = variantDetails, kept.indices.contains(index) else {
                return AnswerVersion(content: text, details: nil)
            }
            return AnswerVersion(content: text, details: kept[index])
        }
    }

    /// Makes `versions` this answer's, showing the one at `index`.
    private mutating func setVersions(_ versions: [AnswerVersion], showing index: Int) {
        guard versions.indices.contains(index) else { return }
        variants = versions.map(\.content)
        variantDetails = versions.map(\.details)
        activeVariantIndex = index
        content = versions[index].content
        // Unknown: say nothing about its model or sources rather than
        // repeat another version's. The agent is the turn's.
        details = versions[index].details
            ?? AnswerDetails(agentName: agentName, agentEmoji: agentEmoji)
    }

    /// Shows the version at `index`, with what it came with.
    mutating func showVersion(at index: Int) {
        setVersions(versions, showing: index)
    }

    /// Puts `earlier` before this answer, which stays the one showing.
    mutating func addEarlierVersions(_ earlier: [AnswerVersion]) {
        guard !earlier.isEmpty else { return }
        setVersions(earlier + [AnswerVersion(content: content, details: details)], showing: earlier.count)
    }

    /// The newest of `versions` as an answer, the others kept beside it.
    static func answer(from versions: [AnswerVersion]) -> ChatMessage? {
        guard let newest = versions.last else { return nil }
        var message = ChatMessage(role: .assistant, content: newest.content)
        if let details = newest.details { message.details = details }
        message.addEarlierVersions(Array(versions.dropLast()))
        return message
    }

    /// The answer as the user rewrote it, kept as a new version so the
    /// model's own stays one click away. nil when nothing changed. The
    /// editor leaves out a stopped answer's marker, so that's no change.
    func editedAnswer(_ text: String) -> ChatMessage? {
        let edited = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !edited.isEmpty,
              edited != forModel.content.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        return addingVersion(edited, reasoning: reasoning, model: modelUsed)
    }

    /// The versions a new try at this answer keeps beside the new one: all
    /// of them, or for a failure notice those other than the failure, which
    /// isn't an answer to switch back to. nil when nothing is left.
    var versionsToKeep: [AnswerVersion]? {
        guard isFailureNotice else { return versions }
        var kept = versions
        guard variants != nil, let index = activeVariantIndex, kept.indices.contains(index) else { return nil }
        kept.remove(at: index)
        return kept.isEmpty ? nil : kept
    }

    /// How many pictures one message takes.
    static let maximumImages = 6

    /// All the message's pictures, in the order they were added.
    var images: [Data] {
        get { (imageData.map { [$0] } ?? []) + (moreImages ?? []) }
        set {
            imageData = newValue.first
            moreImages = newValue.count > 1 ? Array(newValue.dropFirst()) : nil
        }
    }

    /// The message as it's sent to the model again: a stopped answer without
    /// the note, which a model would otherwise take as its own words, and
    /// copy.
    var forModel: ChatMessage {
        guard role == .assistant, content.hasSuffix(Self.stoppedMarker) else { return self }
        var copy = self
        copy.content = String(content.dropLast(Self.stoppedMarker.count))
        return copy
    }

    init(id: UUID = UUID(), role: MessageRole, content: String, imageData: Data? = nil, attachedFileName: String? = nil, attachedFileContent: String? = nil, timestamp: Date = Date()) {
        self.id = id
        self.role = role
        self.content = content
        self.imageData = imageData
        self.attachedFileName = attachedFileName
        self.attachedFileContent = attachedFileContent
        self.timestamp = timestamp
    }
}

// Pure string processing, called from the backend actors as well as the UI.
// Without `nonisolated`, the target's default MainActor isolation makes the
// backends' calls a compile error on Swift 6.3 (Xcode 26).
nonisolated extension String {
    /// Splits `<think>…</think>` reasoning blocks (emitted inline by thinking
    /// models like qwen3 and deepseek-r1) away from the visible answer.
    ///
    /// Returns the joined contents of all think blocks as `reasoning` (nil if
    /// none) and everything outside them as `answer`. An unterminated
    /// `<think>` counts its tail as reasoning — that's the live-streaming
    /// state while the model is still thinking.
    nonisolated var separatingThinkBlocks: (reasoning: String?, answer: String) {
        if let split = splitAtUnopenedThinkClose { return split }
        guard contains("<think>") else { return (nil, self) }
        var answer = ""
        var reasoningParts: [String] = []
        var rest = self[...]
        var searched = rest.startIndex
        while let open = rest.range(of: "<think>", range: searched..<rest.endIndex) {
            // An answer about the tag, in `code`: everything after it used
            // to vanish into the reasoning.
            if Self.endsInCode(answer + rest[rest.startIndex..<open.lowerBound]) {
                searched = open.upperBound
                continue
            }
            answer += rest[rest.startIndex..<open.lowerBound]
            if let close = rest.range(of: "</think>", range: open.upperBound..<rest.endIndex) {
                reasoningParts.append(String(rest[open.upperBound..<close.lowerBound]))
                rest = rest[close.upperBound...]
            } else {
                reasoningParts.append(String(rest[open.upperBound...]))
                rest = rest[rest.endIndex...]
                break
            }
            searched = rest.startIndex
        }
        answer += rest
        let reasoning = reasoningParts.joined(separator: "\n\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (reasoning.isEmpty ? nil : reasoning,
                answer.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Whether what follows `text` is inside a code span or block.
    private nonisolated static func endsInCode(_ text: String) -> Bool {
        text.hasSuffix("`") && !text.hasSuffix("```") || !(text.components(separatedBy: "```").count - 1).isMultiple(of: 2)
    }

    /// Some chat templates put the opening `<think>` in the prompt, so the
    /// reply starts inside the reasoning and only `</think>` arrives; the
    /// reasoning was then shown as part of the answer. Only a tag alone on
    /// its line and outside a code block counts, so an answer about the tag
    /// stays whole.
    private nonisolated var splitAtUnopenedThinkClose: (reasoning: String?, answer: String)? {
        guard let close = range(of: "</think>") else { return nil }
        let before = self[..<close.lowerBound]
        guard !before.contains("<think>"),
              before.last?.isNewline == true,
              self[close.upperBound...].prefix(while: { !$0.isNewline }).allSatisfy(\.isWhitespace),
              (before.components(separatedBy: "```").count - 1).isMultiple(of: 2) else { return nil }
        let reasoning = before.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reasoning.isEmpty else { return nil }
        let rest = String(self[close.upperBound...]).separatingThinkBlocks
        return ([reasoning, rest.reasoning].compactMap { $0 }.joined(separator: "\n\n"),
                rest.answer.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// The visible answer with all reasoning blocks removed.
    nonisolated var strippingThinkBlocks: String {
        separatingThinkBlocks.answer
    }
}
