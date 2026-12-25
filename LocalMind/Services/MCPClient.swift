//
//  MCPClient.swift
//  LocalMind
//
//  Created by Radoslav Slavov on 27.06.26.
//

import Foundation
import os

/// Every MCP child process currently running, so they can be stopped
/// synchronously when the app quits.
///
/// Cleanup at exit can't go through the actors that own these processes:
/// `applicationWillTerminate` runs on the main thread and the process is torn
/// down immediately afterwards, so anything awaiting an actor hop simply never
/// runs (and blocking the main thread to wait for a `@MainActor` task
/// deadlocks). A lock-protected registry can be drained straight from the
/// notification handler with no suspension at all.
/// Lines read from a pipe, as they arrive.
///
/// Uses a readability handler, which the system calls on its own queue only
/// when there's data. `FileHandle.bytes` was used before; as far as we can
/// tell its reads block a Swift-concurrency thread while they wait, and every
/// connected stdio server kept two of them waiting (stdout and stderr). With
/// a few servers, or on a Mac with few cores, that's enough to stall every
/// other piece of async work in the app.
nonisolated enum PipeLines {
    static func stream(from handle: FileHandle) -> AsyncStream<String> {
        let (stream, continuation) = AsyncStream<String>.makeStream()
        let buffer = LineBuffer()
        handle.readabilityHandler = { handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else {
                // End of file: the process closed its end.
                handle.readabilityHandler = nil
                if let rest = buffer.remainder() { continuation.yield(rest) }
                continuation.finish()
                return
            }
            for line in buffer.append(chunk) { continuation.yield(line) }
        }
        continuation.onTermination = { _ in handle.readabilityHandler = nil }
        return stream
    }
}

/// Splits a byte stream into lines across reads that end mid-line. Bytes are
/// held until their line is complete, so a character split between two reads
/// is decoded whole.
nonisolated final class LineBuffer: @unchecked Sendable {
    private var pending = Data()
    private let lock = NSLock()

    /// Adds bytes and returns the lines they complete, without the newline
    /// (or the carriage return of a CRLF).
    func append(_ data: Data) -> [String] {
        lock.lock(); defer { lock.unlock() }
        pending.append(data)
        var lines: [String] = []
        while let newline = pending.firstIndex(of: 0x0A) {
            var line = pending[pending.startIndex..<newline]
            if line.last == 0x0D { line = line.dropLast() }
            lines.append(String(decoding: line, as: UTF8.self))
            pending = Data(pending[pending.index(after: newline)...])
        }
        return lines
    }

    /// A last line that ended without a newline, if any.
    func remainder() -> String? {
        lock.lock(); defer { lock.unlock() }
        guard !pending.isEmpty else { return nil }
        defer { pending.removeAll() }
        return String(decoding: pending, as: UTF8.self)
    }
}

/// Bytes handed from one thread to another.
nonisolated final class LockedData: @unchecked Sendable {
    private var data = Data()
    private let lock = NSLock()
    func set(_ newValue: Data) { lock.lock(); data = newValue; lock.unlock() }
    func get() -> Data { lock.lock(); defer { lock.unlock() }; return data }
}

nonisolated final class MCPProcessRegistry: @unchecked Sendable {
    static let shared = MCPProcessRegistry()

    private let lock = NSLock()
    private var processes: [ObjectIdentifier: Process] = [:]

    func register(_ process: Process) {
        lock.lock(); defer { lock.unlock() }
        processes[ObjectIdentifier(process)] = process
    }

    func unregister(_ process: Process) {
        lock.lock(); defer { lock.unlock() }
        processes.removeValue(forKey: ObjectIdentifier(process))
    }

    /// Terminates everything still running. Safe to call more than once.
    func terminateAll() {
        lock.lock()
        let running = Array(processes.values)
        processes.removeAll()
        lock.unlock()
        for process in running where process.isRunning {
            process.terminate()
        }
    }

    var count: Int {
        lock.lock(); defer { lock.unlock() }
        return processes.count
    }
}

