//
 //  AIServiceProtocol.swift
 //  LocalMind
 //
 //  Created by Radoslav Slavov on 20.06.26.
 //
 
 import Foundation
 
 // MARK: - Tool Support
 
 /// Represents a tool that can be called by the AI model.
nonisolated struct AITool: Sendable, Identifiable {
    let id: String
    let name: String
    let description: String
    let inputSchema: AnyCodable
}

/// Represents a tool call made by the AI model.
nonisolated struct AIToolCall: Codable, Sendable, Identifiable {
    let id: String
    let name: String
    let arguments: String
}

/// Represents the result of a tool call.
nonisolated struct AIToolResult: Codable, Sendable, Identifiable {
    let id: String
    let toolCallId: String
    let content: String
    let isError: Bool
    /// Wall-clock duration of the call, when measured.
    let seconds: Double?
    var pictures: [Data] = []

    init(id: String = UUID().uuidString, toolCallId: String, content: String, isError: Bool = false, seconds: Double? = nil,
         pictures: [Data] = []) {
        self.pictures = pictures
        self.id = id
        self.toolCallId = toolCallId
        self.content = content
        self.isError = isError
        self.seconds = seconds
    }
}

/// What a tool-augmented generation produced: the model's own text (tool
/// markers excluded, so it can be persisted as the answer) alongside a record
/// of every tool that ran.
struct ToolAugmentedAnswer: Sendable {
    /// Model-generated text across every round, joined — the answer to persist.
    var text: String
    /// Everything the loop streamed, including tool markers — what the user
    /// watched, used for throughput stats.
    var displayText: String
    /// Tools that ran, in call order.
    var toolRuns: [ToolRun]
    /// Backend-reported token usage, summed across rounds. nil when no backend
    /// volunteered counts, in which case callers fall back to TokenEstimator.
    var usage: AIUsage?
    /// How long the tools took, with any wait for a yes to them: time the
    /// model wasn't writing, which the speed of an answer leaves out.
    var toolSeconds: Double = 0
}

/// When a tool started, which is once it's allowed: the time someone took
/// to answer the prompt was counted as the tool's own. So was the time
/// taken over a question the tool asked.
@MainActor
final class ToolClock {
    private var started: Date?
    private var waited: Double = 0
    func start() { started = Date() }
    /// Leaves out what someone took to answer the tool, up to now.
    func leaveOut(since asked: Date) { waited += Date().timeIntervalSince(asked) }
    /// nil for one that never ran.
    var seconds: Double? { started.map { max(0, Date().timeIntervalSince($0) - waited) } }
}
 
 // MARK: - AI Backend

/// Represents the available AI backends that the app can connect to.
nonisolated enum AIBackend: String, Sendable, CaseIterable, Codable {
    case appleFoundationModels = "Apple Intelligence"
    case ollama = "Ollama"
    case openAICompatible = "OpenAI Compatible"
    case none = "No AI Available"

    /// SF Symbol icon name for this backend.
    var icon: String {
        switch self {
        case .appleFoundationModels: return "apple.intelligence"
        case .ollama: return "server.rack"
        case .openAICompatible: return "network"
        case .none: return "exclamationmark.triangle"
        }
    }
}

// MARK: - AI Service Protocol

/// Protocol that all AI service backends must conform to.
///
/// Each backend (Apple Foundation Models, Ollama, etc.) implements this
/// protocol to provide a unified interface for chat streaming and single-shot
/// generation. All implementations must be `Sendable` to support Swift concurrency.
protocol AIServiceProtocol: Sendable {
    /// Display name for this backend (e.g. "Ollama", "Apple Intelligence").
    var backendName: String { get }

    /// Which backend type this service represents.
    var backend: AIBackend { get }

    /// Check if this backend is currently available and ready to accept requests.
    /// - Returns: `true` if the backend is online and the model is loaded.
    func checkAvailability() async -> Bool

    /// Stream a chat response given a list of messages.
    /// - Parameters:
    ///   - messages: The conversation history to send.
    ///   - systemPrompt: An optional system prompt to prepend.
    ///   - modelOverride: An optional model identifier to use instead of the globally selected one.
    ///   - parameters: Optional parameters (temperature, maxTokens, contextLength) for generation.
    ///   - tools: Optional tools available for the model to call.
    /// - Returns: An `AsyncThrowingStream` that yields incremental text chunks or tool calls.
    func streamChat(messages: [ChatMessage], systemPrompt: String?, modelOverride: String?, parameters: AIParameters?, tools: [AITool]?) -> AsyncThrowingStream<AIStreamChunk, Error>

