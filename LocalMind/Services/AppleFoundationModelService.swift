//
//  AppleFoundationModelService.swift
//  LocalMind
//
//  Created by Radoslav Slavov on 20.06.26.
//

import Foundation

#if canImport(FoundationModels)
import FoundationModels

/// Bridges one of the app's MCP tools into a Foundation Models `Tool`.
///
/// Apple Intelligence ran without tools at all: the backend accepted a `tools`
/// argument and ignored it, so anyone using the on-device model — the default
/// when it's available — had MCP servers that connected, listed their tools,
/// and never fired.
///
/// Unlike the OpenAI/Ollama path, the framework owns the tool loop here: the
/// session calls `call(arguments:)` and continues the turn itself, so this type
/// only has to execute the call and record it for the transcript.
@available(macOS 26.0, *)
final class MCPBridgeTool: FoundationModels.Tool, @unchecked Sendable {
    typealias Arguments = GeneratedContent
    typealias Output = String

    let name: String
    let description: String
    let parameters: GenerationSchema

    /// Runs performed through this tool, collected for the message transcript.
    private(set) var runs: [ToolRun] = []
    private let lock = NSLock()

    init?(tool: AITool) {
        self.name = tool.name
        self.description = tool.description
        guard let schema = Self.schema(named: tool.name, from: tool.inputSchema) else { return nil }
        self.parameters = schema
    }

    func call(arguments: GeneratedContent) async throws -> String {
        let argumentText = Self.jsonString(from: arguments)
        let clock = await ToolClock()
        do {
            // Unreadable arguments are the model's mistake to hear about. The
            // tool used to be run anyway, with none.
            guard let parsed = try? JSONSerialization.jsonObject(with: Data(argumentText.utf8)) as? [String: Any] else {
                throw AIServiceError.generationFailed("The arguments weren't a JSON object, so the tool wasn't run.")
            }
            let content = try await Self.execute(name: name, arguments: parsed, clock: clock)
            let seconds = await clock.seconds
            let returned = await ToolPictures.read(content, modelSees: false)
            let result = returned.text.isEmpty ? "(empty result)" : returned.text
            record(arguments: argumentText, result: result, isError: false, seconds: seconds, pictures: returned.pictures)
            // A long page or file overran the window, and the whole answer
            // failed with "start a new chat". The transcript has all of it.
            return ToolResultFitting.clipped(result, toTokens: AppleIntelligence.contextWindow / 4)
        } catch {
            let message = "Error — \(error.localizedDescription)"
            record(arguments: argumentText, result: message, isError: true, seconds: await clock.seconds)
            // Handed back as output rather than thrown: the model can say the
            // tool failed, which is more useful than aborting the whole turn.
            return message
        }
    }

    /// MCPService is main-actor isolated and injected rather than global, so
    /// the bridge reaches it the same way the App Intents do.
    @MainActor
    private static func execute(name: String, arguments: [String: Any], clock: ToolClock) async throws -> [MCPToolContent] {
        if name == CodeRunner.toolName { return [MCPToolContent(type: "text", text: await CodeRunner.run(arguments["code"] as? String ?? "").text, data: nil, mimeType: nil)] }
        guard let service = AppServices.aiManager?.mcpService else {
            throw AIServiceError.backendUnavailable("No tool backend is connected.")
        }
        return try await service.callTool(name: name, arguments: arguments, clock: clock)
    }

    private func record(arguments: String, result: String, isError: Bool, seconds: Double?, pictures: [Data] = []) {
        lock.lock(); defer { lock.unlock() }
        runs.append(ToolRun(
            name: name,
            arguments: arguments,
            result: result,
            isError: isError,
            seconds: seconds,
            pictures: pictures
        ))
    }

    func drainRuns() -> [ToolRun] {
        lock.lock(); defer { lock.unlock() }
        let collected = runs
        runs.removeAll()
        return collected
    }

    // MARK: - JSON Schema → GenerationSchema

    /// Translates the JSON Schema an MCP server advertises into the dynamic
    /// schema Foundation Models wants. Only the subset MCP tools actually use
    /// is mapped; anything unrecognised becomes a string, which the server
    /// itself will validate anyway.
    private static func schema(named name: String, from input: AnyCodable) -> GenerationSchema? {
        let object = (input.value as? [String: Any]) ?? [:]
        // With nested objects and choices spelled out, or without if the
        // framework won't take them: a tool with a rougher description still
        // beats one that's missing.
        for detailed in [true, false] {
            let root = DynamicGenerationSchema(
                name: name, description: nil,
                properties: fields(of: object, named: name, detailed: detailed)
            )
            if let schema = try? GenerationSchema(root: root, dependencies: []) { return schema }
        }
        return nil
    }

    private static func fields(of object: [String: Any], named name: String, detailed: Bool) -> [DynamicGenerationSchema.Property] {
        let properties = (object["properties"] as? [String: Any]) ?? [:]
        let required = Set((object["required"] as? [String]) ?? [])
        return properties.sorted { $0.key < $1.key }.map { key, raw in
            let definition = (raw as? [String: Any]) ?? [:]
            return DynamicGenerationSchema.Property(
                name: key,
                description: JSONSchemaType.unwrapped(definition)["description"] as? String,
                schema: dynamicSchema(for: definition, named: "\(name)_\(key)", detailed: detailed),
                isOptional: !required.contains(key)
            )
        }
    }

