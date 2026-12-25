//
//  MCPService.swift
//  LocalMind
//
//  Created by Radoslav Slavov on 27.06.26.
//

import Foundation
import os
#if os(macOS)
import AppKit
#endif

/// MainActor-isolated because all consumers (SwiftUI views, AIServiceManager
/// from main actor) read its observable state on the main actor. The
/// previous `Sendable` declaration on a mutable class was a lie that
/// happened to compile.
@Observable
@MainActor
final class MCPService {
    nonisolated private static let logger = Logger(subsystem: "com.localmind.app", category: "MCP")
    private var clients: [String: MCPClient] = [:]
    private var serverConfigs: [MCPServerConfig] = []
    private let dataStore: DataStore
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let usesKeychain: Bool

    var availableTools: [MCPTool] = []
    /// The prompts connected servers offer, for "/" in a message box.
    private(set) var availablePrompts: [MCPPrompt] = []
    var connectionStates: [String: MCPConnectionState] = [:]

    /// Maps the *exposed* tool name (server-namespaced, model-safe) back to
    /// the originating server and the server's raw tool name. Built when
    /// `refreshTools` runs so we don't have to parse a separator out of
    /// the exposed name — that's how the old `_`-split broke when a server
    /// name happened to contain an underscore.
    private var toolRoute: [String: (serverName: String, originalName: String)] = [:]
    /// How often each server has been asked what it offers.
    @ObservationIgnored private var timesAsked: [String: Int] = [:]
    /// What each server last said it offers.
    @ObservationIgnored private var listings: [String: (tools: [MCPTool], prompts: [MCPPrompt])] = [:]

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

    /// How many chat views are on screen to show approval prompts. With none —
    /// the main window closed while the quick panel, the bubble, Shortcuts or
    /// an automation runs a tool — a request used to wait forever for an
    /// alert nobody could see, so it's shown as a standalone alert instead.
    var approvalPresenters = 0 {
        didSet {
            // The last window closed with a prompt still up: move it to a
            // standalone alert rather than leave it waiting unseen.
            if oldValue > 0, approvalPresenters == 0, let pending = pendingApproval {
                presentStandaloneApproval(pending)
            }
        }
    }
    /// The request a standalone alert is showing, so withdrawing it can
    /// close the alert too.
    private var standaloneApprovalID: UUID?

    /// Exposed tool names the user chose to "always allow", persisted across
    /// launches. Revocable in one tap from MCP settings.
    /// Kept per profile: one person choosing "always allow" for a tool that
    /// writes files shouldn't let it run unasked in someone else's chats.
    private var autoApprovedTools: Set<String> {
        get { autoApprovedByProfile[approvalProfileKey] ?? [] }
        set { autoApprovedByProfile[approvalProfileKey] = newValue }
    }
    /// Standing approvals by profile ID ("" before anyone has signed in).
    private var autoApprovedByProfile: [String: Set<String>] = [:]

    private var approvalProfileKey: String {
        defaults.string(forKey: "activeProfileID") ?? ""
    }

    /// Scheduled reconnect tasks, keyed by server name. Canceled when the
    /// user disables a server or a connect attempt finally succeeds.
    private var retryTasks: [String: Task<Void, Never>] = [:]
    /// The clocks of the tools running now, each with its server.
    private var clocks: [UUID: (server: String, clock: ToolClock)] = [:]
    /// How many consecutive failures we've seen per server — used to pick
    /// the next backoff bucket.
    private var retryAttempts: [String: Int] = [:]
    /// Backoff schedule (seconds). After exhausting the list we cap at the
    /// last entry, so a long-down server polls forever at the slow rate.
    private static let backoffSchedule: [UInt64] = [5, 15, 60, 300]

    /// Tests pass their own `defaults`, and then the Keychain isn't touched:
    /// they add and remove servers, and mustn't do it to the real ones.
    init(dataStore: DataStore, defaults: UserDefaults = .standard) {
        self.dataStore = dataStore
        self.defaults = defaults
        usesKeychain = defaults === UserDefaults.standard
        loadConfigs()
        loadDisabledTools()
        loadAutoApprovedTools()
        // A deleted profile's standing approvals go with it.
        NotificationCenter.default.addObserver(forName: .profileDeleted, object: nil, queue: .main) { [weak self] note in
            guard let id = note.object as? UUID else { return }
            MainActor.assumeIsolated { self?.forgetApprovals(ofProfile: id) }
        }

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
        guard let data = defaults.data(forKey: "mcpDisabledTools"),
              let decoded = try? JSONDecoder().decode([String: [String]].self, from: data) else {
            return
        }
        disabledTools = decoded.mapValues(Set.init)
    }

