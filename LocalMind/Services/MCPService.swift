//
//  MCPService.swift
//  LocalMind
//
//  Created by Radoslav Slavov on 27.06.26.
//

import Foundation

/// MainActor-isolated because all consumers (SwiftUI views, AIServiceManager
/// from main actor) read its observable state on the main actor. The
/// previous `Sendable` declaration on a mutable class was a lie that
/// happened to compile.
@Observable
@MainActor
final class MCPService {
    private var clients: [String: MCPClient] = [:]
    private var serverConfigs: [MCPServerConfig] = []
    private let dataStore: DataStore

    var availableTools: [MCPTool] = []
    var connectionStates: [String: MCPConnectionState] = [:]

    /// Maps the *exposed* tool name (server-namespaced, model-safe) back to
    /// the originating server and the server's raw tool name. Built when
    /// `refreshTools` runs so we don't have to parse a separator out of
    /// the exposed name — that's how the old `_`-split broke when a server
    /// name happened to contain an underscore.
    private var toolRoute: [String: (serverName: String, originalName: String)] = [:]

    /// Per-server set of *raw* tool names the user has hidden. Filtered
    /// out of `availableTools` (so the model never sees them) but the
    /// underlying server still advertises them, so re-enabling is free.
    private var disabledTools: [String: Set<String>] = [:]

    /// All tools (enabled + disabled) per server. Drives the per-tool
    /// toggle sheet so it can show greyed-out rows for disabled ones.
    private(set) var allToolsByServer: [String: [MCPTool]] = [:]

    /// Newest-last record of every tool call the model attempted this session.
    /// Capped so a runaway agent loop can't grow it without bound. Session-only
    /// by design — a fresh launch starts with a clean slate.
    private(set) var auditLog: [MCPToolCallRecord] = []
    private static let maxAuditRecords = 250

    /// The tool call currently awaiting the user's approve/deny decision. The
    /// UI binds to this and invokes `respond`. Additional requests that arrive
    /// while one is showing wait in `approvalQueue` — the arena runs agents
    /// concurrently, so tool calls are no longer strictly sequential and a
    /// single slot would drop (and hang) all but the last.
    var pendingApproval: MCPToolApprovalRequest?
    private var approvalQueue: [MCPToolApprovalRequest] = []

    /// Exposed tool names the user chose to "always allow", persisted across
    /// launches. Revocable in one tap from MCP settings.
    private var autoApprovedTools: Set<String> = []

    /// Scheduled reconnect tasks, keyed by server name. Canceled when the
    /// user disables a server or a connect attempt finally succeeds.
    private var retryTasks: [String: Task<Void, Never>] = [:]
    /// How many consecutive failures we've seen per server — used to pick
    /// the next backoff bucket.
    private var retryAttempts: [String: Int] = [:]
    /// Backoff schedule (seconds). After exhausting the list we cap at the
    /// last entry, so a long-down server polls forever at the slow rate.
    private static let backoffSchedule: [UInt64] = [5, 15, 60, 300]

    init(dataStore: DataStore) {
        self.dataStore = dataStore
        loadConfigs()
        loadDisabledTools()
        loadAutoApprovedTools()

        // XCTest hosts this app to run the suite, so without this guard every
        // test run spawned one server process per configured server — the
        // developer's real MCP setup, launched a dozen node and python
        // processes at a time, for tests that never touch MCP. Beyond being
        // wasteful, the contention made unrelated timeouts fire and left the
        // machine littered with servers.
        guard NSClassFromString("XCTestCase") == nil else { return }
        Task { await connectAll() }
    }

    private func loadDisabledTools() {
        guard let data = UserDefaults.standard.data(forKey: "mcpDisabledTools"),
              let decoded = try? JSONDecoder().decode([String: [String]].self, from: data) else {
            return
        }
        disabledTools = decoded.mapValues(Set.init)
    }

    private func saveDisabledTools() {
        let serializable = disabledTools.mapValues { Array($0).sorted() }
        if let data = try? JSONEncoder().encode(serializable) {
            UserDefaults.standard.set(data, forKey: "mcpDisabledTools")
        }
    }