    /// Generate a single complete response (non-streaming).
    /// - Parameters:
    ///   - prompt: The user prompt to send.
    ///   - systemPrompt: An optional system prompt to prepend.
    ///   - modelOverride: An optional model identifier to use instead of the globally selected one.
    ///   - parameters: Optional parameters for generation.
    ///   - tools: Optional tools available for the model to call.
    /// - Returns: The full generated response text.
    func generateOnce(prompt: String, systemPrompt: String?, modelOverride: String?, parameters: AIParameters?, tools: [AITool]?) async throws -> String

    /// Whether tools offered to `model` (nil: the selected one) are passed
    /// on. False once the server has refused them for it.
    func offersTools(to model: String?) async -> Bool

    /// Has the server load `model` (nil: the selected one) into memory now,
    /// ahead of a question being typed. Fails without a word: the question
    /// will load it, and say what's wrong.
    func warmUp(model: String?, contextLength: Int?) async

    /// Whether `model` can be given a chat to read before the question is
    /// sent: it costs nothing here, and what it has read is kept.
    func canReadAhead(model: String?) async -> Bool

    /// Returns true once `model`, already asked something, is in memory;
    /// false when the server doesn't say.
    func waitUntilLoaded(model: String?, contextLength: Int?) async -> Bool
}

extension AIServiceProtocol {
    func offersTools(to model: String?) async -> Bool { true }
    func warmUp(model: String?, contextLength: Int?) async {}
    func canReadAhead(model: String?) async -> Bool { false }
    func waitUntilLoaded(model: String?, contextLength: Int?) async -> Bool { false }
}

/// Token counts reported by the backend itself. Preferred over
/// `TokenEstimator`, which is a heuristic — when the server tells us what it
/// actually processed, the stats should say so rather than guess.
nonisolated struct AIUsage: Sendable, Equatable {
    var promptTokens: Int?
    var completionTokens: Int?
    /// Time the backend spent generating (not counting prompt evaluation),
    /// which yields a truer tokens/sec than wall-clock does.
    var generationSeconds: Double?
    /// The answer ended because it reached the response length limit rather
    /// than because the model was done.
    var reachedLengthLimit = false

    var isEmpty: Bool {
        promptTokens == nil && completionTokens == nil && generationSeconds == nil && !reachedLengthLimit
    }
}

/// Adds two optionals, treating nil as "no value reported" rather than zero —
/// so a backend that reports nothing doesn't turn a real total into 0.
func sum(_ lhs: Int?, _ rhs: Int?) -> Int? {
    guard lhs != nil || rhs != nil else { return nil }
    return (lhs ?? 0) + (rhs ?? 0)
}

func sum(_ lhs: Double?, _ rhs: Double?) -> Double? {
    guard lhs != nil || rhs != nil else { return nil }
    return (lhs ?? 0) + (rhs ?? 0)
}

/// Serializes a chat request body, dropping `tools` if they can't be
/// represented in JSON.
///
/// `JSONSerialization.data(withJSONObject:)` raises `NSInvalidArgumentException`
/// on an unexpected type rather than throwing a Swift error, so `try` doesn't
/// catch it and the process dies. Tool schemas come from third-party MCP
/// servers, so they're exactly the part of the body we don't control — a
/// server advertising something odd must not be able to take the app down.
/// Losing tools for one request is a far better failure than a crash.
nonisolated func encodeChatRequestBody(_ body: [String: Any]) throws -> Data {
    if JSONSerialization.isValidJSONObject(body) {
        return try JSONSerialization.data(withJSONObject: body)
    }
    var withoutTools = body
    withoutTools["tools"] = nil
    withoutTools["tool_choice"] = nil
    guard JSONSerialization.isValidJSONObject(withoutTools) else {
        throw AIServiceError.generationFailed("The request couldn't be encoded.")
    }
    return try JSONSerialization.data(withJSONObject: withoutTools)
}