    /// `name` is the path to the value, since each named type in a schema
    /// needs a name of its own.
    private static func dynamicSchema(for written: [String: Any], named name: String, detailed: Bool) -> DynamicGenerationSchema {
        let definition = JSONSchemaType.unwrapped(written)
        if detailed, let choices = definition["enum"] as? [String], !choices.isEmpty {
            return DynamicGenerationSchema(name: name, description: nil, anyOf: choices)
        }
        switch JSONSchemaType.name(in: definition) {
        case "object" where detailed && definition["properties"] is [String: Any]:
            // These were asked for as text, which the server then refused.
            return DynamicGenerationSchema(
                name: name, description: nil,
                properties: fields(of: definition, named: name, detailed: detailed)
            )
        case "number":
            return DynamicGenerationSchema(type: Double.self)
        case "integer":
            return DynamicGenerationSchema(type: Int.self)
        case "boolean":
            return DynamicGenerationSchema(type: Bool.self)
        case "array":
            let items = (definition["items"] as? [String: Any]) ?? [:]
            return DynamicGenerationSchema(arrayOf: dynamicSchema(for: items, named: "\(name)_item", detailed: detailed))
        default:
            return DynamicGenerationSchema(type: String.self)
        }
    }

    /// The generated arguments as a JSON string, matching how every other
    /// backend reports them so the transcript reads the same everywhere.
    static func jsonString(from content: GeneratedContent) -> String {
        // Its description, used before, is written for debugging: whenever it
        // wasn't JSON the tool was run without its arguments.
        content.jsonString
    }
}

/// Apple Foundation Models (on-device AI) service.
///
/// Uses the system `LanguageModelSession` to run inference entirely on-device
/// via Apple Intelligence. The session is created lazily and can be reset to
/// clear conversation context.
///
/// Marked `@unchecked Sendable` because `LanguageModelSession` is not itself
/// `Sendable`, but all access is confined to the `@MainActor` isolation context
/// provided by the project's default actor isolation setting.
@available(macOS 26.0, *)
final class AppleFoundationModelService: AIServiceProtocol, @unchecked Sendable {
    let backendName = "Apple Intelligence"
    let backend: AIBackend = .appleFoundationModels

    init() {}

    // MARK: - Availability

    func checkAvailability() async -> Bool {
        let availability = SystemLanguageModel.default.availability
        switch availability {
        case .available:
            return true
        case .unavailable:
            return false
        @unknown default:
            return false
        }
    }

    // MARK: - Session Management

    /// A fresh session for every request, wired to that request's tools.
    ///
    /// A session keeps its own transcript, and the prompt already carries the
    /// conversation. Reusing one session re-sent every earlier exchange on
    /// each turn — across every chat, titles and summaries included — until
    /// the on-device context window overflowed after a few messages. It also
    /// failed outright when two requests overlapped, such as a title being
    /// generated while an answer streamed.
    ///
    /// The system prompt goes in as the session's instructions, where the
    /// framework expects it. It used to be the first lines of the prompt,
    /// ahead of the conversation, as if the person had typed it.
    private func makeSession(tools: [AITool], systemPrompt: String?) -> (session: LanguageModelSession, bridges: [MCPBridgeTool]) {
        let bridges = tools.compactMap { MCPBridgeTool(tool: $0) }
        let instructions: Instructions? = systemPrompt.flatMap { $0.isEmpty ? nil : Instructions($0) }
        return (LanguageModelSession(tools: bridges, instructions: instructions), bridges)
    }

    /// The user's temperature and response length, which were ignored here.
    /// The app's temperature runs to 2, as other backends allow; this one's
    /// has to be between 0 and 1.
    static func options(from parameters: AIParameters?) -> GenerationOptions {
        GenerationOptions(
            temperature: parameters.map { min(max($0.temperature, 0), 1) },
            maximumResponseTokens: parameters?.maxTokens
        )
    }

    /// Turns the framework's terse errors into something the user can act on.
    static func readableError(_ error: Error) -> Error {
        guard let generationError = error as? LanguageModelSession.GenerationError else { return error }
        switch generationError {
        case .exceededContextWindowSize:
            return AIServiceError.cannotAnswer(
                "This conversation is longer than Apple Intelligence can read at once (about \(AppleIntelligence.contextWindow) tokens).",
                tip: "Start a new chat to continue."
            )
        case .guardrailViolation:
            return AIServiceError.cannotAnswer(
                "Apple Intelligence declined this request because its safety guardrails flagged it.",
                tip: "Try rephrasing your message, or switch to another model."
            )
        case .unsupportedLanguageOrLocale:
            // The system's own words say neither why nor what would help.
            return AIServiceError.cannotAnswer(
                "Apple Intelligence doesn't support this chat's language.",
                tip: "Ask in one it does, such as English, or switch to a model on Ollama or LM Studio."
            )
        case .assetsUnavailable:
            return AIServiceError.cannotAnswer(
                "Apple Intelligence's model isn't ready on this Mac.",
                tip: "It may still be downloading. Check Apple Intelligence in System Settings, then try again."
            )
        case .rateLimited:
            return AIServiceError.cannotAnswer(
                "macOS is limiting Apple Intelligence just now.",
                tip: "Wait a moment, then try again with LocalMind in front."
            )
        default:
            return error
        }
    }

