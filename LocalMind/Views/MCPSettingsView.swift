//
//  MCPSettingsView.swift
//  LocalMind
//

import SwiftUI
import AppKit

struct MCPSettingsView: View {
    let mcpService: MCPService
    let aiManager: AIServiceManager

    @State private var showingCatalog = false
    @State private var editingConfig: MCPServerConfig?
    /// A catalog server whose key or address is asked for before it's added.
    @State private var settingUp: MCPCatalogEntry?
    @State private var showingCustomServer = false
    @State private var logsServerName: String?
    @State private var toolsServerName: String?
    @State private var showingAuditLog = false
    /// What describing every tool to the model costs, in tokens.
    @State private var toolTokens = 0
    @AppStorage("mcpRequireApproval") private var requireApproval = true
    @AppStorage(CodeRunner.settingsKey) private var modelsRunCode = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
                header

                codeControls

                approvalControls

                if !mcpService.allConfigs.isEmpty, let model = aiManager.selectedModelWithoutTools {
                    Label("\(model) can't use tools, so your chats with it won't. Choose a model that can, such as qwen3.5:9b, in Settings → Providers.",
                          systemImage: "exclamationmark.triangle")
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if let note = ToolResultFitting.toolsNote(
                    count: mcpService.availableTools.count, tokens: toolTokens,
                    window: aiManager.contextWindow, backend: aiManager.currentBackend,
                    isWindowKnown: aiManager.knownWindow(of: nil) != nil
                ) {
                    Label(note, systemImage: "exclamationmark.triangle")
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if mcpService.allConfigs.isEmpty {
                    emptyState
                } else {
                    installedServers
                }

                Divider().padding(.vertical, AppTheme.Spacing.sm)

                Text("BROWSE CATALOG")
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(AppTheme.Colors.textTertiary)
                    .tracking(1.2)

                catalog
            }
            .padding(AppTheme.Spacing.xl)
        }
        .task(id: mcpService.availableTools.map(\.name)) {
            toolTokens = ToolResultFitting.cost(of: aiManager.getAvailableTools())
        }
        .sheet(item: $editingConfig) { config in
            EditMCPServerView(mcpService: mcpService, config: config) {
                editingConfig = nil
            }
        }
        .sheet(item: $settingUp) { entry in
            EditMCPServerView(mcpService: mcpService, config: entry.template, installing: entry) {
                settingUp = nil
            }
        }
        .sheet(isPresented: $showingCustomServer) {
            AddCustomServerView(mcpService: mcpService) {
                showingCustomServer = false
            }
        }
        .sheet(item: Binding(
            get: { logsServerName.map(MCPLogIdentifier.init) },
            set: { logsServerName = $0?.name }
        )) { ident in
            MCPLogSheet(mcpService: mcpService, serverName: ident.name) {
                logsServerName = nil
            }
        }
        .sheet(item: Binding(
            get: { toolsServerName.map(MCPLogIdentifier.init) },
            set: { toolsServerName = $0?.name }
        )) { ident in
            MCPToolsSheet(mcpService: mcpService, serverName: ident.name) {
                toolsServerName = nil
            }
        }
        .sheet(isPresented: $showingAuditLog) {
            MCPAuditLogView(mcpService: mcpService) { showingAuditLog = false }
        }
    }

    private var codeControls: some View {
        HStack(spacing: AppTheme.Spacing.md) {
            Image(systemName: "curlybraces")
                .accessibilityHidden(true)
                .font(.system(size: 18))
                .foregroundStyle(AppTheme.Colors.accentPrimary)
            Toggle(isOn: $modelsRunCode) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Let models work things out with code")
                        .font(AppTheme.Typography.body)
                    Text("A model that can use tools writes a short program for sums, dates, sorting and the tables you attach, instead of guessing. It runs shut off from your files and the internet, so it isn’t asked about each time. Best with models of 8 billion parameters or more.")
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
        }
        .padding(AppTheme.Spacing.md)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(AppTheme.Colors.backgroundSecondary)
        )
    }

    /// Tool-call safety: the approval switch plus an entry point to the
    /// session's tool-call activity log.
    private var approvalControls: some View {
        HStack(spacing: AppTheme.Spacing.md) {
            Image(systemName: "lock.shield")
                .accessibilityHidden(true)
                .font(.system(size: 18))
                .foregroundStyle(AppTheme.Colors.accentPrimary)
            Toggle(isOn: $requireApproval) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Ask before running tools")
                        .font(AppTheme.Typography.body)
                    Text("Approve each tool call the AI tries to make on your machine.")
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            if mcpService.approvedToolCount > 0 {
                Button("Revoke \(mcpService.approvedToolCount) approved") {
                    mcpService.resetApprovedTools()
                }
                .controlSize(.small)
                .help("Require approval again for tools you previously chose to always allow")
            }
            Button {
                showingAuditLog = true
            } label: {
                Label("Activity log", systemImage: "list.bullet.rectangle")
            }
        }
        .padding(AppTheme.Spacing.md)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(AppTheme.Colors.backgroundSecondary)
        )
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text("MCP Servers")
                    .font(AppTheme.Typography.title)
                Text("Give your AI access to tools — files, web search, your notes, anything. Install with one click.")
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                showingCustomServer = true
            } label: {
                Label("Custom…", systemImage: "plus")
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: AppTheme.Spacing.md) {
            Image(systemName: "server.rack")
                .accessibilityHidden(true)
                .font(.system(size: 36))
                .foregroundStyle(.secondary)
            Text("No servers installed yet.")
                .font(AppTheme.Typography.body)
            Text("Browse the catalog below and click Install on the ones you want.")
                .font(AppTheme.Typography.captionSecondary)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(AppTheme.Spacing.xl)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(AppTheme.Colors.backgroundSecondary)
        )
    }

    private var installedServers: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            Text("INSTALLED")
                .font(AppTheme.Typography.captionSecondary)
                .foregroundStyle(AppTheme.Colors.textTertiary)
                .tracking(1.2)

            VStack(spacing: 6) {
                ForEach(mcpService.allConfigs) { config in
                    MCPServerRowView(
                        config: config,
                        state: mcpService.connectionStates[config.name] ?? .disconnected,
                        toolCount: mcpService.toolCount(for: config.name),
                        onToggle: { await mcpService.toggleServer(config) },
                        onReconnect: { await mcpService.reconnect(config) },
                        onEdit: { editingConfig = config },
                        onDelete: { await mcpService.removeServer(config) },
                        onShowLogs: { logsServerName = config.name },
                        onShowTools: { toolsServerName = config.name }
                    )
                }
            }
        }
    }

    private var catalog: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            ForEach(MCPCatalogEntry.Category.allCases, id: \.self) { category in
                let entries = MCPCatalog.entries(in: category)
                if !entries.isEmpty {
                    Text(category.rawValue)
                        .font(AppTheme.Typography.headline)
                        .padding(.top, AppTheme.Spacing.sm)
                    VStack(spacing: 6) {
                        ForEach(entries) { entry in
                            CatalogEntryRow(
                                entry: entry,
                                isInstalled: MCPCatalog.isInstalled(entry, among: mcpService.allConfigs),
                                onInstall: {
                                    if entry.needsSetup {
                                        settingUp = entry
                                    } else {
                                        Task { await mcpService.addServer(entry.template) }
                                    }
                                }
                            )
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Catalog Row

struct CatalogEntryRow: View {
    let entry: MCPCatalogEntry
    let isInstalled: Bool
    let onInstall: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: AppTheme.Spacing.md) {
            Image(systemName: entry.iconSystemName)
                .accessibilityHidden(true)
                .font(.system(size: 18))
                .foregroundStyle(AppTheme.Colors.accentPrimary)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(AppTheme.Colors.backgroundTertiary)
                )

            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name)
                    .font(AppTheme.Typography.body)
                    .fontWeight(.medium)
                Text(entry.description)
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                if let hint = entry.setupHint {
                    Label(hint, systemImage: "info.circle")
                        .font(.system(size: 10))
                        .foregroundStyle(AppTheme.Colors.statusWarning)
                        .padding(.top, 2)
                }
                // Setup notes send people to the server's own instructions.
                if let address = entry.officialURL, let url = URL(string: address) {
                    Link("Project page", destination: url)
                        .font(.system(size: 10))
                        .help(address)
                        .accessibilityLabel("\(entry.name) project page")
                }
            }

            Spacer()

            if isInstalled {
                Label("Installed", systemImage: "checkmark.circle.fill")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.Colors.statusOnline)
            } else {
                Button(entry.needsSetup ? "Set Up…" : "Install", action: onInstall)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
        }
        .padding(AppTheme.Spacing.md)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(AppTheme.Colors.backgroundSecondary.opacity(0.5))
        )
    }
}