    /// Whether changes are written down. Not to the real settings under test.
    private var savesChanges: Bool { !AppFolder.isUnderTest || defaults !== UserDefaults.standard }

    private func saveDisabledTools() {
        guard savesChanges else { return }
        let serializable = disabledTools.mapValues { Array($0).sorted() }
        if let data = try? JSONEncoder().encode(serializable) {
            defaults.set(data, forKey: "mcpDisabledTools")
        }
    }

    private func loadAutoApprovedTools() {
        if let stored = defaults.dictionary(forKey: "mcpAutoApprovedToolsByProfile") as? [String: [String]] {
            autoApprovedByProfile = stored.mapValues(Set.init)
        }
        // Approvals from before they were kept per profile go to the profile
        // signed in now, most likely whoever granted them.
        if savesChanges, let legacy = defaults.array(forKey: "mcpAutoApprovedTools") as? [String] {
            autoApprovedTools.formUnion(legacy)
            defaults.removeObject(forKey: "mcpAutoApprovedTools")
            saveAutoApprovedTools()
        }
    }

    private func saveAutoApprovedTools() {
        guard savesChanges else { return }
        let stored = autoApprovedByProfile
            .filter { !$0.value.isEmpty }
            .mapValues { Array($0).sorted() }
        defaults.set(stored, forKey: "mcpAutoApprovedToolsByProfile")
    }

    /// How many tools the signed-in profile has granted standing "always
    /// allow" approval to.
    var approvedToolCount: Int { autoApprovedTools.count }

    /// Names of connected tools that will execute without an approval prompt —
    /// either the global approval requirement is off, or the user granted the
    /// tool standing approval. Team runs only expose these, so four agents
    /// can't race each other through one approval dialog.
    var toolNamesNotRequiringApproval: [String] {
        let requireApproval = defaults.object(forKey: "mcpRequireApproval") as? Bool ?? true
        let names = availableTools.map(\.name)
        if !requireApproval { return names }
        return names.filter { autoApprovedTools.contains($0) }
    }

    func forgetApprovals(ofProfile id: UUID) {
        guard autoApprovedByProfile.removeValue(forKey: id.uuidString) != nil else { return }
        saveAutoApprovedTools()
    }

    /// Drops every profile's standing approvals for one server's tools. They
    /// used to outlive the server: another one added later under the same
    /// name could run its tools without ever having been asked about.
    private func forgetApprovals(ofServer serverName: String) {
        guard let prefix = Self.toolPrefixes(for: serverConfigs.map(\.name))[serverName] else { return }
        let before = autoApprovedByProfile
        autoApprovedByProfile = before.mapValues { Self.approvals($0, withoutPrefix: prefix) }
        if autoApprovedByProfile != before { saveAutoApprovedTools() }
    }

    nonisolated static func approvals(_ names: Set<String>, withoutPrefix prefix: String) -> Set<String> {
        names.filter { !$0.hasPrefix("\(prefix)__") }
    }

    private func forgetSignIn(to serverName: String) {
        guard usesKeychain else { return }
        MCPOAuthService.shared.forget(serverName: serverName)
    }

    /// What a server runs or where it is: changing it makes it another
    /// server, whatever it's called. Keys and headers don't count.
    nonisolated static func origin(of config: MCPServerConfig) -> [String] {
        switch config.transport {
        case .stdio(let command, let args, _): return [command] + args
        case .http(let url, _): return [url.trimmingCharacters(in: .whitespaces)]
        }
    }

    /// Revoke the signed-in profile's standing approvals so each tool must be
    /// confirmed again.
    func resetApprovedTools() {
        autoApprovedTools.removeAll()
        saveAutoApprovedTools()
    }