    // MARK: - Streaming Chat

    func streamChat(
        messages: [ChatMessage],
        systemPrompt: String?,
        modelOverride: String?,
        parameters: AIParameters?,
        tools: [AITool]?
    ) -> AsyncThrowingStream<AIStreamChunk, Error> {
        return AsyncThrowingStream { continuation in
            let task = Task {
                // The framework runs the tool loop itself, so tools are
                // attached to the session rather than driven by the app's
                // own loop the way the HTTP backends are.
                let (session, bridges) = self.makeSession(tools: tools ?? [], systemPrompt: systemPrompt)
                // Reports whatever the framework has run, as it goes: an
                // answer that's stopped or fails still ran its tools.
                func reportRuns() {
                    let runs = bridges.flatMap { $0.drainRuns() }
                    if !runs.isEmpty { continuation.yield(.toolRuns(runs)) }
                }
                do {
                    let prompt = Self.prompt(from: messages)
                    let stream = session.streamResponse(to: prompt, options: Self.options(from: parameters))

                    var sent = 0
                    for try await partialResponse in stream {
                        if Task.isCancelled { break }
                        reportRuns()

                        if let addition = Self.addition(in: partialResponse.content, after: sent) {
                            continuation.yield(.text(addition))
                            sent += addition.unicodeScalars.count
                        }
                    }

                    reportRuns()
                    continuation.yield(.done)
                    continuation.finish()
                } catch {
                    reportRuns()
                    continuation.finish(throwing: Self.readableError(error))
                }
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    /// What `text` holds past its first `sent` Unicode scalars; nil when
    /// nothing. Each update carries the whole answer so far. Counted in
    /// characters, an emoji or accent finished by a later update ("👩", then
    /// "👩‍💻") was still one character, so the rest of it was never shown.
    nonisolated static func addition(in text: String, after sent: Int) -> String? {
        let rest = text.unicodeScalars.dropFirst(sent)
        return rest.isEmpty ? nil : String(String.UnicodeScalarView(rest))
    }

    // MARK: - Single Generation

    func generateOnce(prompt: String, systemPrompt: String?, modelOverride: String?, parameters: AIParameters?, tools: [AITool]?) async throws -> String {
        do {
            let (session, _) = makeSession(tools: [], systemPrompt: systemPrompt)
            let response = try await session.respond(to: prompt, options: Self.options(from: parameters))
            return response.content
        } catch {
            throw Self.readableError(error)
        }
    }

    // MARK: - Helpers

    /// The conversation as one prompt, each message under its role. A lone
    /// question goes in as it was asked.
    static func prompt(from messages: [ChatMessage]) -> String {
        if messages.count == 1, let only = messages.first, only.role == .user, only.imageData == nil {
            return only.content
        }
        var parts: [String] = []
        for msg in messages {
            switch msg.role {
            case .system:
                parts.append("[System]\n\(msg.content)")
            case .user:
                let count = msg.images.count
                let picture = count == 0 ? "" : "[\(count == 1 ? "A picture was" : "\(count) pictures were") attached here. You can't see pictures; say so if the question is about \(count == 1 ? "it" : "them").]\n"
                parts.append("[User]\n\(picture)\(msg.content)")
            case .assistant:
                parts.append("[Assistant]\n\(msg.content)")
            case .tool:
                // Apple's on-device model has no tool-calling API, so the loop
                // never feeds it tool turns; render defensively as context.
                parts.append("[Tool Result]\n\(msg.content)")
            }
        }

        return parts.joined(separator: "\n\n")
    }
}

#else

// MARK: - Stub for platforms without FoundationModels

/// Placeholder service for platforms where FoundationModels is not available.
///
/// This stub always reports itself as unavailable so the ``AIServiceManager``
/// can gracefully fall back to other backends.
final class AppleFoundationModelService: AIServiceProtocol, @unchecked Sendable {
    let backendName = "Apple Intelligence"
    let backend: AIBackend = .appleFoundationModels

    func checkAvailability() async -> Bool { false }

    func streamChat(
        messages: [ChatMessage],
        systemPrompt: String?,
        modelOverride: String?,
        parameters: AIParameters?,
        tools: [AITool]?
    ) -> AsyncThrowingStream<AIStreamChunk, Error> {
        AsyncThrowingStream { $0.finish(throwing: AIServiceError.backendUnavailable("FoundationModels not available")) }
    }

    func generateOnce(prompt: String, systemPrompt: String?, modelOverride: String?, parameters: AIParameters?, tools: [AITool]?) async throws -> String {
        throw AIServiceError.backendUnavailable("FoundationModels not available on this platform")
    }
}

#endif