// MARK: - Installed Server Row

struct MCPServerRowView: View {
    let config: MCPServerConfig
    let state: MCPConnectionState
    let toolCount: Int
    let onToggle: () async -> Void
    let onReconnect: () async -> Void
    let onEdit: () -> Void
    let onDelete: () async -> Void
    let onShowLogs: () -> Void
    let onShowTools: () -> Void

    /// Surfaced inline rather than thrown away — an OAuth failure is usually
    /// something the user has to act on (wrong account, denied consent).
    @State private var oauthError: String?
    /// True while the browser is open for sign-in, so the menu offers Cancel
    /// instead of starting a second attempt.
    @State private var isSigningIn = false
    @State private var confirmingDelete = false
    /// The sign-in service that wants a client ID, while asking for one.
    @State private var askingForClient: MCPClientIDRequest?

    /// Where to sign in: nil for a program, or a server with its own key.
    private var signInAddress: URL? {
        guard case .http(let address, let headers) = config.transport,
              !(headers ?? [:]).keys.contains(where: { $0.caseInsensitiveCompare("Authorization") == .orderedSame }) else { return nil }
        return URL(string: address)
    }

    /// Set when the server turned something down for lack of a sign-in.
    private var challenge: MCPSignInChallenge? {
        config.enabled ? MCPOAuthService.shared.challenges[config.name] : nil
    }