    private func loadAutoApprovedTools() {
        if let names = UserDefaults.standard.array(forKey: "mcpAutoApprovedTools") as? [String] {
            autoApprovedTools = Set(names)
        }
    }

    private func saveAutoApprovedTools() {
        UserDefaults.standard.set(Array(autoApprovedTools).sorted(), forKey: "mcpAutoApprovedTools")
    }

    /// How many tools the user has granted standing "always allow" approval to.
    var approvedToolCount: Int { autoApprovedTools.count }

    /// Names of connected tools that will execute without an approval prompt —
    /// either the global approval requirement is off, or the user granted the
    /// tool standing approval. Team runs only expose these, so four agents
    /// can't race each other through one approval dialog.
    var toolNamesNotRequiringApproval: [String] {
        let requireApproval = UserDefaults.standard.object(forKey: "mcpRequireApproval") as? Bool ?? true
        let names = availableTools.map(\.name)
        if !requireApproval { return names }
        return names.filter { autoApprovedTools.contains($0) }
    }

    /// Revoke every standing approval so each tool must be confirmed again.
    func resetApprovedTools() {
        autoApprovedTools.removeAll()
        saveAutoApprovedTools()
    }

    private func loadConfigs() {
        if let data = UserDefaults.standard.data(forKey: "mcpServerConfigs"),
           let configs = try? JSONDecoder().decode([MCPServerConfig].self, from: data) {
            serverConfigs = configs.map(Self.migrate)
            saveConfigs()
        } else {
            serverConfigs = []
        }
    }

    /// Cleans up older saved entries that point at things that no longer
    /// work: hardcoded npx paths, and the npm packages that upstream MCP
    /// removed (sqlite/git/fetch are now Python-only via uvx).
    // Internal (not private) so unit tests can call it directly. Still
    // namespaced under MCPService so no semantic surface change.
    nonisolated static func migrate(_ config: MCPServerConfig) -> MCPServerConfig {
        guard case .stdio(let command, let args, let env) = config.transport else { return config }

        var newCommand = command
        var newArgs = args

        // 1. Normalize absolute npx paths so the runtime resolver picks the
        //    right one for this machine.
        if command == "/usr/local/bin/npx" || command == "/opt/homebrew/bin/npx" {
            newCommand = "npx"
        }

        // 2. Rewrite removed-from-npm packages to their uvx equivalents.
        //    Pattern: `npx -y @modelcontextprotocol/server-X  …rest`  →
        //             `uvx mcp-server-X …rest`
        let deadPackages: [String: String] = [
            "@modelcontextprotocol/server-sqlite": "mcp-server-sqlite",
            "@modelcontextprotocol/server-git": "mcp-server-git",
            "@modelcontextprotocol/server-fetch": "mcp-server-fetch"
        ]
        if newCommand == "npx",
           let pkgIndex = newArgs.firstIndex(where: { deadPackages.keys.contains($0) }) {
            let pkg = newArgs[pkgIndex]
            let rest = Array(newArgs[(pkgIndex + 1)...])
            newCommand = "uvx"
            newArgs = [deadPackages[pkg]!] + rest
        }

        // 3. Rewrite npm packages that merely moved to a new name (command
        //    stays npx) — e.g. Brave's server left @modelcontextprotocol, whose
        //    old package is now deprecated/unpublished.
        let renamedPackages: [String: String] = [
            "@modelcontextprotocol/server-brave-search": "@brave/brave-search-mcp-server"
        ]
        if newCommand == "npx",
           let idx = newArgs.firstIndex(where: { renamedPackages.keys.contains($0) }) {
            newArgs[idx] = renamedPackages[newArgs[idx]]!
        }

        var fixed = config
        fixed.transport = .stdio(command: newCommand, args: newArgs, env: env)
        return fixed
    }

    private func saveConfigs() {
        if let data = try? JSONEncoder().encode(serverConfigs) {
            UserDefaults.standard.set(data, forKey: "mcpServerConfigs")
        }
    }