    private func loadConfigs() {
        guard savesChanges, let data = defaults.data(forKey: "mcpServerConfigs") else {
            serverConfigs = []
            return
        }
        let list = ExportedList<MCPServerConfig>(data)
        if list == nil || list?.unreadable != 0 {
            // Kept under another key, so the next save doesn't erase what
            // this version couldn't read. One such server used to take the
            // rest of the list with it.
            defaults.set(data, forKey: "mcpServerConfigs.unreadable")
            Self.logger.error("Some saved MCP servers couldn't be read; kept a copy under mcpServerConfigs.unreadable")
        }
        if let configs = list?.items {
            let loaded: MCPSecretStore.Loaded = usesKeychain ? MCPSecretStore.load() : MCPSecretStore.Loaded.none
            if case .unreadable = loaded { secretsUnreadable = true }
            let secrets: [String: MCPSecrets]
            if case .found(let stored) = loaded { secrets = stored } else { secrets = [:] }
            serverConfigs = configs.map { Self.migrate($0).fillingSecrets(secrets[$0.name]) }
            // With the keys unreadable, whether one has a file of its own
            // set isn't known.
            if usesKeychain, !secretsUnreadable {
                let npx = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".npm/_npx")
                serverConfigs = serverConfigs.map { Self.keepingMemory(of: $0, in: Self.memoryFolder, movedFrom: npx) }
            }
            // Also moves keys saved in the clear by earlier versions into
            // the Keychain.
            saveConfigs()
        } else {
            serverConfigs = []
        }
    }

    /// Set when the Keychain couldn't be read at launch. Its copy of the
    /// servers' keys is then left as it is, and the list is saved as before.
    @ObservationIgnored private var secretsUnreadable = false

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
            "@modelcontextprotocol/server-brave-search": "@brave/brave-search-mcp-server",
            // Taken off npm altogether, so the old name can't be installed,
            // and could be registered again by anyone.
            "mcp-server-apple-reminders": "mcp-server-apple-events"
        ]
        if newCommand == "npx",
           let idx = newArgs.firstIndex(where: { renamedPackages.keys.contains($0) }) {
            newArgs[idx] = renamedPackages[newArgs[idx]]!
        }

        // 4. The SQLite server, installed before it was held to the MCP
        //    library it works with (see the catalog).
        if newCommand == "uvx", newArgs.first == "mcp-server-sqlite" {
            newArgs = ["--with", "mcp<2"] + newArgs
        }

        var fixed = config
        fixed.transport = .stdio(command: newCommand, args: newArgs, env: env)
        return fixed
    }

    /// Where the Memory server's graph is kept: with the app's own data.
    nonisolated static var memoryFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/LocalMind")
    }
    nonisolated static let memoryFileName = "memory-graph.jsonl"

    /// The Memory server, installed without saying where to keep what it
    /// remembers, kept it inside npx's cache. npm replaces that when the
    /// server is updated or the cache cleared, and everything the AI had
    /// noted was gone. This gives it a file that lasts, with what's in the
    /// cache copied over; if it can't be, the server is left as it was.
    nonisolated static func keepingMemory(of config: MCPServerConfig, in folder: URL, movedFrom npx: URL) -> MCPServerConfig {
        guard case .stdio(let command, let args, let env) = config.transport,
              command == "npx" || command.hasSuffix("/npx"),
              args.contains(where: { $0 == "@modelcontextprotocol/server-memory" || $0.hasPrefix("@modelcontextprotocol/server-memory@") }),
              env?["MEMORY_FILE_PATH"]?.isEmpty ?? true else { return config }
        let files = FileManager.default
        // No cache here: it's somewhere else, and so is what's in it.
        guard let runs = try? files.contentsOfDirectory(at: npx, includingPropertiesForKeys: nil) else { return config }
        let file = folder.appendingPathComponent(memoryFileName)
        if !files.fileExists(atPath: file.path) {
            func written(_ url: URL) -> Date? {
                guard let attributes = try? files.attributesOfItem(atPath: url.path),
                      let size = attributes[.size] as? Int, size > 0 else { return nil }
                return attributes[.modificationDate] as? Date
            }
            let kept = runs
                .flatMap { run in
                    ["memory.jsonl", "memory.json"].map {
                        run.appendingPathComponent("node_modules/@modelcontextprotocol/server-memory/dist/\($0)")
                    }
                }
                .compactMap { url in written(url).map { (url: url, date: $0) } }
                .max { $0.date < $1.date }
            do {
                try files.createDirectory(at: folder, withIntermediateDirectories: true)
                if let kept { try files.copyItem(at: kept.url, to: file) }
            } catch {
                logger.error("Couldn't move the Memory server's file: \(error.localizedDescription, privacy: .public)")
                return config
            }
        }
        var fixed = config
        fixed.transport = .stdio(command: command, args: args, env: (env ?? [:]).merging(["MEMORY_FILE_PATH": file.path]) { _, new in new })
        return fixed
    }

    /// The server list goes to UserDefaults without its environment and
    /// header values — API keys, often — which go to the Keychain. If the
    /// Keychain refuses, they're saved with the list as before rather than
    /// lost.
    private func saveConfigs() {
        guard savesChanges else { return }
        var toSave = serverConfigs
        if usesKeychain, !secretsUnreadable {
            let split = serverConfigs.map { $0.splittingSecrets() }
            var secrets: [String: MCPSecrets] = [:]
            for (config, values) in split where !values.isEmpty {
                secrets[config.name] = values
            }
            if MCPSecretStore.save(secrets) {
                toSave = split.map(\.config)
            }
        }
        if let data = try? JSONEncoder().encode(toSave) {
            defaults.set(data, forKey: "mcpServerConfigs")
        }
    }

    func connectAll() async {
        // Parallel — one slow/dead server (e.g. npx fetching a missing
        // package) used to block the whole sidebar from coming up.
        await withTaskGroup(of: Void.self) { group in
            for config in serverConfigs where config.enabled {
                group.addTask {
                    await self.connect(config: config)
                    // Not once all are done: one that never answers took a
                    // minute and a half, and until then no server's tools
                    // could be used.
                    await self.refreshTools(of: config.name)
                }
            }
        }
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
        await client.setOnUnexpectedFailure { [weak self, weak client] message in
            Task { @MainActor in
                // One that's been replaced has no say in the server's state.
                guard let self = self, let client, self.clients[serverName] === client else { return }
                self.connectionStates[serverName] = .failed(message)
                await self.refreshTools(of: serverName)
                if let cfg = self.serverConfigs.first(where: { $0.name == serverName && $0.enabled }) {
                    self.scheduleRetry(for: cfg)
                }
            }
        }

        await client.setOnToolsChanged { [weak self] in
            Task { @MainActor in await self?.refreshTools(of: serverName) }
        }

        await client.setOnQuestion { [weak self] question in await self?.ask(question) ?? .cancel }

        do {
            try await client.connect()
            // Another connect for this server (a retry, the user's Reconnect,
            // a toggle) may have replaced this client while it was handshaking.
            // The newer attempt owns the server's state now.
            guard clients[config.name] === client else {
                // Two attempts that began together both got this far, and the
                // one passed over left its server process running.
                await client.disconnect()
                return
            }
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
        await refreshTools(of: config.name)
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
            await self.refreshTools(of: serverName)
        }
    }

    func toggleServer(_ config: MCPServerConfig) async {
        if let index = serverConfigs.firstIndex(where: { $0.name == config.name }) {
            serverConfigs[index].enabled.toggle()
            saveConfigs()

            if serverConfigs[index].enabled {
                await connect(config: serverConfigs[index])
                await refreshTools(of: config.name)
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
            if Self.address(of: serverConfigs[existingIndex]) != Self.address(of: config) {
                forgetSignIn(to: config.name)
            }
            if Self.origin(of: serverConfigs[existingIndex]) != Self.origin(of: config) {
                forgetApprovals(ofServer: config.name)
            }
            serverConfigs[existingIndex] = config
        } else {
            serverConfigs.append(config)
        }
        saveConfigs()
        if config.enabled {
            await connect(config: config)
            await refreshTools(of: config.name)
        }
    }

    /// Force a fresh connection attempt — useful for the user's "Reconnect"
    /// action on a failed entry.
    func reconnect(_ config: MCPServerConfig) async {
        await disconnect(config: config)
        await connect(config: config)
        await refreshTools(of: config.name)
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
        // While its name is still in the list, which decides the prefix its
        // tools were approved under.
        forgetApprovals(ofServer: config.name)
        serverConfigs.removeAll { $0.name == config.name }
        // Its sign-in goes with it, or a server added later under the same
        // name, wherever it points, would be sent this one's token.
        forgetSignIn(to: config.name)
        saveConfigs()
        publishTools()
    }

    /// The remote address a sign-in was issued for; nil for a local server.
    nonisolated static func address(of config: MCPServerConfig) -> String? {
        guard case .http(let url, _) = config.transport else { return nil }
        return url.trimmingCharacters(in: .whitespaces)
    }

    /// Asks every server what it offers, all at once.
    func refreshTools() async {
        await withTaskGroup(of: Void.self) { group in
            for name in serverConfigs.map(\.name) {
                group.addTask { await self.refreshTools(of: name) }
            }
        }
        publishTools()
    }

    /// Asks one server what it offers. Only that one: they were all asked
    /// again each time, one after another, so a server that had stalled held
    /// up what the others had to say.
    private func refreshTools(of serverName: String) async {
        let ask = timesAsked[serverName, default: 0] + 1
        timesAsked[serverName] = ask
        var listing: (tools: [MCPTool], prompts: [MCPPrompt])?
        if let client = clients[serverName], case .connected = await client.connectionState {
            async let prompts = try? client.listPrompts()
            do {
                listing = (try await client.listTools(), await prompts ?? [])
            } catch {
                Self.logger.error("Couldn’t list tools from \(serverName, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        // Asked again since, and that answer is the newer one.
        guard timesAsked[serverName] == ask else { return }
        listings[serverName] = listing
        publishTools()
    }

    /// Puts together what the model is offered from what the servers said.
    private func publishTools() {
        var enabledTools: [MCPTool] = []
        var prompts: [MCPPrompt] = []
        var allByServer: [String: [MCPTool]] = [:]
        var route: [String: (serverName: String, originalName: String)] = [:]
        // In the order the servers are listed, not the dictionary's, which
        // differs from launch to launch: the tools open every prompt, so a
        // new order made the model read the whole prompt again.
        let serverNames = serverConfigs.map(\.name)
        let prefixes = Self.toolPrefixes(for: serverNames)
        for serverName in serverNames {
            guard let listing = listings[serverName] else { continue }
            prompts += listing.prompts
            allByServer[serverName] = listing.tools
            let prefix = prefixes[serverName] ?? Self.slug(serverName)
            let disabled = disabledTools[serverName] ?? []
            for tool in listing.tools {
                let exposedName = Self.exposedName(prefix: prefix, tool: tool.name) { route[$0] != nil }
                // Always populate the route map so callTool works for
                // any tool the user re-enables without needing a full
                // refresh — only the *advertised* list is filtered.
                route[exposedName] = (serverName, tool.name)
                if disabled.contains(tool.name) { continue }
                enabledTools.append(MCPTool(
                    name: exposedName,
                    description: tool.description,
                    inputSchema: AnyCodable(ToolSchema.inlined(tool.inputSchema.jsonValue)),
                    annotations: tool.annotations
                ))
            }
        }
        availableTools = enabledTools
        availablePrompts = prompts
        toolRoute = route
        allToolsByServer = allByServer
    }

    /// A server's prompt, ready for the message box, after asking for what it
    /// needs to know. nil when that was called off.
    func text(of prompt: MCPPrompt) async throws -> String? {
        guard let client = clients[prompt.server] else { throw MCPError.notConnected }
        var arguments: [String: String] = [:]
        if let question = prompt.question {
            guard case .accept(let values) = await MCPQuestionDesk.shared.ask(question) else { return nil }
            for (name, value) in values {
                if case .text(let text) = value, !text.isEmpty { arguments[name] = text }
            }
        }
        return try await client.prompt(named: prompt.name, arguments: arguments)
    }

    /// True when the named tool (raw, server-native) is currently exposed
    /// to the model.
    func isToolEnabled(server: String, tool: String) -> Bool {
        !(disabledTools[server]?.contains(tool) ?? false)
    }

    /// Toggle a single tool on/off. Cheap — just updates the disabled set
    /// and re-derives `availableTools` so the model picker updates. No server
    /// is asked: a slow one used to hold up the switch.
    func setToolEnabled(_ enabled: Bool, server: String, tool: String) async {
        var set = disabledTools[server] ?? []
        if enabled { set.remove(tool) } else { set.insert(tool) }
        if set.isEmpty { disabledTools.removeValue(forKey: server) }
        else { disabledTools[server] = set }
        saveDisabledTools()
        publishTools()
    }

    /// Asks the person what a server's tool wants to know, off the clock of
    /// the tools it's running.
    private func ask(_ question: MCPQuestion) async -> MCPQuestion.Answer {
        let asked = Date()
        let answer = await MCPQuestionDesk.shared.ask(question)
        for (server, clock) in clocks.values where server == question.server { clock.leaveOut(since: asked) }
        return answer
    }

    func callTool(name: String, arguments: [String: Any], clock: ToolClock? = nil) async throws -> [MCPToolContent] {
        guard let route = toolRoute[name], let client = clients[route.serverName] else {
            recordAudit(toolName: name, serverName: "—", arguments: arguments, status: .error, detail: "Server not connected")
            throw MCPError.notConnected
        }

        // Gate on user approval before anything touches the user's machine.
        let approved = await requestApproval(toolName: name, serverName: route.serverName, arguments: arguments)
        guard approved, !Task.isCancelled else {
            let stopped = Task.isCancelled
            recordAudit(toolName: name, serverName: route.serverName, arguments: arguments, status: .denied,
                        detail: stopped ? "Not run — the answer was stopped" : "Denied by user")
            throw MCPError.serverError(stopped ? "Tool call cancelled" : "Tool call denied by user")
        }

        clock?.start()
        let call = UUID()
        clocks[call] = clock.map { (route.serverName, $0) }
        defer { clocks[call] = nil }
        do {
            let content = try await client.callTool(name: route.originalName, arguments: arguments)
            let summary = content.compactMap { $0.text }.joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            recordAudit(toolName: name, serverName: route.serverName, arguments: arguments, status: .allowed,
                        detail: summary.isEmpty ? "Completed (no text output)" : String(summary.prefix(300)))
            return content
        } catch is CancellationError {
            recordAudit(toolName: name, serverName: route.serverName, arguments: arguments, status: .error,
                        detail: "Stopped before the tool answered")
            throw MCPError.serverError("Tool call cancelled")
        } catch {
            recordAudit(toolName: name, serverName: route.serverName, arguments: arguments, status: .error, detail: error.localizedDescription)
            throw error
        }
    }

    // MARK: - Approval & Audit

    /// Returns true if the call may proceed. Auto-approves when the global
    /// setting is off or the user already chose "always allow" for this tool;
    /// otherwise publishes a `pendingApproval` and waits for the UI to answer.
    // Internal (not private) so unit tests can drive the prompt directly.
    func requestApproval(toolName: String, serverName: String, arguments: [String: Any]) async -> Bool {
        let requireApproval = defaults.object(forKey: "mcpRequireApproval") as? Bool ?? true
        if !requireApproval { return true }
        if autoApprovedTools.contains(toolName) { return true }

        // A stopped answer mustn't leave a prompt behind: approving it later
        // would run the tool for a request nobody is waiting on any more.
        if Task.isCancelled { return false }

        // More of them than the log keeps, and how much is left out: a long
        // command was cut at 500 characters with only "…" to say so.
        let preview = Self.readableArguments(arguments, limit: 1_200)
        let requestID = UUID()
        KeepAwake.shared.startedWaitingForAnswer()
        defer { KeepAwake.shared.gotAnswer() }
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
                    argumentsPreview: preview,
                    tool: availableTools.first { $0.name == toolName }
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
                    self?.retireApproval(requestID)
                }
                enqueueApproval(request)
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.withdrawApproval(requestID) }
        }
    }

    /// Shows `request` now if nothing is pending, otherwise queues it so
    /// concurrent tool calls prompt one at a time instead of clobbering.
    private func enqueueApproval(_ request: MCPToolApprovalRequest) {
        if pendingApproval == nil {
            show(request)
        } else {
            approvalQueue.append(request)
        }
    }

    private func show(_ request: MCPToolApprovalRequest) {
        pendingApproval = request
        if approvalPresenters == 0 { presentStandaloneApproval(request) }
    }

    /// Takes an answered request off screen (or out of the queue) and shows
    /// the next one.
    private func retireApproval(_ id: UUID) {
        if pendingApproval?.id == id {
            // "Always allow" answers for the calls of that tool already
            // waiting too, which used to be asked about one by one.
            let allowed = approvalQueue.filter { autoApprovedTools.contains($0.toolName) }
            approvalQueue.removeAll { autoApprovedTools.contains($0.toolName) }
            if approvalQueue.isEmpty {
                pendingApproval = nil
            } else {
                show(approvalQueue.removeFirst())
            }
            for request in allowed { request.respond(.allowOnce) }
        } else {
            approvalQueue.removeAll { $0.id == id }
        }
    }

    /// The generation behind a request was stopped: answer it "deny" so the
    /// tool can't run, and close its prompt.
    private func withdrawApproval(_ id: UUID) {
        let request = pendingApproval?.id == id ? pendingApproval : approvalQueue.first { $0.id == id }
        #if os(macOS)
        if standaloneApprovalID == id { NSApp.abortModal() }
        #endif
        request?.respond(.deny)
    }

    /// The approval prompt for when no chat view is on screen to show it.
    private func presentStandaloneApproval(_ request: MCPToolApprovalRequest) {
        #if os(macOS)
        let requestID = request.id
        // Run from the run loop rather than from a main-actor job. A modal
        // alert started inside a job holds the main queue, stalling every
        // other main-actor task — other chats' streams, and the withdraw that
        // would close this alert — until it's dismissed.
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.runStandaloneApproval(requestID)
            }
        }
        #endif
    }

    #if os(macOS)
    /// The prompt over other apps. It comes up while people type somewhere
    /// else, and Return pressed there used to run the tool: only a click
    /// allows one, and Esc denies it.
    static func approvalAlert(for request: MCPToolApprovalRequest) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "Allow tool call?"
        alert.informativeText = request.message
        alert.addButton(withTitle: "Allow once").keyEquivalent = ""
        alert.addButton(withTitle: "Always allow this tool")
        alert.addButton(withTitle: "Deny").keyEquivalent = "\u{1b}"
        return alert
    }

    private func runStandaloneApproval(_ id: UUID) {
        // By now the request may have been answered in a window, withdrawn,
        // or already be on screen.
        guard let request = pendingApproval, request.id == id,
              standaloneApprovalID == nil, approvalPresenters == 0 else { return }
        standaloneApprovalID = id
        NSApp.activate(ignoringOtherApps: true)
        let response = Self.approvalAlert(for: request).runModal()
        standaloneApprovalID = nil
        switch response {
        case .alertFirstButtonReturn: request.respond(.allowOnce)
        case .alertSecondButtonReturn: request.respond(.allowAlways)
        default: request.respond(.deny)
        }
        // A request that came up while this alert was open was turned away
        // by the guard above; show it now.
        if let next = pendingApproval, next.id != id, approvalPresenters == 0 {
            presentStandaloneApproval(next)
        }
    }
    #endif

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
    nonisolated static func previewArguments(_ arguments: [String: Any], limit: Int = 500) -> String {
        guard !arguments.isEmpty else { return "No arguments." }
        // Checked before serialising, not with `try?`: an unexpected value type
        // makes JSONSerialization raise an Objective-C exception that `try`
        // can't catch, and this formats arguments that came from a model and a
        // third-party server. Falling back to key names beats terminating.
        if JSONSerialization.isValidJSONObject(arguments),
           let data = try? JSONSerialization.data(withJSONObject: arguments, options: [.sortedKeys, .withoutEscapingSlashes]),
           let str = String(data: data, encoding: .utf8) {
            let hidden = str.count - limit
            return hidden > 0 ? String(str.prefix(limit)) + "… (\(hidden) more characters)" : str
        }
        return arguments.keys.sorted().joined(separator: ", ")
    }

    /// The arguments for someone deciding on a call: one "name: value" to a
    /// line, where the prompt used to show them as raw JSON. Further lines of
    /// a value are set in, so text inside one can't pass for another argument.
    nonisolated static func readableArguments(_ arguments: [String: Any], limit: Int = 500) -> String {
        guard !arguments.isEmpty else { return "No arguments." }
        var lines: [String] = []
        for key in arguments.keys.sorted() {
            let name = key.components(separatedBy: .newlines).joined(separator: " ")
            let value = readableValue(arguments[key] ?? "").components(separatedBy: .newlines)
            lines.append("\(name): " + value.joined(separator: "\n    "))
        }
        let text = lines.joined(separator: "\n")
        let hidden = text.count - limit
        return hidden > 0 ? String(text.prefix(limit)) + "… (\(hidden) more characters)" : text
    }

    /// Text as it is, and anything else as JSON, checked first for the reason
    /// given in `previewArguments`.
    nonisolated private static func readableValue(_ value: Any) -> String {
        if let text = value as? String { return text.isEmpty ? "(empty)" : text }
        guard JSONSerialization.isValidJSONObject([value]),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes]),
              let text = String(data: data, encoding: .utf8) else { return String(describing: value) }
        return text
    }

    /// A tool's own name, without the server's prefix the model calls it by
    /// ("trains__find_trains"). A prefix never has an underscore in it.
    nonisolated static func displayName(ofTool name: String) -> String {
        if name == CodeRunner.toolName { return "code" }
        guard let mark = name.range(of: "__"), mark.lowerBound > name.startIndex,
              mark.upperBound < name.endIndex else { return name }
        return String(name[mark.upperBound...])
    }

    /// The longest function name OpenAI-style servers accept.
    nonisolated static let maxToolNameLength = 64

    /// The tool name prefix of each server, given all of them in the order
    /// they were added. Two names that come down to the same slug ("My
    /// Notes", "my-notes") used to share one: whichever was listed last took
    /// the other's calls, and its "always allow" approvals. The later one
    /// now gets a mark of its own.
    nonisolated static func toolPrefixes(for serverNames: [String]) -> [String: String] {
        var prefixes: [String: String] = [:]
        var taken = Set<String>()
        for name in serverNames where prefixes[name] == nil {
            var prefix = slug(name)
            if taken.contains(prefix) { prefix += "-\(mark(name))" }
            taken.insert(prefix)
            prefixes[name] = prefix
        }
        return prefixes
    }

    /// The name the model calls a tool by. Servers may use dots, slashes and
    /// any length in tool names, but OpenAI-style servers take only letters,
    /// digits, _ and -, up to 64 of them, and refuse the whole request over
    /// one name that breaks that.
    nonisolated static func exposedName(prefix: String, tool: String, isTaken: (String) -> Bool = { _ in false }) -> String {
        let safe = String(tool.unicodeScalars.map { isNameSafe($0) || $0 == "_" || $0 == "-" ? Character($0) : "_" })
        let name = "\(prefix)__\(safe)"
        if name.count <= maxToolNameLength, !isTaken(name) { return name }
        let suffix = "_\(mark(tool))"
        return String(name.prefix(maxToolNameLength - suffix.count)) + suffix
    }

    nonisolated private static func isNameSafe(_ scalar: Unicode.Scalar) -> Bool {
        scalar.isASCII && scalar.properties.isAlphabetic || ("0"..."9").contains(scalar)
    }

    /// Eight hex digits that are always the same for the same text, unlike
    /// `hashValue` (FNV-1a).
    nonisolated private static func mark(_ text: String) -> String {
        let hash = text.utf8.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 }
        let hex = String(hash, radix: 16)
        return String(repeating: "0", count: 8 - hex.count) + hex
    }

    /// Lowercase, hyphen-separated, plain letters, digits and hyphens only —
    /// produces model-safe tool name prefixes from human-readable server
    /// names like "Brave Search" → "brave-search". Other scripts are spelled
    /// in Latin letters and accents dropped, as OpenAI-style servers refuse
    /// them in a tool's name.
    nonisolated static func slug(_ name: String) -> String {
        let latin = name.applyingTransform(.toLatin, reverse: false) ?? name
        let lowered = latin.folding(options: .diacriticInsensitive, locale: nil).lowercased()
        var out = ""
        var lastWasHyphen = false
        for scalar in lowered.unicodeScalars {
            if isNameSafe(scalar) {
                out.append(Character(scalar))
                lastWasHyphen = false
            } else if !lastWasHyphen {
                out.append("-")
                lastWasHyphen = true
            }
        }
        // Room is left for the tool's own name.
        let trimmed = String(out.trimmingCharacters(in: CharacterSet(charactersIn: "-")).prefix(32))
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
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
    /// The tool as its server describes it, when it's known.
    let tool: MCPTool?
    let respond: (Decision) -> Void

    /// What both prompts say, in a window and over other apps. It used to be
    /// the tool's name and arguments alone, which didn't tell someone new to
    /// "query" or "sync" what they were allowing. What the server says of its
    /// own tool is marked as that: it can be wrong.
    var message: String {
        var about = ["\(serverName) wants to run “\(MCPService.displayName(ofTool: toolName))”."]
        if let summary = tool?.summary { about.append("Its description: “\(summary)”") }
        switch tool?.effect {
        case .onlyReads: about.append("\(serverName) says it only reads and changes nothing.")
        case .canDestroy: about.append("\(serverName) says it can delete or overwrite things.")
        case nil: break
        }
        return about.joined(separator: "\n") + "\n\n" + argumentsPreview
    }

    init(id: UUID = UUID(), toolName: String, serverName: String, argumentsPreview: String, tool: MCPTool? = nil,
         respond: @escaping (Decision) -> Void) {
        self.id = id
        self.toolName = toolName
        self.serverName = serverName
        self.argumentsPreview = argumentsPreview
        self.tool = tool
        self.respond = respond
    }
}