    private func signIn(at address: URL, as client: MCPOAuthClient? = nil) {
        Task {
            oauthError = nil
            isSigningIn = true
            defer { isSigningIn = false }
            do {
                try await MCPOAuthService.shared.signIn(serverName: config.name, serverURL: address, typed: client)
                await onReconnect()
            } catch MCPOAuthError.cancelled {
                // The user cancelled; nothing to report.
            } catch MCPOAuthError.clientNeeded(let host) {
                askingForClient = MCPClientIDRequest(host: host, address: address)
            } catch {
                oauthError = error.localizedDescription
            }
        }
    }

    var body: some View {
        HStack(spacing: AppTheme.Spacing.md) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(config.name)
                        .font(AppTheme.Typography.body)
                        .fontWeight(.medium)
                    ConnectionStatusBadge(state: state)
                    if case .connected = state, toolCount > 0 {
                        Text("\(toolCount) tool\(toolCount == 1 ? "" : "s")")
                            .font(.system(size: 10, weight: .medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                Capsule().fill(AppTheme.Colors.backgroundTertiary)
                            )
                    }
                }
                Text(transportDescription)
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if case .failed(let message) = state {
                    Text(message)
                        .font(.system(size: 11))
                        .foregroundStyle(AppTheme.Colors.statusOffline)
                        .lineLimit(2)
                        .help(message)
                }
                if let oauthError {
                    Text(oauthError)
                        .font(.system(size: 11))
                        .foregroundStyle(AppTheme.Colors.statusOffline)
                        .lineLimit(2)
                        .help(oauthError)
                }
            }

            Spacer()

            // In sight when it's what the server waits for: it was only in
            // the menu, which the error had to explain.
            if let signInAddress, isSigningIn || challenge != nil {
                Button(isSigningIn ? "Cancel Sign-In" : challenge?.needsMoreAccess == true ? "Sign In Again…" : "Sign In…") {
                    if isSigningIn { MCPOAuthService.shared.cancelSignIn() } else { signIn(at: signInAddress) }
                }
                .controlSize(.small)
                .help("Opens the server's sign-in page in your browser")
            }