/// Pulls the human-readable message out of a server's error response.
nonisolated enum ServerErrorText {
    /// The message in an error body. Servers shape these as `{"error": "…"}`,
    /// `{"error": {"message": "…"}}`, `{"message": "…"}` or `{"detail": "…"}`;
    /// plain text is passed through, and an HTML error page gives nil.
    static func message(in body: String) -> String? {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let data = trimmed.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) {
            guard let dictionary = object as? [String: Any] else { return nil }
            return errorText(in: dictionary) ?? (dictionary["message"] as? String) ?? (dictionary["detail"] as? String)
        }
        guard !trimmed.hasPrefix("<") else { return nil }
        return String(trimmed.prefix(300))
    }

    /// Whether a refusal says the model or server can't use tools:
    /// "gemma3:4b does not support tools", "tools param requires --jinja
    /// flag", "\"auto\" tool choice requires --enable-auto-tool-choice".
    /// One about a particular tool's definition isn't that.
    static func refusesTools(_ body: String) -> Bool {
        guard let message = message(in: body)?.lowercased(), message.contains("tool") else { return false }
        return message.contains("support tools") || message.contains("support tool")
            || message.contains("tools are not supported") || message.contains("tool calling is not supported")
            || message.contains("requires --")
    }

    /// What to do about a server's error. Every one used to come with "The
    /// server returned an error", which the line above it had just said.
    static func tip(for message: String) -> String {
        let text = message.lowercased()
        func says(_ phrases: String...) -> Bool { phrases.contains { text.contains($0) } }
        // "model requires more system memory (5.6 GiB) than is available",
        // "insufficient system resources", "CUDA out of memory".
        if says("more system memory", "out of memory", "insufficient system resources", "insufficient memory", "not enough memory") {
            return "The model needs more memory than is free. Pick a smaller one, or quit other apps and try again."
        }
        // "the request exceeds the available context size", "maximum context
        // length is 4096 tokens", "greater than the context length".
        if text.contains("context"), says("exceed", "maximum", "greater than", "too long", "overflow", "larger than") {
            return "This chat is longer than the model can read at once. Start a new chat, or load the model with a larger context."
        }
        // "image input is not supported - hint: … you may need to provide the
        // mmproj": a model that reads pictures, installed without that part.
        if text.contains("image"), says("not supported", "does not support", "mmproj") {
            return "This model can’t see pictures here. Pick one that can for this question, or ask without the picture."
        }
        if says("no models loaded", "no model loaded", "model not loaded", "model is not loaded") {
            return "Load a model in the server's app, then try again."
        }
        return "Try again. If it keeps happening, the server's own log may say more."
    }

    /// The message of an error frame inside a stream, or nil for any frame
    /// that isn't one. Only a top-level `error` key counts, so answer text
    /// that happens to mention errors is never mistaken for a failure.
    static func streamedError(in frame: String) -> String? {
        guard frame.contains("\"error\""),
              let data = frame.data(using: .utf8),
              let dictionary = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return nil
        }
        return errorText(in: dictionary)
    }

    private static func errorText(in dictionary: [String: Any]) -> String? {
        if let text = dictionary["error"] as? String, !text.isEmpty {
            return text
        }
        if let nested = dictionary["error"] as? [String: Any] {
            if let text = nested["message"] as? String, !text.isEmpty { return text }
            return "The server reported an error."
        }
        return nil
    }
}

/// Turns reasoning that a server streams in a field of its own back into
/// inline `<think>` blocks.
///
/// Thinking models either write their reasoning into the answer inside
/// `<think>` tags, or the server splits it out: llama.cpp and LM Studio send
/// `reasoning_content`, Ollama sends `message.thinking`. Everything downstream
/// (the live "Thinking…" disclosure, `separatingThinkBlocks`, the persisted
/// `reasoning`) understands the tags, so the split form is folded back into
/// them. Without this the split form was dropped: the reasoning was lost, and
/// the bubble sat empty for as long as the model thought.
nonisolated struct ReasoningTagger: Sendable {
    private(set) var isOpen = false

    /// Text to emit for a fragment of reasoning.
    mutating func reasoning(_ fragment: String) -> String {
        guard !fragment.isEmpty else { return "" }
        if isOpen { return fragment }
        isOpen = true
        return "<think>" + fragment
    }

    /// Text to emit for a fragment of the answer; closes open reasoning first.
    mutating func answer(_ fragment: String) -> String {
        guard !fragment.isEmpty else { return "" }
        return close() + fragment
    }

    /// Closes open reasoning. Empty when none is open.
    mutating func close() -> String {
        guard isOpen else { return "" }
        isOpen = false
        return "</think>"
    }
}

/// Turns other models' marks around their reasoning into `<think>` ones.
///
/// Servers that know a model take its marks out. One that doesn't passes
/// them on as text: Mistral's `[THINK]`, Gemma's `<|channel>thought` and the
/// channels of gpt-oss, and the whole of the reasoning stood in the answer.
/// Only marks that begin the reply count, so an answer about them is left be.
nonisolated struct ReasoningMarks: Sendable {
    private static let marks = [
        (open: "[THINK]", close: "[/THINK]"),
        (open: "<|channel>thought", close: "<channel|>"),
        (open: "<|channel|>analysis<|message|>", close: "<|end|><|start|>assistant<|channel|>final<|message|>"),
        (open: "<thinking>", close: "</thinking>")
    ]

    private enum State: Equatable {
        case start, reasoning(until: String), answer
    }
    private var state = State.start
    /// Text that could be the first part of a mark, until more has come.
    private var held = ""

    /// What to show for the next piece of the reply; empty while it can't
    /// be told what the piece is.
    mutating func read(_ fragment: String) -> String {
        guard state != .answer else { return fragment }
        held += fragment
        if state == .start {
            let text = held.drop(while: \.isWhitespace)
            if let mark = Self.marks.first(where: { text.hasPrefix($0.open) }) {
                state = .reasoning(until: mark.close)
                held = String(text.dropFirst(mark.open.count))
                return "<think>" + read("")
            }
            if Self.marks.contains(where: { $0.open.hasPrefix(text) }) { return "" }
            state = .answer
        }
        guard case .reasoning(let close) = state else { return finish() }
        if let range = held.range(of: close) {
            let thought = held[..<range.lowerBound], rest = held[range.upperBound...]
            state = .answer
            held = ""
            return thought + "</think>" + rest
        }
        // The mark can come in pieces: what may be its beginning waits.
        let kept = (1..<close.count).last { held.hasSuffix(close.prefix($0)) } ?? 0
        defer { held = String(held.suffix(kept)) }
        return String(held.dropLast(kept))
    }

    /// What was still held when the reply ended.
    mutating func finish() -> String {
        defer { held = "" }
        return held
    }
}