    func connectAll() async {
        // Parallel — one slow/dead server (e.g. npx fetching a missing
        // package) used to block the whole sidebar from coming up.
        await withTaskGroup(of: Void.self) { group in
            for config in serverConfigs where config.enabled {
                group.addTask { await self.connect(config: config) }
            }
        }
        await refreshTools()
    }

    func connect(config: MCPServerConfig) async {
        // Tear down any previous client for this server first. Without this a
        // retry replaced the dictionary entry and dropped the old client on the
        // floor — and dropping a client doesn't stop the process it spawned, so
        // every reconnect left another node/python server running. That
        // compounds: the orphans consume the CPU that made the server slow
        // enough to time out, which triggers another retry, which leaks again.
        if let existing = clients.removeValue(forKey: config.name) {
            await existing.disconnect()
        }

        let client = MCPClient(config: config)
        clients[config.name] = client

        // When a long-lived stdio child dies after we were already
        // connected, the client transitions to .failed on its own — but
        // MCPService also needs to know so it can sync state and kick off
        // a reconnect.
        let serverName = config.name
        await client.setOnUnexpectedFailure { [weak self] message in
            Task { @MainActor in
                guard let self = self else { return }
                self.connectionStates[serverName] = .failed(message)
                await self.refreshTools()
                if let cfg = self.serverConfigs.first(where: { $0.name == serverName && $0.enabled }) {
                    self.scheduleRetry(for: cfg)
                }
            }
        }

        do {
            try await client.connect()
            // Another connect for this server (a retry, the user's Reconnect,
            // a toggle) may have replaced this client while it was handshaking.
            // The newer attempt owns the server's state now.
            guard clients[config.name] === client else { return }
            connectionStates[config.name] = await client.connectionState
            // Success — drop any backoff state so the next failure starts fresh.
            retryAttempts.removeValue(forKey: config.name)
            retryTasks.removeValue(forKey: config.name)?.cancel()
        } catch {
            // A superseded attempt fails *because* the newer one tore it down.
            // Recording that as a failure overwrote the live attempt's state,
            // and scheduling a retry restarted a healthy server five seconds
            // later — which then superseded the next one.
            guard clients[config.name] === client else { return }
            connectionStates[config.name] = .failed(error.localizedDescription)
            scheduleRetry(for: config)
        }
    }

    /// Stops every server. Called when the app is quitting.
    ///
    /// A spawned server is a child process that outlives its parent — macOS
    /// reparents it rather than killing it — so without this, quitting
    /// LocalMind left a node or python process per configured server running
    /// until the user rebooted or killed them by hand.
    func disconnectAll() async {
        for task in retryTasks.values { task.cancel() }
        retryTasks.removeAll()
        retryAttempts.removeAll()
        for (name, client) in clients {
            await client.disconnect()
            connectionStates[name] = .disconnected
        }
        clients.removeAll()
    }

    func disconnect(config: MCPServerConfig) async {
        retryTasks.removeValue(forKey: config.name)?.cancel()
        retryAttempts.removeValue(forKey: config.name)
        await clients[config.name]?.disconnect()
        clients.removeValue(forKey: config.name)
        connectionStates[config.name] = .disconnected
        await refreshTools()
    }