            Toggle("", isOn: Binding(
                get: { config.enabled },
                set: { _ in Task { await onToggle() } }
            ))
            .labelsHidden()
            .accessibilityLabel("Enable \(config.name)")

            Menu {
                if case .failed = state {
                    Button {
                        Task { await onReconnect() }
                    } label: {
                        Label("Reconnect", systemImage: "arrow.clockwise")
                    }
                }
                // Remote servers increasingly require OAuth rather than a
                // hand-typed API key header.
                if let signInAddress {
                    Divider()
                    if isSigningIn {
                        Button {
                            MCPOAuthService.shared.cancelSignIn()
                        } label: {
                            Label("Cancel Sign-In", systemImage: "xmark.circle")
                        }
                    } else {
                        let isSignedIn = MCPOAuthService.shared.isSignedIn(serverName: config.name)
                        Button {
                            signIn(at: signInAddress)
                        } label: {
                            Label(isSignedIn ? "Sign In Again…" : "Sign In…", systemImage: "person.crop.circle.badge.checkmark")
                        }
                        if isSignedIn {
                            Button {
                                MCPOAuthService.shared.signOut(serverName: config.name)
                            } label: {
                                Label("Sign Out", systemImage: "person.crop.circle.badge.xmark")
                            }
                        }
                    }
                }
                Button {
                    onShowLogs()
                } label: {
                    Label("Show Logs", systemImage: "doc.text.magnifyingglass")
                }
                Button {
                    onShowTools()
                } label: {
                    Label("Tools…", systemImage: "wrench.and.screwdriver")
                }
                Button("Edit", action: onEdit)
                Button("Delete", role: .destructive) {
                    confirmingDelete = true
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .foregroundStyle(.secondary)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("More for \(config.name)")
        }
        .confirmationDialog("Delete \(config.name)?", isPresented: $confirmingDelete) {
            Button("Delete", role: .destructive) {
                Task { await onDelete() }
            }
        } message: {
            Text("Its settings, including any keys in its environment or headers, are removed.")
        }
        .sheet(item: $askingForClient) { request in
            MCPClientIDSheet(serverName: config.name, host: request.host) { client in
                askingForClient = nil
                if let client { signIn(at: request.address, as: client) }
            }
        }
        .padding(AppTheme.Spacing.md)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(AppTheme.Colors.backgroundSecondary)
        )
    }

    private var transportDescription: String {
        switch config.transport {
        case .stdio(let command, let args, _):
            return "\(command) \(MCPCommandLine.join(args))"
        case .http(let url, _):
            return url
        }
    }
}

struct MCPClientIDRequest: Identifiable {
    let host: String
    let address: URL
    var id: String { host }
}

/// Asks for a client ID, for sign-in services such as GitHub's and Google's
/// that have each app registered by hand. Those couldn't be used at all.
struct MCPClientIDSheet: View {
    let serverName: String
    let host: String
    /// nil when it was called off.
    let onDone: (MCPOAuthClient?) -> Void

    @State private var clientID = ""
    @State private var secret = ""

    private var trimmedID: String { clientID.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
            Text("Sign In to \(serverName)")
                .font(AppTheme.Typography.title2)
            Text("\(host) wants every app registered by hand first. Register one in its developer settings, with this as the redirect (or callback) URL, then enter the client ID it gives you.")
                .font(AppTheme.Typography.captionSecondary)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Text(MCPOAuthRequests.redirectURI)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(MCPOAuthRequests.redirectURI, forType: .string)
                }
                .controlSize(.small)
                .accessibilityLabel("Copy the redirect URL")
            }
            Form {
                TextField("Client ID", text: $clientID)
                SecureField("Client secret", text: $secret, prompt: Text("Only if you were given one"))
            }
            .formStyle(.grouped)
            HStack {
                Button("Cancel") { onDone(nil) }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Continue in Browser") {
                    let secret = secret.trimmingCharacters(in: .whitespacesAndNewlines)
                    onDone(MCPOAuthClient(id: trimmedID, secret: secret.isEmpty ? nil : secret))
                }
                .buttonStyle(.borderedProminent)
                .disabled(trimmedID.isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(AppTheme.Spacing.xl)
        .frame(width: 480)
    }
}