/// A chunk of streaming response from an AI model.
nonisolated enum AIStreamChunk: Sendable {
    case text(String)
    case toolCall(AIToolCall)
    case toolCalls([AIToolCall])
    /// Backend-reported token usage, emitted at most once near the end.
    case usage(AIUsage)
    /// Tools a backend ran on its own behalf. Apple Intelligence owns its tool
    /// loop inside the framework, so it reports completed runs rather than
    /// asking the app to execute calls.
    case toolRuns([ToolRun])
    case done
}

// MARK: - AI Service Error

nonisolated enum AIServiceError: Error, LocalizedError {
    case backendUnavailable(String)
    case serverError(String)
    case modelNotFound(String)
    case generationFailed(String)
    case networkError(String)
    case timeout
    case noBackendAvailable
    /// A failure with advice of its own. Told that the chat is too long for
    /// the model, people were then told to try rephrasing.
    case cannotAnswer(String, tip: String)

    var errorDescription: String? {
        switch self {
        case .backendUnavailable(let msg): return "AI Backend Unavailable: \(msg)"
        case .serverError(let msg): return "Server Error: \(msg)"
        case .modelNotFound(let msg): return "Model Not Found: \(msg)"
        case .generationFailed(let msg): return "Generation Failed: \(msg)"
        case .networkError(let msg): return "Network Error: \(msg)"
        case .timeout: return "Request timed out. The model may be loading — try again in a moment."
        case .noBackendAvailable: return "No AI backend is connected. Start Ollama or another local server."
        case .cannotAnswer(let msg, _): return msg
        }
    }

    /// `error` in one paragraph, with its advice when it has its own. For
    /// where there's no second line for the tip, as a chat's notice has.
    static func message(for error: Error) -> String {
        guard case AIServiceError.cannotAnswer(let reason, let tip) = error else { return error.localizedDescription }
        return "\(reason) \(tip)"
    }

    var recoverySuggestion: String? {
        switch self {
        case .backendUnavailable: return "Make sure your AI server is running and try again."
        case .serverError(let message): return ServerErrorText.tip(for: message)
        case .modelNotFound: return "The selected model may have been removed. Choose a different model in Settings."
        case .generationFailed: return "The model failed to generate a response. Try rephrasing your message."
        case .networkError: return "Check that the server URL is correct and the server is reachable."
        case .timeout: return "The model may still be loading into memory. Wait a moment and try again."
        case .noBackendAvailable: return "Start Ollama (ollama serve) or the LM Studio server (also used by LM Studio Bionic), then the app will connect automatically."
        case .cannotAnswer(_, let tip): return tip
        }
    }
}

// MARK: - Default Parameter Convenience

extension AIServiceProtocol {
    /// Stream chat without a system prompt or model override.
    func streamChat(messages: [ChatMessage]) -> AsyncThrowingStream<AIStreamChunk, Error> {
        streamChat(messages: messages, systemPrompt: nil, modelOverride: nil, parameters: nil, tools: nil)
    }

    /// Generate a single response without a system prompt or model override.
    func generateOnce(prompt: String) async throws -> String {
        try await generateOnce(prompt: prompt, systemPrompt: nil, modelOverride: nil, parameters: nil, tools: nil)
    }

    /// Stream chat with a system prompt but no model override.
    func streamChat(messages: [ChatMessage], systemPrompt: String?) -> AsyncThrowingStream<AIStreamChunk, Error> {
        streamChat(messages: messages, systemPrompt: systemPrompt, modelOverride: nil, parameters: nil, tools: nil)
    }

    /// Generate a single response with a system prompt but no model override.
    func generateOnce(prompt: String, systemPrompt: String?) async throws -> String {
        try await generateOnce(prompt: prompt, systemPrompt: systemPrompt, modelOverride: nil, parameters: nil, tools: nil)
    }
}