    /// Schedule the next connect attempt with exponential backoff. Replaces
    /// any pending retry for the same server.
    private func scheduleRetry(for config: MCPServerConfig) {
        retryTasks[config.name]?.cancel()

        let attempts = retryAttempts[config.name] ?? 0
        let bucket = min(attempts, Self.backoffSchedule.count - 1)
        let delay = Self.backoffSchedule[bucket]
        retryAttempts[config.name] = attempts + 1

        let serverName = config.name
        retryTasks[serverName] = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: delay * 1_000_000_000)
            } catch {
                return // canceled — user toggled off or replaced the schedule.
            }
            guard let self = self else { return }
            // Only retry if the user hasn't disabled the server in the meantime.
            guard self.serverConfigs.first(where: { $0.name == serverName })?.enabled == true else { return }
            await self.connect(config: config)
            await self.refreshTools()
        }
    }

    func toggleServer(_ config: MCPServerConfig) async {
        if let index = serverConfigs.firstIndex(where: { $0.name == config.name }) {
            serverConfigs[index].enabled.toggle()
            saveConfigs()

            if serverConfigs[index].enabled {
                await connect(config: serverConfigs[index])
                await refreshTools()
            } else {
                await disconnect(config: config)
            }
        }
    }

    func addServer(_ config: MCPServerConfig) async {
        // Dedupe by name — replaces an existing entry instead of producing
        // two rows with the same id.
        if let existingIndex = serverConfigs.firstIndex(where: { $0.name == config.name }) {
            await disconnect(config: serverConfigs[existingIndex])
            serverConfigs[existingIndex] = config
        } else {
            serverConfigs.append(config)
        }
        saveConfigs()
        if config.enabled {
            await connect(config: config)
            await refreshTools()
        }
    }

    /// Force a fresh connection attempt — useful for the user's "Reconnect"
    /// action on a failed entry.
    func reconnect(_ config: MCPServerConfig) async {
        await disconnect(config: config)
        await connect(config: config)
        await refreshTools()
    }

    /// Number of tools currently exposed by a given server.
    ///
    /// Counted through the route map rather than by name prefix: exposed
    /// names are `slug(server)__tool`, so matching on the raw server name
    /// reported 0 for any server with a capital letter or a space in its name
    /// ("GitHub", "Brave Search") — most of the catalog.
    func toolCount(for serverName: String) -> Int {
        availableTools.filter { toolRoute[$0.name]?.serverName == serverName }.count
    }

    func removeServer(_ config: MCPServerConfig) async {
        await disconnect(config: config)
        serverConfigs.removeAll { $0.name == config.name }
        saveConfigs()
        await refreshTools()
    }

    func refreshTools() async {
        var enabledTools: [MCPTool] = []
        var allByServer: [String: [MCPTool]] = [:]
        var route: [String: (serverName: String, originalName: String)] = [:]
        for (serverName, client) in clients {
            if case .connected = await client.connectionState {
                do {
                    let tools = try await client.listTools()
                    allByServer[serverName] = tools
                    let slug = Self.slug(serverName)
                    let disabled = disabledTools[serverName] ?? []
                    for tool in tools {
                        let exposedName = "\(slug)__\(tool.name)"
                        // Always populate the route map so callTool works for
                        // any tool the user re-enables without needing a full
                        // refresh — only the *advertised* list is filtered.
                        route[exposedName] = (serverName, tool.name)
                        if disabled.contains(tool.name) { continue }
                        enabledTools.append(MCPTool(
                            name: exposedName,
                            description: tool.description,
                            inputSchema: tool.inputSchema
                        ))
                    }
                } catch {
                    print("MCPService: Failed to list tools from \(serverName): \(error)")
                }
            }
        }
        availableTools = enabledTools
        toolRoute = route
        allToolsByServer = allByServer
    }

    /// True when the named tool (raw, server-native) is currently exposed
    /// to the model.
    func isToolEnabled(server: String, tool: String) -> Bool {
        !(disabledTools[server]?.contains(tool) ?? false)
    }

    /// Toggle a single tool on/off. Cheap — just updates the disabled set
    /// and re-derives `availableTools` so the model picker updates.
    func setToolEnabled(_ enabled: Bool, server: String, tool: String) async {
        var set = disabledTools[server] ?? []
        if enabled { set.remove(tool) } else { set.insert(tool) }
        if set.isEmpty { disabledTools.removeValue(forKey: server) }
        else { disabledTools[server] = set }
        saveDisabledTools()
        await refreshTools()
    }

    func callTool(name: String, arguments: [String: Any]) async throws -> [MCPToolContent] {
        guard let route = toolRoute[name], let client = clients[route.serverName] else {
            recordAudit(toolName: name, serverName: "—", arguments: arguments, status: .error, detail: "Server not connected")
            throw MCPError.notConnected
        }

        // Gate on user approval before anything touches the user's machine.
        let approved = await requestApproval(toolName: name, serverName: route.serverName, arguments: arguments)
        guard approved else {
            recordAudit(toolName: name, serverName: route.serverName, arguments: arguments, status: .denied, detail: "Denied by user")
            throw MCPError.serverError("Tool call denied by user")
        }

        do {
            let content = try await client.callTool(name: route.originalName, arguments: arguments)
            let summary = content.compactMap { $0.text }.joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            recordAudit(toolName: name, serverName: route.serverName, arguments: arguments, status: .allowed,
                        detail: summary.isEmpty ? "Completed (no text output)" : String(summary.prefix(300)))
            return content
        } catch {
            recordAudit(toolName: name, serverName: route.serverName, arguments: arguments, status: .error, detail: error.localizedDescription)
            throw error
        }
    }

    // MARK: - Approval & Audit

    /// Returns true if the call may proceed. Auto-approves when the global
    /// setting is off or the user already chose "always allow" for this tool;
    /// otherwise publishes a `pendingApproval` and waits for the UI to answer.
    // Internal (not private) so tests can drive the approval queue directly.
    func requestApproval(toolName: String, serverName: String, arguments: [String: Any]) async -> Bool {
        let requireApproval = UserDefaults.standard.object(forKey: "mcpRequireApproval") as? Bool ?? true
        if !requireApproval { return true }
        if autoApprovedTools.contains(toolName) { return true }

        let preview = Self.previewArguments(arguments)
        let requestID = UUID()
        // The prompt must not outlive the request that raised it. When the
        // user stops a generation, or an automation times out, the task
        // waiting here is cancelled — but a plain continuation ignores that,
        // so the dialog stayed up and clicking Allow afterwards ran the tool
        // for an answer nobody was waiting for any more.
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                // Guard against a double-resume if both a button and the alert's
                // dismissal fire — resuming a continuation twice traps.
                var settled = false
                let finish: (Bool) -> Void = { value in
                    guard !settled else { return }
                    settled = true
                    continuation.resume(returning: value)
                }
                let request = MCPToolApprovalRequest(
                    id: requestID,
                    toolName: toolName,
                    serverName: serverName,
                    argumentsPreview: preview
                ) { [weak self] decision in
                    switch decision {
                    case .allowOnce:
                        finish(true)
                    case .allowAlways:
                        self?.autoApprovedTools.insert(toolName)
                        self?.saveAutoApprovedTools()
                        finish(true)
                    case .deny:
                        finish(false)
                    }
                    self?.retireApproval(id: requestID)
                }
                // Cancelled before the prompt was even raised.
                if Task.isCancelled {
                    finish(false)
                    return
                }
                enqueueApproval(request)
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelApproval(id: requestID)
            }
        }
    }

    /// Withdraws a pending or queued approval whose request was cancelled,
    /// answering it as a denial so the waiting call unwinds.
    private func cancelApproval(id: UUID) {
        if let current = pendingApproval, current.id == id {
            current.respond(.deny)
        } else if let queued = approvalQueue.first(where: { $0.id == id }) {
            queued.respond(.deny)
        }
    }

    /// Removes an answered request: advances to the next prompt if it was the
    /// one on screen, otherwise just drops it from the queue so the prompt
    /// the user is looking at stays put.
    private func retireApproval(id: UUID) {
        if pendingApproval?.id == id {
            showNextApproval()
        } else {
            approvalQueue.removeAll { $0.id == id }
        }
    }

    /// Shows `request` now if nothing is pending, otherwise queues it so
    /// concurrent tool calls prompt one at a time instead of clobbering.
    private func enqueueApproval(_ request: MCPToolApprovalRequest) {
        if pendingApproval == nil {
            pendingApproval = request
        } else {
            approvalQueue.append(request)
        }
    }

    /// Advances to the next queued approval after the current one is answered.
    private func showNextApproval() {
        pendingApproval = approvalQueue.isEmpty ? nil : approvalQueue.removeFirst()
    }

    @discardableResult
    private func recordAudit(toolName: String, serverName: String, arguments: [String: Any],
                             status: MCPToolCallRecord.Status, detail: String) -> MCPToolCallRecord {
        let record = MCPToolCallRecord(
            timestamp: Date(),
            toolName: toolName,
            serverName: serverName,
            argumentsPreview: Self.previewArguments(arguments),
            status: status,
            detail: detail
        )
        auditLog.append(record)
        if auditLog.count > Self.maxAuditRecords {
            auditLog.removeFirst(auditLog.count - Self.maxAuditRecords)
        }
        return record
    }

    func clearAuditLog() { auditLog.removeAll() }

    /// Compact, bounded JSON preview of tool arguments for the approval prompt
    /// and the audit log.
    nonisolated static func previewArguments(_ arguments: [String: Any]) -> String {
        guard !arguments.isEmpty else { return "No arguments." }
        // Checked before serialising, not with `try?`: an unexpected value type
        // makes JSONSerialization raise an Objective-C exception that `try`
        // can't catch, and this formats arguments that came from a model and a
        // third-party server. Falling back to key names beats terminating.
        if JSONSerialization.isValidJSONObject(arguments),
           let data = try? JSONSerialization.data(withJSONObject: arguments, options: [.sortedKeys]),
           let str = String(data: data, encoding: .utf8) {
            return str.count > 500 ? String(str.prefix(500)) + "…" : str
        }
        return arguments.keys.sorted().joined(separator: ", ")
    }

    /// Lowercase, hyphen-separated, alphanumeric-and-hyphen only — produces
    /// model-safe tool name prefixes from human-readable server names like
    /// "Brave Search" → "brave-search".
    nonisolated static func slug(_ name: String) -> String {
        let lowered = name.lowercased()
        var out = ""
        var lastWasHyphen = false
        for scalar in lowered.unicodeScalars {
            let c = Character(scalar)
            if c.isLetter || c.isNumber {
                out.append(c)
                lastWasHyphen = false
            } else if !lastWasHyphen {
                out.append("-")
                lastWasHyphen = true
            }
        }
        let trimmed = out.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return trimmed.isEmpty ? "server" : trimmed
    }

    /// Snapshot of recent stderr + transport lines for a given server.
    /// Returns an empty array if the server has no client yet (e.g. it's
    /// been disabled since launch).
    func recentLogs(for serverName: String) async -> [MCPLogLine] {
        guard let client = clients[serverName] else { return [] }
        return await client.recentLogs()
    }

    func clearLogs(for serverName: String) async {
        await clients[serverName]?.clearLogs()
    }

    var allConfigs: [MCPServerConfig] { serverConfigs }
    var isAnyConnected: Bool { connectionStates.values.contains { if case .connected = $0 { true } else { false } } }
}

// MARK: - Approval & Audit types

/// One entry in the tool-call audit trail.
struct MCPToolCallRecord: Identifiable, Sendable {
    enum Status: String, Sendable {
        case allowed = "Ran"
        case denied  = "Denied"
        case error   = "Failed"

        var systemImage: String {
            switch self {
            case .allowed: return "checkmark.circle.fill"
            case .denied:  return "hand.raised.fill"
            case .error:   return "exclamationmark.triangle.fill"
            }
        }
    }

    let id = UUID()
    let timestamp: Date
    let toolName: String
    let serverName: String
    let argumentsPreview: String
    let status: Status
    let detail: String
}

/// A pending approval the UI must answer before a tool call proceeds.
struct MCPToolApprovalRequest: Identifiable {
    enum Decision { case allowOnce, allowAlways, deny }

    let id: UUID
    let toolName: String
    let serverName: String
    let argumentsPreview: String
    let respond: (Decision) -> Void

    init(
        id: UUID = UUID(),
        toolName: String,
        serverName: String,
        argumentsPreview: String,
        respond: @escaping (Decision) -> Void
    ) {
        self.id = id
        self.toolName = toolName
        self.serverName = serverName
        self.argumentsPreview = argumentsPreview
        self.respond = respond
    }
}