struct ConnectionStatusBadge: View {
    let state: MCPConnectionState

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(statusColor)
                .frame(width: 7, height: 7)
            Text(statusText)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(statusColor)
        }
    }

    private var statusColor: Color {
        switch state {
        case .connected: return .green
        case .connecting: return .orange
        case .disconnected: return .gray
        case .failed: return .red
        }
    }

    private var statusText: String {
        switch state {
        case .connected: return "Connected"
        case .connecting: return "Connecting"
        case .disconnected: return "Off"
        case .failed: return "Error"
        }
    }
}

// MARK: - Custom Server Sheet

/// How a server is reached: a program LocalMind starts, or a URL.
enum MCPServerKind: String, CaseIterable, Identifiable {
    case command = "Command"
    case remote = "URL"
    var id: String { rawValue }
}

/// The fields shared by the add and edit sheets, for either kind of server.
struct MCPServerFields: View {
    let kind: MCPServerKind
    @Binding var command: String
    @Binding var args: String
    @Binding var envVars: String
    @Binding var url: String
    @Binding var headers: String

    var body: some View {
        switch kind {
        case .command:
            TextField("Command", text: $command, prompt: Text("npx"))
                .help("npx, uvx, node, python, or an absolute path")
            TextField("Arguments", text: $args, prompt: Text("-y @modelcontextprotocol/server-filesystem ~/Documents"))
                .help("Separated by spaces, as in Terminal. Quote an argument that contains spaces: \"~/My Notes\"")
            TextField("Environment (KEY=value, one per line)", text: $envVars, axis: .vertical)
                .lineLimit(3...8)
        case .remote:
            TextField("URL", text: $url, prompt: Text("https://example.com/mcp"))
                .help("The server's MCP endpoint (Streamable HTTP), often ending in /mcp")
            TextField("Headers (Name: value, one per line)", text: $headers, axis: .vertical)
                .lineLimit(2...6)
                .help("Only if the server takes an API key in a header. Servers that use sign-in don't need one: choose Sign In… from the server's menu after adding it.")
        }
    }

    /// The transport the fields describe, or nil while they're incomplete.
    var transport: MCPTransport? {
        switch kind {
        case .command:
            let trimmed = command.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return nil }
            let env = MCPEnvironmentText.parse(envVars)
            return .stdio(command: trimmed, args: MCPCommandLine.split(args), env: env.isEmpty ? nil : env)
        case .remote:
            guard let parsed = MCPRemoteText.url(url) else { return nil }
            let parsedHeaders = MCPRemoteText.parseHeaders(headers)
            return .http(url: parsed.absoluteString, headers: parsedHeaders.isEmpty ? nil : parsedHeaders)
        }
    }
}

struct AddCustomServerView: View {
    let mcpService: MCPService
    let onDismiss: () -> Void

    @State private var name = ""
    @State private var kind: MCPServerKind = .command
    // Empty, with examples as placeholders: filled in, the example's
    // arguments were easily added along with another server's command.
    @State private var command = ""
    @State private var args = ""
    @State private var envVars = ""
    @State private var url = ""
    @State private var headers = ""
    @State private var enabled = true
    @State private var pasteProblem: String?