actor MCPClient: Sendable {
    nonisolated let config: MCPServerConfig
    nonisolated private static let logger = Logger(subsystem: "com.localmind.app", category: "MCP")
    nonisolated let transport: MCPTransport

    private var state: MCPConnectionState = .disconnected
    private var pendingRequests: [JSONRPCID: CheckedContinuation<JSONRPCResponse, Error>] = [:]
    /// Per-request timeout tasks, so a request whose server never answers
    /// fails instead of hanging forever. Cancelled the moment its response
    /// (or a transport failure) arrives.
    private var pendingTimeouts: [JSONRPCID: Task<Void, Never>] = [:]
    private var requestIDCounter: Int = 0
    private var process: Process?
    private var stdinPipe: Pipe?
    private var stdoutPipe: Pipe?
    private var readerTask: Task<Void, Never>?
    /// The stderr reader. Tracked so it is cancelled with the stdout reader:
    /// an npx server's node child can outlive its parent and hold the pipe
    /// open, and an orphaned reader would never end.
    private var stderrTask: Task<Void, Never>?
    /// Seconds before a request, and the initialize handshake, give up.
    /// Settable so tests against a scripted server run in seconds.
    private var requestTimeout: Double = 60
    /// Tools get longer: a build, a crawl or a big query can well take more
    /// than a minute, and was given up on while it was still running. Stop
    /// ends one that's taking too long.
    private var toolTimeout: Double = 300
    private var initializeTimeout: Double = 90
    func setRequestTimeout(_ seconds: Double) {
        requestTimeout = seconds
        toolTimeout = seconds
    }
    func setInitializeTimeout(_ seconds: Double) { initializeTimeout = seconds }
    private let decoder = JSONDecoder()
    private let encoder = JSONEncoder()

    // HTTP transport state (Streamable HTTP per MCP spec).
    private var httpURL: URL?
    private var httpExtraHeaders: [String: String] = [:]
    /// The protocol version agreed on with a remote server, which it expects
    /// to be told with every request after the handshake.
    private var httpProtocolVersion: String?

    /// Whether the user typed an Authorization header of their own. Header
    /// names ignore case: "authorization" used to go unnoticed, and a token
    /// from an earlier sign-in was sent in its place.
    private var hasOwnAuthorization: Bool {
        httpExtraHeaders.keys.contains { $0.caseInsensitiveCompare("Authorization") == .orderedSame }
    }
    private var httpSessionID: String?
    /// Set once a server answered the newer way of asking: MCP since
    /// 2026-07-28 has no handshake and no session.
    private var isStateless = false
    /// The HTTP status the last request was turned down with.
    private var refusedStatus: Int?
    /// The versions a server listed when it knew the newer way of asking,
    /// but not ours.
    private var otherVersions: [String]?
    /// Reads what a server has to say between requests.
    private var eventListener: Task<Void, Never>?
    /// The arguments each tool of a stateless remote server wants in headers.
    private var headerParameters: [String: [MCPStateless.HeaderParameter]] = [:]
    /// Which POST carries a request, so stopping it can close the connection.
    private var httpRequestTasks: [JSONRPCID: UUID] = [:]
    /// A fresh initialize in progress after the server forgot our session;
    /// requests that hit the same 404 meanwhile wait for it.
    private var sessionRecovery: Task<Bool, Never>?
    private nonisolated let httpSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        // How long nothing may arrive. The timeouts above are the ones that
        // count; these must only not be shorter, and nothing arrives while
        // someone thinks about a tool's question.
        cfg.timeoutIntervalForRequest = 1_800
        cfg.timeoutIntervalForResource = 3_600
        return URLSession(configuration: cfg)
    }()
    /// POSTs being sent, each dropped once it's done.
    private var httpInFlight: [UUID: Task<Void, Never>] = [:]

    /// Bounded ring buffer of recent stderr lines from the spawned MCP
    /// server, plus any transport-level diagnostics we want surfaced in
    /// the UI. Capped so a chatty server can't grow without bound.
    private var logLines: [MCPLogLine] = []
    private static let maxLogLines = 500

    /// Callback fired when a *previously-connected* client transitions to
    /// .failed on its own (process died, HTTP stream dropped, etc.). Used
    /// by MCPService to drive reconnect-with-backoff. Not called for
    /// failures inside the initial `connect()` call — those are surfaced
    /// via the throw.
    private var onUnexpectedFailure: (@Sendable (String) -> Void)?

    func setOnUnexpectedFailure(_ handler: @escaping @Sendable (String) -> Void) {
        self.onUnexpectedFailure = handler
    }

    /// Callback fired when the server announces that its tool list changed
    /// (a plugin loaded, a sign-in completed), so the list the model sees
    /// can be refreshed without reconnecting.
    private var onToolsChanged: (@Sendable () -> Void)?

    func setOnToolsChanged(_ handler: @escaping @Sendable () -> Void) {
        self.onToolsChanged = handler
    }

    /// Asks the person what a server wants to know while a tool runs. Without
    /// one, servers are told not to ask.
    private var onQuestion: (@Sendable (MCPQuestion) async -> MCPQuestion.Answer)?
    /// Questions on screen or waiting to be, by the server's own ID for each.
    private var questions: [JSONRPCID: Task<Void, Never>] = [:]
    private var lastAnswered = Date.distantPast
    /// The tool calls the server hasn't answered yet.
    private var runningTools: Set<JSONRPCID> = []
    /// The last message that asked for something, as it came: the order of
    /// its fields is lost once it's read.
    private var lastAsking = ""

    func setOnQuestion(_ handler: @escaping @Sendable (MCPQuestion) async -> MCPQuestion.Answer) {
        self.onQuestion = handler
    }

    init(config: MCPServerConfig) {
        self.config = config
        self.transport = config.transport
    }

    /// Last-resort cleanup for a client that's released without `disconnect()`.
    ///
    /// A spawned MCP server is a child process, and a child does not die
    /// because its parent dropped the last reference to the object that
    /// started it — or even because the parent exited. Without this, any path
    /// that loses a client leaks a long-running node/python process for the
    /// rest of the session.
    deinit {
        readerTask?.cancel()
        stderrTask?.cancel()
        eventListener?.cancel()
        if let process {
            MCPProcessRegistry.shared.unregister(process)
            process.terminate()
        }
        for task in httpInFlight.values { task.cancel() }
        for task in pendingTimeouts.values { task.cancel() }
        for task in questions.values { task.cancel() }
    }

    var connectionState: MCPConnectionState {
        get async { state }
    }

    func connect() async throws {
        // Allow reconnect after a failed attempt — was previously stuck if
        // initialize threw on a first try and never reset to disconnected.
        if case .connected = state { return }
        if case .connecting = state { return }
        state = .connecting

        do {
            switch transport {
            case .stdio(let command, let args, let env):
                try await connectStdio(command: command, args: args, env: env)
            case .http(let url, let headers):
                try await connectHTTP(url: url, headers: headers)
            }

            let server = try await openConversation()
            state = .connected(serverInfo: server.info, capabilities: server.capabilities)
            await listenForEvents(server.capabilities)
        } catch {
            state = .disconnected
            await teardownProcess()
            throw error
        }
    }

    /// Introduces LocalMind to the server and learns what it is.
    ///
    /// A remote server is asked the way MCP does since 2026-07-28 first, as
    /// the spec has it: one that speaks both would otherwise be held to the
    /// older version. One that doesn't know the question turns it down at
    /// once, and gets the `initialize` every version before begins with. A
    /// program gets `initialize` first: many older ones never answer
    /// anything sent before it, and each connection would wait that out.
    private func openConversation() async throws -> (info: MCPImplementation, capabilities: MCPServerCapabilities) {
        isStateless = false
        refusedStatus = nil
        otherVersions = nil
        headerParameters = [:]
        var isRemote = false
        if case .http = transport { isRemote = true }
        if isRemote, let found = try await discover() { return found }
        let answer: MCPInitializeResponse
        do {
            answer = try await sendInitialize()
        } catch let refusal as MCPError {
            if !isRemote, case .serverError = refusal, let found = try await discover() { return found }
            guard let otherVersions, otherVersions.allSatisfy({ $0 > MCPStateless.version }) else { throw refusal }
            throw MCPError.serverError(
                "This server speaks a version of MCP that LocalMind doesn't know yet"
                    + (otherVersions.isEmpty ? "." : " (\(otherVersions.joined(separator: ", "))).")
            )
        }
        try await sendInitializedNotification()
        return (answer.serverInfo, answer.capabilities)
    }

    /// Asks the server about itself the way MCP does since 2026-07-28. nil,
    /// and back to the older way, when it doesn't know the question or our
    /// version. Throws only when it wants a sign-in, before either.
    private func discover(again: Bool = false) async throws -> (info: MCPImplementation, capabilities: MCPServerCapabilities)? {
        isStateless = true
        let response: JSONRPCResponse?
        do {
            response = try await sendRequest(method: "server/discover", params: nil, timeout: min(requestTimeout, 15))
        } catch {
            if refusedStatus == 401 {
                isStateless = false
                throw error
            }
            response = nil
        }
        if let result = response?.result, let data = try? encoder.encode(result),
           let found = try? decoder.decode(MCPDiscoverResponse.self, from: data) {
            if found.supportedVersions.contains(MCPStateless.version) {
                return (
                    found.serverInfo ?? MCPImplementation(name: config.name, version: ""),
                    found.capabilities ?? MCPServerCapabilities(tools: nil, resources: nil, prompts: nil, logging: nil)
                )
            }
            otherVersions = found.supportedVersions
        } else if let error = response?.error, error.code == MCPStateless.unsupportedVersionCode {
            otherVersions = (error.data?.jsonValue as? [String: Any])?["supported"] as? [String] ?? []
            // It does speak ours, whatever it was that made it say no.
            if !again, otherVersions?.contains(MCPStateless.version) == true { return try await discover(again: true) }
        }
        isStateless = false
        return nil
    }

    // MARK: - What the server says between requests

    /// Keeps a connection open for what a server says of its own accord: that
    /// its tools changed, or a question it asks beside a running tool's
    /// answer. Without one, remote servers had no way to.
    private func listenForEvents(_ capabilities: MCPServerCapabilities) async {
        eventListener?.cancel()
        eventListener = nil
        var body: Data?
        var headers: [String: String] = [:]
        if isStateless {
            var wanted: [String: Any] = [:]
            if capabilities.tools?.listChanged == true { wanted["toolsListChanged"] = true }
            if capabilities.prompts?.listChanged == true { wanted["promptsListChanged"] = true }
            guard !wanted.isEmpty else { return }
            let params: [String: AnyCodable] = [
                "notifications": AnyCodable(wanted),
                "_meta": AnyCodable(MCPStateless.meta(clientVersion: "1.0.0", answersQuestions: onQuestion != nil))
            ]
            let request = JSONRPCRequest(id: nextRequestID(), method: "subscriptions/listen", params: params)
            headers = statelessHeaders(method: request.method, params: params)
            body = try? encoder.encode(request)
            guard let body else { return }
            // A program's notifications come the way everything else does,
            // once it has been told which are wanted.
            if case .stdio = transport {
                try? await writeToTransport(String(decoding: body, as: UTF8.self) + "\n")
                return
            }
        }
        guard case .http = transport else { return }

        eventListener = Task { [weak self, httpSession, body, headers] in
            var events = ServerSentEventParser()
            // Connections in a row that failed or ended at once.
            var short = 0
            while !Task.isCancelled, short < 6 {
                guard let request = await self?.eventRequest(body: body, headers: headers, after: events.lastEventID) else { return }
                let started = Date()
                if let (bytes, response) = try? await httpSession.bytes(for: request), let http = response as? HTTPURLResponse {
                    if http.statusCode == 200, Self.isEventStream(http) {
                        do {
                            for try await line in bytes.serverLines {
                                if let event = events.feed(line) { await self?.handleIncomingLine(event) }
                            }
                        } catch {
                            // Cut off: connect again below.
                        }
                    } else if http.statusCode < 500 {
                        // It has no such thing (405), or the session is over:
                        // the next request starts another.
                        return
                    }
                }
                short = Date().timeIntervalSince(started) > 30 ? 0 : short + 1
                try? await Task.sleep(for: .seconds(max(events.retry ?? 0, Double(1 << short) / 2)))
            }
        }
    }

    private nonisolated static func isEventStream(_ response: HTTPURLResponse) -> Bool {
        (response.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased().contains("text/event-stream")
    }

    /// Asks for events: with a GET, from `lastEventID` on, or by posting
    /// `body` where that's how it's done.
    private func eventRequest(body: Data?, headers: [String: String] = [:], after lastEventID: String?) async -> URLRequest? {
        guard var (request, _) = await authorizedRequest(body == nil ? "GET" : "POST", headers: headers) else { return nil }
        if let body {
            request.httpBody = body
        } else {
            request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            if let lastEventID { request.setValue(lastEventID, forHTTPHeaderField: "Last-Event-ID") }
        }
        return request
    }

    /// Goes on with an answer whose connection closed before it was given. A
    /// server may close it on purpose while a tool runs, having numbered what
    /// it sent; asked for what comes after, it sends the rest.
    private func resume(_ requestID: JSONRPCID, _ events: ServerSentEventParser) async {
        var events = events
        var failures = 0
        while failures < 3, !Task.isCancelled, pendingRequests[requestID] != nil, let last = events.lastEventID {
            try? await Task.sleep(for: .seconds(max(events.retry ?? 1, 0.05)))
            guard pendingRequests[requestID] != nil, let request = await eventRequest(body: nil, after: last) else { return }
            guard let (bytes, response) = try? await httpSession.bytes(for: request), let http = response as? HTTPURLResponse,
                  http.statusCode < 500 else {
                failures += 1
                continue
            }
            guard http.statusCode == 200, Self.isEventStream(http) else { return }
            failures = 0
            do {
                for try await line in bytes.serverLines {
                    if let event = events.feed(line) { await handleIncomingLine(event) }
                }
            } catch {
                // Cut off again: ask again.
            }
        }
    }

    private func teardownProcess() async {
        readerTask?.cancel()
        readerTask = nil
        stderrTask?.cancel()
        stderrTask = nil
        eventListener?.cancel()
        eventListener = nil
        if let process {
            MCPProcessRegistry.shared.unregister(process)
            process.terminate()
        }
        process = nil
        stdinPipe = nil
        stdoutPipe = nil
    }

    /// MCP servers expect a `notifications/initialized` after `initialize`
    /// completes; without it, some servers refuse to respond to tools/list.
    private func sendInitializedNotification() async throws {
        let notification = JSONRPCNotification(jsonrpc: "2.0", method: "notifications/initialized", params: nil)
        let data = try encoder.encode(notification)
        if case .http = transport {
            // Over HTTP every message is its own POST from its own task, so
            // the first request could reach the server before this — the
            // order the spec rules out, and servers that refuse requests
            // until the client is initialized turned it away. Wait for it to
            // land. No session recovery from here (`isRetry`): this runs
            // inside one, which would then wait on itself.
            await performHTTPPost(body: data, isRetry: true)
            return
        }
        let line = String(data: data, encoding: .utf8)! + "\n"
        try await writeToTransport(line)
    }

    func disconnect() async {
        readerTask?.cancel()
        readerTask = nil
        stderrTask?.cancel()
        stderrTask = nil
        eventListener?.cancel()
        eventListener = nil

        if let process = process {
            MCPProcessRegistry.shared.unregister(process)
            process.terminate()
            self.process = nil
        }
        stdinPipe = nil
        stdoutPipe = nil

        // Cancel any in-flight HTTP POSTs and drop session state so a later
        // reconnect starts fresh.
        for task in httpInFlight.values { task.cancel() }
        httpInFlight.removeAll()
        endHTTPSession()
        httpSessionID = nil

        // Fail anything still waiting so callers unblock instead of hanging on
        // a client we just tore down.
        failAllPending(with: MCPError.notConnected)

        state = .disconnected
    }

    /// Tells a remote server the session is over, as the Streamable HTTP
    /// spec asks, so it can free what it holds for us instead of waiting for
    /// the session to time out. Best effort: a server may answer 405 (it
    /// doesn't let clients end sessions), and nothing waits for the reply.
    private func endHTTPSession() {
        guard let url = httpURL, let sessionID = httpSessionID else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        request.timeoutInterval = 5
        for (name, value) in httpExtraHeaders { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id")
        if let httpProtocolVersion { request.setValue(httpProtocolVersion, forHTTPHeaderField: "MCP-Protocol-Version") }
        if !hasOwnAuthorization,
           let token = MCPTokenStore.load(for: config.name), !token.isExpired() {
            request.setValue(token.authorizationHeader, forHTTPHeaderField: "Authorization")
        }
        let session = httpSession
        Task.detached { _ = try? await session.data(for: request) }
    }

    /// Every tool the server offers. A server with many tools returns them a
    /// page at a time; only the first page used to be read.
    func listTools() async throws -> [MCPTool] {
        var tools: [MCPTool] = []
        var cursor: String?
        var seenCursors = Set<String>()
        repeat {
            let params = cursor.map { ["cursor": AnyCodable($0)] }
            let response = try await sendRequest(method: "tools/list", params: params)
            let data = try encoder.encode(Self.result(of: response, method: "tools/list"))
            let page = try decoder.decode(MCPListToolsResponse.self, from: data)
            tools += page.tools.filter { takesHeaders(of: $0) }
            cursor = page.nextCursor
            // A server that hands back a cursor it already gave would loop forever.
            if let next = cursor, !seenCursors.insert(next).inserted { break }
        } while cursor != nil && seenCursors.count < 50
        return tools
    }

    /// The prompts the server offers, if it says it has any.
    func listPrompts() async throws -> [MCPPrompt] {
        guard case .connected(_, let capabilities) = state, capabilities.prompts != nil else { return [] }
        var prompts: [MCPPrompt] = []
        var cursor: String?
        var seenCursors = Set<String>()
        repeat {
            let response = try await sendRequest(method: "prompts/list", params: cursor.map { ["cursor": AnyCodable($0)] })
            let page = try Self.result(of: response, method: "prompts/list").jsonValue as? [String: Any] ?? [:]
            prompts += (page["prompts"] as? [[String: Any]] ?? []).compactMap { MCPPrompt(server: config.name, $0) }
            cursor = page["nextCursor"] as? String
            if let next = cursor, !seenCursors.insert(next).inserted { break }
        } while cursor != nil && seenCursors.count < 20
        return prompts
    }

    /// A prompt's words, with `arguments` filled in by the server.
    func prompt(named name: String, arguments: [String: String]) async throws -> String {
        var params: [String: AnyCodable] = ["name": AnyCodable(name)]
        if !arguments.isEmpty { params["arguments"] = AnyCodable(arguments as [String: Any]) }
        let response = try await sendRequest(method: "prompts/get", params: params)
        guard let text = MCPPrompt.text(of: try Self.result(of: response, method: "prompts/get").jsonValue) else {
            throw MCPError.serverError("The prompt came back without any text.")
        }
        return text
    }

    /// Notes which of a tool's arguments go into headers. False for a tool
    /// whose marks break the rules, which the spec says not to offer.
    private func takesHeaders(of tool: MCPTool) -> Bool {
        guard isStateless, case .http = transport else { return true }
        guard let parameters = MCPStateless.headerParameters(inSchema: tool.inputSchema.jsonValue) else {
            appendLog(.init(timestamp: Date(), source: .transport,
                            text: "Tool \(tool.name) left out: its x-mcp-header marks aren't valid."))
            return false
        }
        headerParameters[tool.name] = parameters
        return true
    }

    func callTool(name: String, arguments: [String: Any]) async throws -> [MCPToolContent] {
        var params: [String: AnyCodable] = ["name": AnyCodable(name)]
        if !arguments.isEmpty {
            params["arguments"] = AnyCodable(arguments)
        }

        // It may want to know more first: ask, and run it again with the
        // answers. Not without end, should a server never be satisfied.
        var response = try await sendRequest(method: "tools/call", params: params, timeout: toolTimeout)
        for _ in 0..<10 {
            if response.error?.code == Self.pageNeededCode {
                guard await openPages(neededBy: response.error?.data?.jsonValue) else { break }
            } else if let asking = response.result?.jsonValue as? [String: Any], MCPStateless.unansweredQuestion(in: asking) != nil {
                guard let answers = await self.answers(to: asking["inputRequests"] as? [String: Any] ?? [:]) else { break }
                // Nothing asked, only "try again": give it a moment.
                if answers.isEmpty { try await Task.sleep(for: .seconds(1)) }
                params["inputResponses"] = answers.isEmpty ? nil : AnyCodable(answers)
                params["requestState"] = asking["requestState"].map(AnyCodable.init)
            } else {
                break
            }
            try Task.checkCancellation()
            response = try await sendRequest(method: "tools/call", params: params, timeout: toolTimeout)
        }
        try Task.checkCancellation()
        let result = try Self.result(of: response, method: "tools/call")
        if let question = MCPStateless.unansweredQuestion(in: result.jsonValue) { throw MCPError.serverError(question) }
        let data = try encoder.encode(result)
        let callResponse = try decoder.decode(MCPCallToolResponse.self, from: data)
        // The tool ran and failed. Its text says why; throwing marks the call
        // as failed in the transcript and the audit log, where it used to
        // count as a success.
        if callResponse.isError == true {
            let text = callResponse.content.compactMap(\.text).joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw MCPError.serverError(text.isEmpty ? "The tool reported an error." : text)
        }
        return callResponse.content + (try await linkedFiles(in: callResponse.content))
    }

    /// The files a tool answered with a link to, where only the server itself
    /// can open them. The model got the address and had no way to follow it.
    /// A long list of links is a search's results: those stay links.
    private func linkedFiles(in content: [MCPToolContent]) async throws -> [MCPToolContent] {
        let links = content.compactMap(\.link).filter { !$0.isEmpty && !$0.lowercased().hasPrefix("http") }
        guard (1...3).contains(links.count),
              case .connected(_, let capabilities) = state, capabilities.resources != nil else { return [] }
        var files: [MCPToolContent] = []
        for link in links {
            // The answer stands without it.
            guard let response = try? await sendRequest(method: "resources/read", params: ["uri": AnyCodable(link)], timeout: 30),
                  let result = response.result?.jsonValue as? [String: Any] else { continue }
            for file in result["contents"] as? [[String: Any]] ?? [] {
                guard let data = try? encoder.encode(AnyCodable(["type": "resource", "resource": file])),
                      let block = try? decoder.decode(MCPToolContent.self, from: data) else { continue }
                files.append(block)
            }
        }
        try Task.checkCancellation()
        return files
    }

    /// The error of a tool that can't run until something was done on a web
    /// page, such as connecting an account (protocol 2025-11-25).
    private static let pageNeededCode = -32042

    /// Shows the pages a tool needs visited first. False when one wasn't, or
    /// can't be shown: the server's own error then says what was missing.
    private func openPages(neededBy data: Any?) async -> Bool {
        guard let onQuestion,
              let pages = (data as? [String: Any])?["elicitations"] as? [[String: Any]], !pages.isEmpty else { return false }
        for page in pages {
            guard var question = MCPQuestion(server: config.name, params: page), case .page = question.content else { return false }
            question.asksWhenDone = true
            guard case .accept = await onQuestion(question) else { return false }
        }
        return true
    }

    /// The answers to what a tool of the newest protocol asks for before it
    /// can go on. nil when there's something among it that can't be asked.
    private func answers(to requests: [String: Any]) async -> [String: Any]? {
        guard !requests.isEmpty else { return [:] }
        guard let onQuestion else { return nil }
        var asked: [(key: String, question: MCPQuestion)] = []
        for (key, request) in requests.sorted(by: { $0.key < $1.key }) {
            guard let request = request as? [String: Any], request["method"] as? String == "elicitation/create",
                  var question = MCPQuestion(
                    server: config.name, params: request["params"] as? [String: Any] ?? [:], raw: lastAsking
                  ) else { return nil }
            question.asksWhenDone = true
            asked.append((key, question))
        }
        var answers: [String: Any] = [:]
        for (key, question) in asked { answers[key] = question.result(await onQuestion(question)) }
        return answers
    }

    /// A response's result, or the server's own error when it sent one. The
    /// error used to be dropped, so every failure read "Empty … response".
    nonisolated static func result(of response: JSONRPCResponse, method: String) throws -> AnyCodable {
        if let error = response.error {
            throw MCPError.serverError(error.message)
        }
        guard let result = response.result else {
            throw MCPError.serverError("Empty \(method) response")
        }
        return result
    }

    // MARK: - Private Methods

    private func connectStdio(command: String, args: [String], env: [String: String]?) async throws {
        // Resolve the executable: if a bare name like "npx" or "node" was
        // provided, hunt down the absolute path via PATH; otherwise trust
        // the literal path. Without this the user has to type out
        // /usr/local/bin/npx or /opt/homebrew/bin/npx which differs per machine.
        let resolved = try Self.resolveExecutable(command)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: resolved)
        process.arguments = args.map(MCPCommandLine.expandingTilde)

        // Carry through the user's PATH (discovered from a login shell so
        // version managers like nvm/fnm/volta/mise resolve) so the launched
        // process can find node, python, etc. when shelling out further.
        var mergedEnv = ProcessInfo.processInfo.environment
        let userPath = Self.userShellPath().joined(separator: ":")
        let existingPath = mergedEnv["PATH"] ?? ""
        mergedEnv["PATH"] = existingPath.isEmpty ? userPath : "\(userPath):\(existingPath)"
        if let env = env {
            mergedEnv = mergedEnv.merging(env) { _, new in new }
        }
        process.environment = mergedEnv

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()

        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        // A server can exit between our check and our write. Writing to its
        // closed stdin would raise SIGPIPE, which ends the whole app; with
        // this the write just throws and the request fails.
        _ = fcntl(stdinPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)

        self.process = process
        self.stdinPipe = stdinPipe
        self.stdoutPipe = stdoutPipe

        // If the child dies (bad package, missing binary, crash), fail any
        // in-flight requests immediately so connect() returns instead of
        // hanging forever in the initialize handshake.
        process.terminationHandler = { [weak self] proc in
            let code = proc.terminationStatus
            Task { await self?.handleProcessTermination(of: proc, exitCode: code) }
        }

        do {
            try process.run()
        } catch {
            // Drain whatever stderr produced before the exec failed so the
            // user sees the real error rather than a generic NSError.
            let stderrData = try? stderrPipe.fileHandleForReading.readToEnd()
            let stderrMsg = stderrData.flatMap { String(data: $0, encoding: .utf8) }?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let detail = stderrMsg.isEmpty ? error.localizedDescription : stderrMsg
            throw MCPError.transportError("Failed to launch '\(resolved)': \(detail)")
        }

        MCPProcessRegistry.shared.register(process)

        startReadingStdout(stdoutPipe)
        startReadingStderr(stderrPipe)
    }

    /// Locates an executable by name using the user's real shell PATH.
    /// Returns the input unchanged if it's already an absolute path.
    static func resolveExecutable(_ command: String) throws -> String {
        if command.hasPrefix("/") {
            guard FileManager.default.isExecutableFile(atPath: command) else {
                throw MCPError.transportError("Not executable: \(command)")
            }
            return command
        }
        let searchPaths = userShellPath()
        for dir in searchPaths {
            let candidate = "\(dir)/\(command)"
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        throw MCPError.transportError("Could not find '\(command)' on PATH. Install it (e.g. “brew install node” for npx) or specify an absolute path.")
    }

    /// PATH from the user's login shell, cached. GUI apps launched from
    /// Finder/launchd get a stripped PATH that omits Homebrew, nvm, fnm,
    /// volta, mise, asdf etc. Spawning a login shell once at startup is
    /// the same trick Electron's `fix-path` and VSCode use.
    private static let _cachedShellPath: [String] = computeUserShellPath()

    static func userShellPath() -> [String] { _cachedShellPath }

    /// Prefix of the line carrying PATH, so whatever else an interactive
    /// shell prints (a greeting, a fortune, a version manager's notice)
    /// isn't taken for directories.
    nonisolated static let pathMarker = "__LOCALMIND_PATH__"

    /// The directories in the shell's PATH report, or none if it has no
    /// marked line.
    nonisolated static func parseShellPath(_ output: String) -> [String] {
        guard let line = output.split(whereSeparator: \.isNewline).last(where: { $0.hasPrefix(pathMarker) }) else {
            return []
        }
        return line.dropFirst(pathMarker.count)
            .split(separator: ":")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private static func computeUserShellPath() -> [String] {
        let fallback = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        guard FileManager.default.isExecutableFile(atPath: shell) else { return fallback }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: shell)
        // -i forces interactive so .zshrc/.bashrc run; -l adds login shell
        // so .zprofile/.bash_profile run too. Both are needed because version
        // managers split their PATH exports across these files differently.
        proc.arguments = ["-ilc", "printf '\\n\(pathMarker)%s\\n' \"$PATH\""]
        let out = Pipe()
        proc.standardOutput = out
        proc.standardError = FileHandle.nullDevice
        proc.standardInput = FileHandle.nullDevice

        // Read while the shell runs, so a chatty profile can't fill the pipe
        // and stall it, and give up after a while: a profile that waits on
        // something would otherwise hold up every server's connect for good.
        let finished = DispatchSemaphore(value: 0)
        let output = LockedData()
        do {
            try proc.run()
        } catch {
            return fallback
        }
        DispatchQueue.global(qos: .userInitiated).async {
            output.set((try? out.fileHandleForReading.readToEnd()) ?? Data())
            finished.signal()
        }
        guard finished.wait(timeout: .now() + 10) == .success else {
            proc.terminate()
            Self.logger.notice("Login shell took too long to report PATH; using defaults")
            return fallback
        }

        let discovered = parseShellPath(String(decoding: output.get(), as: UTF8.self))

        // Union: shell-discovered first, then the common fallbacks for anything missing.
        var seen = Set<String>()
        var result: [String] = []
        for dir in discovered + fallback where seen.insert(dir).inserted {
            result.append(dir)
        }
        return result.isEmpty ? fallback : result
    }

    private func startReadingStderr(_ pipe: Pipe) {
        // Capture server stderr into the per-client ring buffer so the UI
        // can show it on demand. Also mirrored to the system log at debug
        // level for developers.
        let lines = PipeLines.stream(from: pipe.fileHandleForReading)
        stderrTask = Task.detached(priority: .utility) { [weak self] in
            // Ends when the process exits and closes its end of the pipe.
            for await line in lines {
                guard let self, !Task.isCancelled else { break }
                await self.appendLog(.init(timestamp: Date(), source: .stderr, text: line))
                Self.logger.debug("[\(self.config.name, privacy: .public) stderr] \(line)")
            }
        }
    }

    /// Append a line to the bounded log buffer, dropping the oldest if
    /// we've hit the cap.
    private func appendLog(_ line: MCPLogLine) {
        logLines.append(line)
        if logLines.count > Self.maxLogLines {
            logLines.removeFirst(logLines.count - Self.maxLogLines)
        }
    }

    /// Snapshot of the recent log lines for UI display.
    func recentLogs() -> [MCPLogLine] { logLines }

    /// Wipe the log buffer (UI "Clear" action).
    func clearLogs() { logLines.removeAll() }

    private func connectHTTP(url: String, headers: [String: String]?) async throws {
        guard let parsed = URL(string: url) else {
            throw MCPError.transportError("Invalid HTTP URL: \(url)")
        }
        httpURL = parsed
        httpExtraHeaders = headers ?? [:]
        httpSessionID = nil
        httpProtocolVersion = nil
        // No socket to open — the initialize handshake driven by connect()
        // will perform the first POST and surface any reachability errors.
    }

    private func startReadingStdout(_ pipe: Pipe) {
        let lines = PipeLines.stream(from: pipe.fileHandleForReading)
        readerTask = Task { [weak self] in
            for await line in lines {
                guard let self, !Task.isCancelled else { break }
                await self.handleIncomingLine(line)
            }
        }
    }

    /// Feeds one line through the same path as a line read from stdout.
    func handleIncomingLineForTesting(_ line: String) async {
        await handleIncomingLine(line)
    }

    private func handleIncomingLine(_ line: String) async {
        // Anything that isn't JSON-RPC (log noise on stdout, say) is ignored.
        guard let data = line.data(using: .utf8) else { return }
        // Protocol version 2025-03-26 lets a server send several messages
        // together, as an array.
        if line.first(where: { !$0.isWhitespace }) == "[" {
            guard let messages = try? decoder.decode([AnyCodable].self, from: data) else { return }
            for message in messages {
                guard message.value is [String: Any], let json = try? encoder.encode(message) else { continue }
                await handleIncomingLine(String(decoding: json, as: UTF8.self))
            }
            return
        }
        guard let envelope = try? decoder.decode(JSONRPCEnvelope.self, from: data) else { return }

        // A message with a method comes from the server's side of the
        // conversation: a request of its own (with an id) or a notification.
        // Only the rest answer us. A server's request — a ping — used to be
        // read as the answer to whichever of ours had the same id, resolving
        // it with nothing, and the server never got its reply.
        if let method = envelope.method {
            let params = (try? decoder.decode(JSONRPCNotification.self, from: data))?.params ?? [:]
            if let id = envelope.id, method == "elicitation/create", onQuestion != nil {
                answerQuestion(id: id, params: params.mapValues(\.jsonValue), raw: line)
            } else if let id = envelope.id {
                await answerServerRequest(id: id, method: method)
            } else {
                handleNotification(method: method, params: params)
            }
            return
        }
        if line.contains("\"inputRequests\"") { lastAsking = line }
        if let response = try? decoder.decode(JSONRPCResponse.self, from: data) {
            await handleResponse(response)
        }
    }

    /// Asks the person, away from the reader: it goes on reading meanwhile.
    private func answerQuestion(id: JSONRPCID, params: [String: Any], raw: String) {
        let question = MCPQuestion(server: config.name, params: params, raw: raw)
        guard let question, let onQuestion else {
            let refusal = JSONRPCError(code: -32602, message: "LocalMind can't show this question", data: nil)
            Task { await self.send(JSONRPCResponse(jsonrpc: "2.0", id: id, result: nil, error: refusal)) }
            return
        }
        // A window out of nowhere, for no tool anyone ran, isn't answered.
        let isExpected = !runningTools.isEmpty
        questions[id] = Task { [weak self] in
            let answer = isExpected ? await onQuestion(question) : .cancel
            await self?.answered(id, question, with: answer)
        }
    }

    private func answered(_ id: JSONRPCID, _ question: MCPQuestion, with answer: MCPQuestion.Answer) async {
        // Taken back by the server, or by stopping the tool that asked.
        guard questions.removeValue(forKey: id) != nil else { return }
        lastAnswered = Date()
        await send(JSONRPCResponse(jsonrpc: "2.0", id: id, result: AnyCodable(question.result(answer)), error: nil))
    }

    private func withdrawQuestions() {
        for task in questions.values { task.cancel() }
        questions.removeAll()
    }

    private func answerServerRequest(id: JSONRPCID, method: String) async {
        await send(Self.reply(toServerRequest: method, id: id))
    }

    private func send(_ reply: JSONRPCResponse) async {
        guard let data = try? encoder.encode(reply),
              let json = String(data: data, encoding: .utf8) else { return }
        try? await writeToTransport(json + "\n")
    }

    /// The answer to a request the server sent us: an empty result for a
    /// ping, "method not found" for anything we don't offer.
    nonisolated static func reply(toServerRequest method: String, id: JSONRPCID) -> JSONRPCResponse {
        if method == "ping" {
            return JSONRPCResponse(jsonrpc: "2.0", id: id, result: AnyCodable([String: Any]()), error: nil)
        }
        return JSONRPCResponse(
            jsonrpc: "2.0", id: id, result: nil,
            error: JSONRPCError(code: -32601, message: "Method not found: \(method)", data: nil)
        )
    }

    private func handleResponse(_ response: JSONRPCResponse) async {
        pendingTimeouts.removeValue(forKey: response.id)?.cancel()
        if let continuation = pendingRequests.removeValue(forKey: response.id) {
            continuation.resume(returning: response)
        }
    }

    /// Called when the spawned MCP server process exits. Fails any pending
    /// JSON-RPC requests so callers like connect() unblock instead of
    /// waiting forever on a process that's no longer there.
    private func handleProcessTermination(of ended: Process, exitCode: Int32) async {
        // Its last words can still be on their way, and usually say why.
        try? await Task.sleep(for: .milliseconds(200))
        // Disconnected, or already replaced by another: nothing here is its.
        guard process === ended else { return }
        for task in pendingTimeouts.values { task.cancel() }
        pendingTimeouts.removeAll()
        let pending = pendingRequests
        pendingRequests.removeAll()
        let msg = MCPExitReason.message(
            status: exitCode, stderr: logLines.filter { $0.source == .stderr }.suffix(60).map(\.text)
        )
        appendLog(.init(timestamp: Date(), source: .transport, text: msg))
        let err = MCPError.transportError(msg)
        for (_, cont) in pending {
            cont.resume(throwing: err)
        }
        readerTask?.cancel()
        readerTask = nil
        // Not stderrTask: the pipe closes with the process, ending it, and its
        // last lines are usually the error that explains the exit.
        if case .connected = state {
            let failureMsg = "Server process exited unexpectedly (status \(exitCode))."
            state = .failed(failureMsg)
            onUnexpectedFailure?(failureMsg)
        }
    }

    private func handleNotification(method: String, params: [String: AnyCodable]) {
        switch method {
        case "notifications/tools/list_changed", "notifications/prompts/list_changed":
            onToolsChanged?()
        case "notifications/cancelled":
            // The server no longer wants an answer to its question.
            let id: JSONRPCID
            switch params["requestId"]?.jsonValue {
            case let number as Int: id = .number(number)
            case let text as String: id = .string(text)
            default: return
            }
            questions.removeValue(forKey: id)?.cancel()
        default:
            break
        }
    }

    private func sendInitialize() async throws -> MCPInitializeResponse {
        // Remote servers are asked for a version that has the transport they
        // speak: the oldest one, asked for before, predates it, and a server
        // may turn it down. Either way the server answers with its choice.
        var isRemote = false
        if case .http = config.transport { isRemote = true }
        httpProtocolVersion = nil
        let request = MCPInitializeRequest(
            protocolVersion: isRemote ? "2025-11-25" : "2024-11-05",
            // No roots: LocalMind has none to offer. Claiming the capability
            // invited servers to ask for them, and the request went unanswered.
            capabilities: MCPClientCapabilities(roots: nil, sampling: nil),
            clientInfo: MCPImplementation(name: "LocalMind", version: "1.0.0")
        )

        let params: [String: AnyCodable] = [
            "protocolVersion": AnyCodable(request.protocolVersion),
            "capabilities": AnyCodable(MCPStateless.capabilities(answersQuestions: onQuestion != nil)),
            "clientInfo": AnyCodable(["name": request.clientInfo.name, "version": request.clientInfo.version])
        ]

        // Measured: this server answers in ~2s warm and ~8s cold with a warm
        // npm cache. A first-ever `npx -y` install on a slow connection, or a
        // machine under load, is far slower — and the old 20s bound turned
        // that into "the package may not exist", which sends the user looking
        // for a problem that isn't there. 90s is long enough that a timeout
        // really does mean a dead handshake, and the cost of being wrong is
        // only a slower failure on a screen that already says "Connecting…".
        //
        // Enforced per-request inside `sendRequest`, which cleans up the
        // pending continuation on expiry (the old TaskGroup race leaked it).
        let response = try await sendRequest(method: "initialize", params: params, timeout: initializeTimeout)
        if let error = response.error {
            throw MCPError.serverError(error.message)
        }
        guard let result = response.result else {
            throw MCPError.serverError("Empty initialize response")
        }
        let data = try encoder.encode(result)
        guard let answer = try? decoder.decode(MCPInitializeResponse.self, from: data) else {
            throw MCPError.decodeError("The server answered, but not the way an MCP server introduces itself.")
        }
        if isRemote { httpProtocolVersion = answer.protocolVersion }
        return answer
    }

    /// Sends a JSON-RPC request and waits for its response, failing after
    /// `timeout` seconds. Every request is timed out — not just `initialize` —
    /// because a connected-but-silent server (process alive, so the
    /// termination handler never fires) would otherwise wedge `tools/call`
    /// and `tools/list` indefinitely.
    private func sendRequest(method: String, params: [String: AnyCodable]?, timeout: Double? = nil) async throws -> JSONRPCResponse {
        let timeout = timeout ?? requestTimeout
        let id = nextRequestID()
        var params = params
        var headers: [String: String] = [:]
        if isStateless {
            headers = statelessHeaders(method: method, params: params ?? [:])
            params = params ?? [:]
            params?["_meta"] = AnyCodable(MCPStateless.meta(clientVersion: "1.0.0", answersQuestions: onQuestion != nil))
        }
        let request = JSONRPCRequest(id: id, method: method, params: params)
        let data = try encoder.encode(request)
        let jsonString = String(data: data, encoding: .utf8)! + "\n"

        if method == "tools/call" { runningTools.insert(id) }
        defer {
            // What it asked is of no use once nothing runs.
            if runningTools.remove(id) != nil, runningTools.isEmpty { withdrawQuestions() }
        }
        try await writeToTransport(jsonString, requestID: id, headers: headers)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pendingRequests[id] = continuation
                pendingTimeouts[id] = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                    if Task.isCancelled { return }
                    await self?.timeoutRequest(id, method: method, seconds: timeout)
                }
            }
        } onCancel: {
            // Only what the user can stop. The rest is quick, and connecting
            // isn't tied to whichever task happened to ask for it.
            guard method == "tools/call" else { return }
            Task { [weak self] in await self?.cancelRequest(id) }
        }
    }

    private func statelessHeaders(method: String, params: [String: AnyCodable]) -> [String: String] {
        let name = ["tools/call", "prompts/get"].contains(method) ? params["name"]?.jsonValue as? String
            : method == "resources/read" ? params["uri"]?.jsonValue as? String : nil
        return MCPStateless.headers(
            method: method, name: name, parameters: method == "tools/call" ? name.flatMap { headerParameters[$0] } ?? [] : [],
            arguments: params["arguments"]?.jsonValue as? [String: Any] ?? [:]
        )
    }

    /// Gives up on a request whose answer was stopped, and tells the server.
    /// A long search or command used to carry on there regardless, holding up
    /// the next one, and was waited for until it finished.
    private func cancelRequest(_ id: JSONRPCID) async {
        guard let continuation = pendingRequests.removeValue(forKey: id) else { return }
        pendingTimeouts.removeValue(forKey: id)?.cancel()
        continuation.resume(throwing: CancellationError())
        await tellServerToStop(id, reason: "Stopped by the user")
    }

    /// Tells the server nobody is waiting for this request any more.
    private func tellServerToStop(_ id: JSONRPCID, reason: String) async {
        if isStateless, case .http = transport {
            // There, closing the connection is what says so.
            if let post = httpRequestTasks[id] { httpInFlight[post]?.cancel() }
            return
        }
        let requestID: AnyCodable
        switch id {
        case .number(let number): requestID = AnyCodable(number)
        case .string(let string): requestID = AnyCodable(string)
        case .null: return
        }
        let notification = JSONRPCNotification(
            jsonrpc: "2.0", method: "notifications/cancelled",
            params: ["requestId": requestID, "reason": AnyCodable(reason)]
        )
        guard let data = try? encoder.encode(notification) else { return }
        try? await writeToTransport(String(decoding: data, as: UTF8.self) + "\n")
    }

    /// Fails a single in-flight request that outran its timeout, cleaning up
    /// both maps so nothing leaks. No-op if the response already arrived.
    private func timeoutRequest(_ id: JSONRPCID, method: String, seconds: Double) async {
        // The time someone takes to answer the tool's question isn't the
        // tool's: it gets its full time again after.
        let sinceAnswer = Date().timeIntervalSince(lastAnswered)
        if runningTools.contains(id), pendingRequests[id] != nil, !questions.isEmpty || sinceAnswer < seconds {
            let wait = questions.isEmpty ? seconds - sinceAnswer : seconds
            pendingTimeouts[id] = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(max(wait, 0.05) * 1_000_000_000))
                if Task.isCancelled { return }
                await self?.timeoutRequest(id, method: method, seconds: seconds)
            }
            return
        }
        pendingTimeouts.removeValue(forKey: id)
        guard let continuation = pendingRequests.removeValue(forKey: id) else { return }
        // Deliberately doesn't assert *why*. The old wording blamed a missing
        // package, which is only one cause among several (slow first install,
        // a machine under load, a server that stalled after starting) and sent
        // people chasing the wrong thing.
        let detail = method == "initialize"
            ? "The server started but never completed the handshake. If it installs on first run, try again — the download may still have been in progress."
            : "The server didn't respond. It may have stalled; reconnecting usually clears it."
        continuation.resume(throwing: MCPError.transportError(
            "Timed out after \(Int(seconds))s waiting for '\(method)'. \(detail)"
        ))
        // It would carry on otherwise, holding up the next call. The spec
        // doesn't let initialize be cancelled.
        if method != "initialize" { await tellServerToStop(id, reason: "Timed out") }
    }

    private func nextRequestID() -> JSONRPCID {
        requestIDCounter += 1
        return .number(requestIDCounter)
    }

    /// `requestID` is the request being sent, if it is one: over HTTP a
    /// failed POST fails that request and no other.
    private func writeToTransport(_ string: String, requestID: JSONRPCID? = nil, headers: [String: String] = [:]) async throws {
        guard let data = string.data(using: .utf8) else { return }

        switch transport {
        case .stdio:
            try stdinPipe?.fileHandleForWriting.write(contentsOf: data)
        case .http:
            // Fire the POST as a child task so the caller (sendRequest)
            // returns immediately and waits on its pendingRequests
            // continuation, matching the stdio model.
            let id = UUID()
            if let requestID { httpRequestTasks[requestID] = id }
            httpInFlight[id] = Task {
                await self.performHTTPPost(body: data, requestID: requestID, headers: headers)
                self.httpInFlight[id] = nil
                if let requestID { self.httpRequestTasks[requestID] = nil }
            }
        }
    }

    /// A request to the server with everything but its body, and the sign-in
    /// token it carries, if any.
    private func authorizedRequest(
        _ method: String, headers: [String: String], refusedToken: String? = nil
    ) async -> (URLRequest, String?)? {
        guard let url = httpURL else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = method
        if method == "POST" { req.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        req.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        for (k, v) in httpExtraHeaders { req.setValue(v, forHTTPHeaderField: k) }
        if let sid = httpSessionID { req.setValue(sid, forHTTPHeaderField: "Mcp-Session-Id") }
        if let httpProtocolVersion { req.setValue(httpProtocolVersion, forHTTPHeaderField: "MCP-Protocol-Version") }
        for (name, value) in headers { req.setValue(value, forHTTPHeaderField: name) }
        // A bearer token from an OAuth sign-in, refreshed if it's near expiry.
        // A user-supplied Authorization header still wins, so an API key typed
        // in by hand keeps working.
        guard !hasOwnAuthorization,
              let token = await MCPOAuthService.shared.validToken(for: config.name, serverURL: url, refused: refusedToken) else {
            return (req, nil)
        }
        req.setValue(token.authorizationHeader, forHTTPHeaderField: "Authorization")
        return (req, token.accessToken)
    }

    /// Posts a single JSON-RPC frame and routes the response back through
    /// `handleIncomingLine` so the rest of the client doesn't need to know
    /// which transport it's running on. Supports both plain JSON responses
    /// and SSE streams (which a Streamable-HTTP server can return when it
    /// wants to push multiple events for a single request).
    private func performHTTPPost(
        body: Data, requestID: JSONRPCID? = nil, headers: [String: String] = [:],
        isRetry: Bool = false, refusedToken: String? = nil
    ) async {
        let sentSessionID = httpSessionID
        guard var (req, sentToken) = await authorizedRequest("POST", headers: headers, refusedToken: refusedToken),
              let url = req.url else { return }
        req.httpBody = body

        var events = ServerSentEventParser()
        do {
            let (bytes, response) = try await httpSession.bytes(for: req)
            guard let http = response as? HTTPURLResponse else { return }

            if !isStateless, let sid = http.value(forHTTPHeaderField: "Mcp-Session-Id") {
                httpSessionID = sid
            }

            // 202 Accepted = notification, no body to read.
            if http.statusCode == 202 { return }

            // A server that restarted, or let an idle session expire, answers
            // 404 to the session it no longer knows. The spec's remedy is a
            // new initialize and the request again; without it every tool
            // call failed until the server was reconnected by hand.
            if http.statusCode == 404, let sentSessionID, !isRetry, case .connected = state {
                if await reestablishSession(replacing: sentSessionID) {
                    await performHTTPPost(body: body, requestID: requestID, headers: headers, isRetry: true)
                } else {
                    failRequest(requestID, with: MCPError.transportError(
                        "The server ended the session and a new one couldn't be started. Use Reconnect on this server in Settings → MCP."
                    ))
                }
                return
            }

            // The sign-in's token was turned down before it looked expired:
            // get a new one and ask again, once. This used to ask the user to
            // sign in again each time.
            if http.statusCode == 401, let sentToken, refusedToken == nil,
               let renewed = await MCPOAuthService.shared.validToken(for: config.name, serverURL: url, refused: sentToken),
               renewed.accessToken != sentToken {
                await performHTTPPost(body: body, requestID: requestID, headers: headers, isRetry: isRetry, refusedToken: sentToken)
                return
            }

            if !(200...299).contains(http.statusCode) {
                var errorBody = ""
                for try await line in bytes.serverLines {
                    errorBody += line
                    if errorBody.count > 20_000 { break }
                }
                refusedStatus = http.statusCode
                let challenge = hasOwnAuthorization ? nil : MCPSignInChallenge(
                    status: http.statusCode, header: http.value(forHTTPHeaderField: "WWW-Authenticate")
                )
                if let challenge { await MCPOAuthService.shared.note(challenge, from: config.name) }
                // A stateless server's own errors come with a 400 or 404.
                if isStateless, challenge == nil, let requestID,
                   let answer = try? decoder.decode(JSONRPCErrorBody.self, from: Data(errorBody.utf8)) {
                    await handleResponse(JSONRPCResponse(jsonrpc: "2.0", id: requestID, result: nil, error: answer.error))
                    return
                }
                failRequest(requestID, with: MCPError.transportError(
                    Self.httpFailureMessage(
                        status: http.statusCode, body: errorBody, challenge: challenge, hasOwnKey: hasOwnAuthorization
                    )
                ))
                return
            }

            if Self.isEventStream(http) {
                // Each event is one JSON-RPC message, handled as it arrives.
                // A server may send progress or log notifications before the
                // answer; they used to be read as one message with it, which
                // didn't parse, so the request timed out.
                for try await line in bytes.serverLines {
                    if let event = events.feed(line) { await handleIncomingLine(event) }
                }
                if let event = events.finish() { await handleIncomingLine(event) }
            } else {
                // Plain JSON response — collect the whole body and dispatch.
                var collected = Data()
                for try await byte in bytes { collected.append(byte) }
                if let line = String(data: collected, encoding: .utf8) {
                    await handleIncomingLine(line)
                }
            }
            if let requestID, !isStateless { await resume(requestID, events) }
            failRequest(requestID, with: MCPError.transportError("The server closed the connection without answering."))
        } catch {
            if let requestID, !isStateless { await resume(requestID, events) }
            failRequest(requestID, with: MCPError.transportError("HTTP request failed: \(error.localizedDescription)"))
        }
    }

    /// Starts a new session after the server dropped `staleID`. Requests that
    /// failed on the same stale session share one recovery.
    private func reestablishSession(replacing staleID: String) async -> Bool {
        if let running = sessionRecovery { return await running.value }
        // Another request already recovered: just retry with the new session.
        if let current = httpSessionID, current != staleID { return true }
        let recovery = Task { () -> Bool in
            self.httpSessionID = nil
            do {
                let answer = try await self.sendInitialize()
                try await self.sendInitializedNotification()
                await self.listenForEvents(answer.capabilities)
                return true
            } catch {
                return false
            }
        }
        sessionRecovery = recovery
        let recovered = await recovery.value
        sessionRecovery = nil
        return recovered
    }

    /// What to tell the user about a failed POST to a remote server.
    nonisolated static func httpFailureMessage(
        status: Int, body: String, challenge: MCPSignInChallenge? = nil, hasOwnKey: Bool = false
    ) -> String {
        if let challenge, challenge.needsMoreAccess {
            let wanted = challenge.scopes.isEmpty ? "" : " (\(challenge.scopes.joined(separator: ", ")))"
            return "HTTP \(status): this needs more access than you signed in with\(wanted). Use Sign In Again… on this server in Settings → MCP."
        }
        if hasOwnKey, status == 401 || status == 403 {
            let detail = ServerErrorText.message(in: body).map { " It says: \($0)" } ?? ""
            return "HTTP \(status): the server didn't accept the Authorization header set for it. Check the key under Edit in Settings → MCP.\(detail)"
        }
        switch status {
        case 401, 403:
            return "HTTP \(status): the server wants you to sign in. Use Sign In… on this server in Settings → MCP, or add an Authorization header."
        case 404, 405:
            return "HTTP \(status): nothing at this address takes MCP requests. Check the URL — it's the server's MCP endpoint, often ending in /mcp. Servers that only offer the older SSE transport aren't supported."
        default:
            if let message = ServerErrorText.message(in: body) {
                return "HTTP \(status): \(message)"
            }
            return "HTTP \(status) from server"
        }
    }

    /// Fails one request, if it's still waiting. A failed POST used to fail
    /// every request in flight, so one bad tool call took down the others
    /// running beside it.
    private func failRequest(_ id: JSONRPCID?, with error: Error) {
        guard let id, let continuation = pendingRequests.removeValue(forKey: id) else { return }
        pendingTimeouts.removeValue(forKey: id)?.cancel()
        continuation.resume(throwing: error)
    }

    private func failAllPending(with error: Error) {
        for task in pendingTimeouts.values { task.cancel() }
        pendingTimeouts.removeAll()
        let pending = pendingRequests
        pendingRequests.removeAll()
        for (_, cont) in pending { cont.resume(throwing: error) }
    }
}

nonisolated enum MCPError: Error, LocalizedError, Sendable {
    case notConnected
    case notImplemented(String)
    case transportError(String)
    case decodeError(String)
    case serverError(String)

    var errorDescription: String? {
        switch self {
        case .notConnected: return "MCP client not connected"
        case .notImplemented(let msg): return "Not implemented: \(msg)"
        case .transportError(let msg): return "Transport error: \(msg)"
        case .decodeError(let msg): return "Decode error: \(msg)"
        case .serverError(let msg): return "Server error: \(msg)"
        }
    }
}