    /// Fills the fields from the clipboard. Of several servers, the first
    /// that isn't installed yet, so pasting again gets the next.
    private func paste() {
        let found = MCPPastedConfig.servers(in: NSPasteboard.general.string(forType: .string) ?? "")
        let taken = Set(mcpService.allConfigs.map { $0.name.lowercased() })
        guard let server = found.first(where: { !taken.contains($0.name.lowercased()) }) ?? found.first else {
            pasteProblem = "The clipboard has no server in it. Copy the JSON, the command or the address from the server's instructions."
            return
        }
        pasteProblem = nil
        if !server.name.isEmpty { name = server.name }
        switch server.transport {
        case .stdio(let pastedCommand, let pastedArgs, let env):
            kind = .command
            command = pastedCommand
            args = MCPCommandLine.join(pastedArgs)
            envVars = (env ?? [:]).map { "\($0.key)=\($0.value)" }.sorted().joined(separator: "\n")
        case .http(let address, let pastedHeaders):
            kind = .remote
            url = address
            headers = MCPRemoteText.formatHeaders(pastedHeaders)
        }
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespaces) }

    /// Adding under a name that's taken would replace that server.
    private var nameIsTaken: Bool {
        mcpService.allConfigs.contains { $0.name.caseInsensitiveCompare(trimmedName) == .orderedSame }
    }

    private var fields: MCPServerFields {
        MCPServerFields(kind: kind, command: $command, args: $args, envVars: $envVars, url: $url, headers: $headers)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
            HStack {
                Text("Add Custom MCP Server")
                    .font(AppTheme.Typography.title2)
                Spacer()
                Button("Fill In from Clipboard", action: paste)
                    .controlSize(.small)
                    .help("Reads the JSON, command or address copied from a server's instructions")
            }

            Form {
                TextField("Name", text: $name)
                    .help("Friendly label shown in the sidebar")
                Picker("Runs as", selection: $kind) {
                    ForEach(MCPServerKind.allCases) { kind in
                        Text(kind == .command ? "A command on this Mac" : "A remote server (URL)").tag(kind)
                    }
                }
                .pickerStyle(.segmented)
                fields
                Toggle("Enable after adding", isOn: $enabled)
            }
            .formStyle(.grouped)

            if let pasteProblem {
                Text(pasteProblem)
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(AppTheme.Colors.accentOrange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if nameIsTaken {
                Text("A server named \"\(trimmedName)\" is already installed. Choose another name, or edit that one.")
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(AppTheme.Colors.accentOrange)
            } else if kind == .remote, !url.trimmingCharacters(in: .whitespaces).isEmpty, fields.transport == nil {
                Text("Enter the full address, starting with https://")
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(AppTheme.Colors.accentOrange)
            }

            HStack {
                Button("Cancel", action: onDismiss)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Add") {
                    guard let transport = fields.transport else { return }
                    let config = MCPServerConfig(name: trimmedName, transport: transport, enabled: enabled)
                    // Its row shows it connecting. The sheet used to stay up
                    // until it had, a minute for a first npx download, saying
                    // meanwhile that the name was taken.
                    Task { await mcpService.addServer(config) }
                    onDismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(trimmedName.isEmpty || nameIsTaken || fields.transport == nil)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(AppTheme.Spacing.xl)
        .frame(width: 520)
    }
}

// MARK: - Edit Sheet

struct EditMCPServerView: View {
    let mcpService: MCPService
    let config: MCPServerConfig
    /// The catalog entry being set up, when it isn't installed yet.
    let entry: MCPCatalogEntry?
    let onDismiss: () -> Void

    private let kind: MCPServerKind
    @State private var command = ""
    @State private var args = ""
    @State private var envVars = ""
    @State private var url = ""
    @State private var headers = ""

    init(mcpService: MCPService, config: MCPServerConfig, installing entry: MCPCatalogEntry? = nil,
         onDismiss: @escaping () -> Void) {
        self.mcpService = mcpService
        self.config = config
        self.entry = entry
        self.onDismiss = onDismiss

        // A remote server is edited as one: this sheet used to show its URL
        // as a command and save it back as a program to run, breaking it.
        switch config.transport {
        case .stdio(let cmd, let argList, let env):
            kind = .command
            _command = State(initialValue: cmd)
            _args = State(initialValue: MCPCommandLine.join(argList))
            _envVars = State(initialValue: (env ?? [:])
                .map { "\($0.key)=\($0.value)" }
                .sorted()
                .joined(separator: "\n"))
        case .http(let address, let headerValues):
            kind = .remote
            _url = State(initialValue: address)
            _headers = State(initialValue: MCPRemoteText.formatHeaders(headerValues))
        }
    }

    private var fields: MCPServerFields {
        MCPServerFields(kind: kind, command: $command, args: $args, envVars: $envVars, url: $url, headers: $headers)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
            Text(entry == nil ? "Edit \(config.name)" : "Set Up \(config.name)")
                .font(AppTheme.Typography.title2)

            if let hint = entry?.setupHint {
                Text(hint)
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Form {
                fields
            }
            .formStyle(.grouped)

            HStack {
                Button("Cancel", action: onDismiss)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(entry == nil ? "Save" : "Install") {
                    guard let transport = fields.transport else { return }
                    let newConfig = MCPServerConfig(name: config.name, transport: transport, enabled: config.enabled)
                    Task { await mcpService.addServer(newConfig) }
                    onDismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(fields.transport == nil)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(AppTheme.Spacing.xl)
        .frame(width: 520)
    }
}

// MARK: - Log Sheet

/// `sheet(item:)` needs an Identifiable wrapper because the bound value
/// (server name `String`) isn't itself Identifiable.
struct MCPLogIdentifier: Identifiable {
    let name: String
    var id: String { name }
}

struct MCPLogSheet: View {
    let mcpService: MCPService
    let serverName: String
    let onDismiss: () -> Void

    @State private var lines: [MCPLogLine] = []
    /// Whether new lines are scrolled to as they come. Not while someone has
    /// scrolled up to read: a busy server's log pulled them back to its end
    /// every second.
    @State private var isFollowingLatest = true
    @State private var refreshTimer: Timer?

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            HStack {
                Text("\(serverName) logs")
                    .font(AppTheme.Typography.title2)
                Spacer()
                // Each line can be selected, but only one at a time.
                Button("Copy All") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(
                        lines.map { "\(timeString($0.timestamp)) \($0.text)" }.joined(separator: "\n"),
                        forType: .string)
                }
                .disabled(lines.isEmpty)
                Button("Clear") {
                    Task {
                        await mcpService.clearLogs(for: serverName)
                        lines = []
                    }
                }
                .disabled(lines.isEmpty)
                Button("Close", action: onDismiss)
                    .keyboardShortcut(.cancelAction)
            }

            if lines.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "doc.text")
                        .accessibilityHidden(true)
                        .font(.system(size: 32))
                        .foregroundStyle(.secondary)
                    Text("No log output yet.")
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(lines) { line in
                                HStack(alignment: .top, spacing: 8) {
                                    Text(timeString(line.timestamp))
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(AppTheme.Colors.textTertiary)
                                        .frame(width: 60, alignment: .leading)
                                    Text(line.text)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(line.source == .transport ? .orange : .primary)
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .id(line.id)
                            }
                        }
                        .padding(8)
                    }
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(AppTheme.Colors.backgroundSecondary)
                    )
                    // The newest line, not the count: once the log is at its
                    // cap the count stops changing while lines keep coming.
                    .onScrollGeometryChange(for: ChatScrollSpot.self, of: { ChatScrollSpot($0) }) { old, new in
                        isFollowingLatest = ChatScrollSpot.follows(was: isFollowingLatest, from: old, to: new)
                    }
                    .onChange(of: lines.last?.id) { _, _ in
                        if isFollowingLatest, let last = lines.last {
                            // Not animated: see `scrollToBottom` in ChatView.
                            proxy.scrollTo(last.id, anchor: .bottom)
                        }
                    }
                }
            }
        }
        .padding(AppTheme.Spacing.xl)
        .frame(width: 680, height: 480)
        .task { await reload() }
        // Cheap polling — the ring buffer is on the actor; an actor signal
        // would be cleaner but this sheet is transient and 1Hz refresh is
        // invisible to the user.
        .onAppear {
            refreshTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { _ in
                Task { @MainActor in await reload() }
            }
        }
        .onDisappear {
            refreshTimer?.invalidate()
            refreshTimer = nil
        }
    }

    private func reload() async {
        lines = await mcpService.recentLogs(for: serverName)
    }

    /// One formatter for every row, instead of one per row per refresh.
    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    private func timeString(_ date: Date) -> String {
        Self.timeFormatter.string(from: date)
    }
}

// MARK: - Tools Sheet

struct MCPToolsSheet: View {
    let mcpService: MCPService
    let serverName: String
    let onDismiss: () -> Void

    var body: some View {
        let tools = mcpService.allToolsByServer[serverName] ?? []
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(serverName) tools")
                        .font(AppTheme.Typography.title2)
                    Text("Disabled tools are hidden from the model entirely.")
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Close", action: onDismiss)
                    .keyboardShortcut(.cancelAction)
            }

            if tools.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "wrench.and.screwdriver")
                        .accessibilityHidden(true)
                        .font(.system(size: 32))
                        .foregroundStyle(.secondary)
                    Text("No tools available — the server isn't connected.")
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(tools) { tool in
                            let enabled = mcpService.isToolEnabled(server: serverName, tool: tool.name)
                            HStack(alignment: .top, spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(tool.name)
                                        .font(.system(size: 13, weight: .medium, design: .monospaced))
                                        .foregroundStyle(enabled ? .primary : .secondary)
                                    if let effect = tool.effect {
                                        Label(effect == .onlyReads ? "Only reads" : "Can delete or overwrite",
                                              systemImage: effect == .onlyReads ? "eye" : "exclamationmark.triangle")
                                            .font(AppTheme.Typography.captionSecondary)
                                            .foregroundStyle(effect == .onlyReads ? AppTheme.Colors.textSecondary : AppTheme.Colors.accentOrange)
                                            .help("What the server says about this tool")
                                    }
                                    if let desc = tool.description, !desc.isEmpty {
                                        Text(desc)
                                            .font(AppTheme.Typography.captionSecondary)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(3)
                                    }
                                }
                                Spacer()
                                Toggle("", isOn: Binding(
                                    get: { enabled },
                                    set: { newValue in
                                        Task {
                                            await mcpService.setToolEnabled(newValue, server: serverName, tool: tool.name)
                                        }
                                    }
                                ))
                                .labelsHidden()
                                .accessibilityLabel("Offer \(tool.name) to the model")
                            }
                            .padding(10)
                            .background(
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(AppTheme.Colors.backgroundSecondary)
                            )
                        }
                    }
                }
            }
        }
        .padding(AppTheme.Spacing.xl)
        .frame(width: 580, height: 520)
    }
}

// MARK: - Tool-call Activity Log

/// Read-only audit trail of every tool call the AI attempted this session.
struct MCPAuditLogView: View {
    let mcpService: MCPService
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Tool Activity")
                        .font(AppTheme.Typography.headline)
                    Text("Every tool call the AI has made this session.")
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Clear") { mcpService.clearAuditLog() }
                    .disabled(mcpService.auditLog.isEmpty)
                Button("Close", action: onClose)
                    .keyboardShortcut(.cancelAction)
            }

            Divider()

            if mcpService.auditLog.isEmpty {
                VStack(spacing: AppTheme.Spacing.sm) {
                    Image(systemName: "checklist")
                        .accessibilityHidden(true)
                        .font(.system(size: 30))
                        .foregroundStyle(.secondary)
                    Text("No tool calls yet.")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(mcpService.auditLog.reversed()) { record in
                            auditRow(record)
                        }
                    }
                }
            }
        }
        .padding(AppTheme.Spacing.lg)
        .frame(width: 560, height: 480)
    }

    private func auditRow(_ record: MCPToolCallRecord) -> some View {
        HStack(alignment: .top, spacing: AppTheme.Spacing.sm) {
            Image(systemName: record.status.systemImage)
                // The status is written beside it.
                .accessibilityHidden(true)
                .foregroundStyle(color(for: record.status))
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text("\(record.serverName): \(MCPService.displayName(ofTool: record.toolName))")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(AppTheme.Colors.textPrimary)
                    Text("· \(record.status.rawValue)")
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(color(for: record.status))
                    Spacer()
                    Text(record.timestamp.formatted(date: .omitted, time: .standard))
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(AppTheme.Colors.textTertiary)
                }
                Text(record.detail)
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(AppTheme.Spacing.sm)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(AppTheme.Colors.backgroundSecondary.opacity(0.5))
        )
    }

    private func color(for status: MCPToolCallRecord.Status) -> Color {
        switch status {
        case .allowed: return .green
        case .denied:  return .orange
        case .error:   return .red
        }
    }
}
