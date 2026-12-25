//
//  MCPModels.swift
//  LocalMind
//

import Foundation
import Security

// MARK: - JSON-RPC 2.0

nonisolated struct JSONRPCRequest: Codable, Sendable {
    let jsonrpc: String
    let id: JSONRPCID
    let method: String
    let params: [String: AnyCodable]?

    init(id: JSONRPCID, method: String, params: [String: AnyCodable]?) {
        self.jsonrpc = "2.0"
        self.id = id
        self.method = method
        self.params = params
    }
}

nonisolated struct JSONRPCResponse: Codable, Sendable {
    let jsonrpc: String
    let id: JSONRPCID
    let result: AnyCodable?
    let error: JSONRPCError?
}

/// The fields that say what kind of JSON-RPC message a line is: requests
/// and notifications carry a method, responses don't.
nonisolated struct JSONRPCEnvelope: Decodable, Sendable {
    let id: JSONRPCID?
    let method: String?
}

nonisolated struct JSONRPCNotification: Codable, Sendable {
    let jsonrpc: String
    let method: String
    let params: [String: AnyCodable]?
}

nonisolated struct JSONRPCError: Codable, Sendable, Error {
    let code: Int
    let message: String
    let data: AnyCodable?
}

/// An error reply, whether or not it says which request it's for.
nonisolated struct JSONRPCErrorBody: Decodable, Sendable {
    let error: JSONRPCError
}

nonisolated enum JSONRPCID: Codable, Sendable, Hashable {
    case string(String)
    case number(Int)
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let str = try? container.decode(String.self) {
            self = .string(str)
        } else if let num = try? container.decode(Int.self) {
            self = .number(num)
        } else {
            self = .null
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let s): try container.encode(s)
        case .number(let n): try container.encode(n)
        case .null: try container.encodeNil()
        }
    }
}

/// Type-erased Codable wrapper for arbitrary JSON values.
nonisolated struct AnyCodable: @unchecked Sendable, Codable {
    let value: Any

    init(_ value: Any) {
        self.value = value
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            value = NSNull()
        } else if let bool = try? container.decode(Bool.self) {
            value = bool
        } else if let int = try? container.decode(Int.self) {
            value = int
        } else if let double = try? container.decode(Double.self) {
            value = double
        } else if let string = try? container.decode(String.self) {
            value = string
        } else if let array = try? container.decode([AnyCodable].self) {
            value = array.map { $0.value }
        } else if let dict = try? container.decode([String: AnyCodable].self) {
            value = dict.mapValues { $0.value }
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Cannot decode AnyCodable")
        }
    }

    /// The wrapped value as plain Foundation types, safe to hand to
    /// `JSONSerialization`.
    ///
    /// `AnyCodable` is a Swift struct, so passing one into
    /// `JSONSerialization.data(withJSONObject:)` — directly or nested inside a
    /// dictionary — raises `NSInvalidArgumentException`. That's an
    /// Objective-C exception, which `try` does **not** catch: it terminates the
    /// process. Anything built for JSONSerialization must go through this.
    var jsonValue: Any { Self.unwrapped(value) }

    static func unwrapped(_ value: Any) -> Any {
        if let wrapped = value as? AnyCodable { return unwrapped(wrapped.value) }
        if let array = value as? [Any] { return array.map(unwrapped) }
        if let dictionary = value as? [String: Any] { return dictionary.mapValues(unwrapped) }
        return value
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch value {
        case is NSNull: try container.encodeNil()
        case let v as Bool: try container.encode(v)
        case let v as Int: try container.encode(v)
        case let v as Double: try container.encode(v)
        case let v as String: try container.encode(v)
        case let v as [Any]: try container.encode(v.map(AnyCodable.init))
        case let v as [String: Any]: try container.encode(v.mapValues(AnyCodable.init))
        case let v as AnyCodable: try v.encode(to: encoder)
        default:
            let context = EncodingError.Context(codingPath: container.codingPath, debugDescription: "Cannot encode value of type \(type(of: value))")
            throw EncodingError.invalidValue(value, context)
        }
    }
}

// MARK: - MCP Protocol

nonisolated struct MCPInitializeRequest: Codable, Sendable {
    let protocolVersion: String
    let capabilities: MCPClientCapabilities
    let clientInfo: MCPImplementation
}

nonisolated struct MCPClientCapabilities: Codable, Sendable {
    let roots: MCPRootsCapability?
    let sampling: MCPSamplingCapability?
}

nonisolated struct MCPRootsCapability: Codable, Sendable {
    let listChanged: Bool?
}

nonisolated struct MCPSamplingCapability: Codable, Sendable {}

nonisolated struct MCPImplementation: Codable, Sendable {
    let name: String
    let version: String
}

nonisolated struct MCPInitializeResponse: Codable, Sendable {
    let protocolVersion: String
    let capabilities: MCPServerCapabilities
    let serverInfo: MCPImplementation
}

nonisolated struct MCPServerCapabilities: Codable, Sendable {
    let tools: MCPToolsCapability?
    let resources: MCPResourcesCapability?
    let prompts: MCPPromptsCapability?
    let logging: MCPLoggingCapability?
}

nonisolated struct MCPToolsCapability: Codable, Sendable {
    let listChanged: Bool?
}

nonisolated struct MCPResourcesCapability: Codable, Sendable {
    let subscribe: Bool?
    let listChanged: Bool?
}

nonisolated struct MCPPromptsCapability: Codable, Sendable {
    let listChanged: Bool?
}

nonisolated struct MCPLoggingCapability: Codable, Sendable {}

nonisolated struct MCPTool: Codable, Sendable, Identifiable, Hashable {
    let name: String
    let description: String?
    let inputSchema: AnyCodable
    /// What the server says about how the tool behaves. Kept loose: one that
    /// writes it wrongly would otherwise lose its whole list of tools.
    var annotations: AnyCodable? = nil

    var id: String { name }

    /// What a tool does to things, by the server's own account.
    enum Effect: Sendable { case onlyReads, canDestroy }

    /// Nil when the server doesn't say. A hint and no more, as the protocol
    /// warns: it is shown to people and never decides whether they're asked.
    var effect: Effect? {
        guard let hints = annotations?.jsonValue as? [String: Any] else { return nil }
        if hints["readOnlyHint"] as? Bool == true { return .onlyReads }
        return hints["destructiveHint"] as? Bool == true ? .canDestroy : nil
    }

    /// The first sentence of the description, on one line. The rest is
    /// advice to the model, often pages of it.
    var summary: String? {
        let line = (description ?? "").split(whereSeparator: \.isNewline).lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
        guard let line else { return nil }
        var sentence = line
        if let end = line.range(of: ". ") { sentence = String(line[..<end.lowerBound]) + "." }
        return sentence.count > 160 ? String(sentence.prefix(160)) + "…" : sentence
    }

    static func == (lhs: MCPTool, rhs: MCPTool) -> Bool { lhs.name == rhs.name }
    func hash(into hasher: inout Hasher) { hasher.combine(name) }
}

nonisolated struct MCPListToolsResponse: Codable, Sendable {
    let tools: [MCPTool]
    let nextCursor: String?
}

nonisolated struct MCPCallToolResponse: Decodable, Sendable {
    let content: [MCPToolContent]
    let isError: Bool?

    private enum CodingKeys: String, CodingKey { case content, isError, structuredContent }

    /// Servers may send their result as data (`structuredContent`), and are
    /// only advised to repeat it as text. When they don't, the data stands in.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isError = try container.decodeIfPresent(Bool.self, forKey: .isError)
        let structured = try container.decodeIfPresent(AnyCodable.self, forKey: .structuredContent)
        let blocks = try container.decodeIfPresent([MCPToolContent].self, forKey: .content)
        if let blocks, !blocks.isEmpty || structured == nil {
            content = blocks
        } else if let structured, let json = try? JSONEncoder().encode(structured) {
            content = [MCPToolContent(type: "text", text: String(decoding: json, as: UTF8.self), data: nil, mimeType: nil)]
        } else {
            throw DecodingError.keyNotFound(CodingKeys.content, .init(
                codingPath: container.codingPath, debugDescription: "The tool's answer has no content."
            ))
        }
    }
}

nonisolated struct MCPToolContent: Decodable, Sendable {
    let type: String
    /// What the model reads: the block's text, or for other kinds of block
    /// the text of the file in it or a line saying what came back.
    let text: String?
    let data: String?
    let mimeType: String?
    /// The name of the file in a "resource" block.
    let fileName: String?
    /// Where a "resource_link" block points.
    let link: String?

    init(type: String, text: String?, data: String?, mimeType: String?) {
        fileName = nil
        link = nil
        self.type = type
        self.text = text
        self.data = data
        self.mimeType = mimeType
    }

    private enum CodingKeys: String, CodingKey { case type, text, data, mimeType, resource, uri, name, description }

    private nonisolated struct Resource: Decodable {
        let uri: String?
        let mimeType: String?
        let text: String?
        let blob: String?
    }

    /// Only text blocks used to be read. A tool that answered with a file's
    /// contents, a link or a picture was reported to the model as having
    /// returned nothing.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try container.decode(String.self, forKey: .type)
        let ownType = try container.decodeIfPresent(String.self, forKey: .mimeType)
        let ownText = try container.decodeIfPresent(String.self, forKey: .text)
        let resource = type == "resource" ? try container.decodeIfPresent(Resource.self, forKey: .resource) : nil
        data = try container.decodeIfPresent(String.self, forKey: .data) ?? resource?.blob
        link = type == "resource_link" ? try container.decodeIfPresent(String.self, forKey: .uri) : nil
        fileName = resource?.uri?.split(separator: "/").last.map { $0.removingPercentEncoding ?? String($0) }
        switch type {
        case "resource":
            mimeType = ownType ?? resource?.mimeType
            text = ownText ?? resource?.text ?? resource?.uri.map {
                "[A file that isn't text was returned: \($0)]"
            }
        case "resource_link":
            mimeType = ownType
            let uri = try container.decodeIfPresent(String.self, forKey: .uri) ?? ""
            let parts = [
                try container.decodeIfPresent(String.self, forKey: .name),
                try container.decodeIfPresent(String.self, forKey: .description),
            ].compactMap { $0 }.filter { !$0.isEmpty }
            text = ownText ?? (parts.isEmpty ? uri : "\(parts.joined(separator: " - ")): \(uri)")
        case "image", "audio":
            mimeType = ownType
            text = ownText ?? "[\(type == "image" ? "An image" : "Audio") was returned, which can't be read here]"
        default:
            mimeType = ownType
            text = ownText
        }
    }
}

// MARK: - Server Configuration

nonisolated struct MCPServerConfig: Codable, Sendable, Identifiable, Hashable {
    var id: String { name }
    var name: String
    var transport: MCPTransport
    var enabled: Bool
}

nonisolated enum MCPTransport: Codable, Sendable, Hashable {
    case stdio(command: String, args: [String], env: [String: String]?)
    case http(url: String, headers: [String: String]?)

    enum CodingKeys: String, CodingKey {
        case type, command, args, env, url, headers
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)
        switch type {
        case "stdio":
            let command = try container.decode(String.self, forKey: .command)
            let args = try container.decodeIfPresent([String].self, forKey: .args) ?? []
            let env = try container.decodeIfPresent([String: String].self, forKey: .env)
            self = .stdio(command: command, args: args, env: env)
        case "http":
            let url = try container.decode(String.self, forKey: .url)
            let headers = try container.decodeIfPresent([String: String].self, forKey: .headers)
            self = .http(url: url, headers: headers)
        default:
            throw DecodingError.dataCorruptedError(forKey: .type, in: container, debugDescription: "Unknown transport type")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .stdio(let command, let args, let env):
            try container.encode("stdio", forKey: .type)
            try container.encode(command, forKey: .command)
            try container.encode(args, forKey: .args)
            try container.encodeIfPresent(env, forKey: .env)
        case .http(let url, let headers):
            try container.encode("http", forKey: .type)
            try container.encode(url, forKey: .url)
            try container.encodeIfPresent(headers, forKey: .headers)
        }
    }
}

// MARK: - Log Line

nonisolated struct MCPLogLine: Sendable, Hashable, Identifiable {
    enum Source: String, Sendable { case stderr, transport }

    let id = UUID()
    let timestamp: Date
    let source: Source
    let text: String
}

// MARK: - Connection State

nonisolated enum MCPConnectionState: Sendable {
    case disconnected
    case connecting
    case connected(serverInfo: MCPImplementation, capabilities: MCPServerCapabilities)
    case failed(String)
}

// MARK: - Environment text

/// The "KEY=value, one per line" text in the MCP server editors.
nonisolated enum MCPEnvironmentText {
    /// Reads the lines people paste from a `.env` file or a README: blank
    /// lines and `#` comments are skipped, a leading `export` is dropped, and
    /// surrounding quotes are removed. Quotes used to be passed to the server
    /// as part of the value, so a pasted `API_KEY="…"` failed to authenticate,
    /// and a `KEY=` line (an empty value) was dropped.
    static func parse(_ raw: String) -> [String: String] {
        var result: [String: String] = [:]
        for rawLine in raw.split(whereSeparator: \.isNewline) {
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            if line.hasPrefix("export ") {
                line = String(line.dropFirst("export ".count)).trimmingCharacters(in: .whitespaces)
            }
            guard let equals = line.firstIndex(of: "=") else { continue }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty else { continue }
            var value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, let first = value.first, first == "\"" || first == "'", value.last == first {
                value = String(value.dropFirst().dropLast())
            }
            result[key] = value
        }
        return result
    }
}

// MARK: - Command-line text

/// The "Arguments" text in the MCP server editors, read the way a shell
/// would: quotes keep spaces inside one argument ("~/My Notes"), and a
/// backslash escapes the next character. Splitting on every space used to
/// break any path with a space in it into pieces.
nonisolated enum MCPCommandLine {
    static func split(_ text: String) -> [String] {
        var args: [String] = []
        var current = ""
        var inArgument = false
        var quote: Character?
        var escaping = false
        for char in text {
            if escaping {
                // Inside double quotes a backslash only escapes a quote or
                // another backslash; before anything else it's kept, so
                // "\d+" stays as typed.
                if quote == "\"" && char != "\"" && char != "\\" {
                    current.append("\\")
                }
                current.append(char)
                escaping = false
                continue
            }
            if let open = quote {
                if char == open {
                    quote = nil
                } else if char == "\\" && open == "\"" {
                    escaping = true
                } else {
                    current.append(char)
                }
                continue
            }
            switch char {
            case "\\":
                escaping = true
                inArgument = true
            case "\"", "'":
                quote = char
                inArgument = true
            case _ where char.isWhitespace:
                if inArgument {
                    args.append(current)
                    current = ""
                    inArgument = false
                }
            default:
                current.append(char)
                inArgument = true
            }
        }
        if inArgument { args.append(current) }
        return args
    }

    /// The arguments as editable text that `split` reads back unchanged.
    static func join(_ args: [String]) -> String {
        args.map { arg in
            let needsQuotes = arg.isEmpty || arg.contains { $0.isWhitespace || "\"'\\".contains($0) }
            guard needsQuotes else { return arg }
            if !arg.contains("'") { return "'\(arg)'" }
            let escaped = arg.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            return "\"\(escaped)\""
        }
        .joined(separator: " ")
    }

    /// `~` and `~/…` become the home folder, as a shell would expand them.
    /// The server gets its arguments without a shell, so a `~/Documents`
    /// argument otherwise reaches it as a folder literally named "~".
    static func expandingTilde(_ arg: String) -> String {
        guard arg == "~" || arg.hasPrefix("~/") else { return arg }
        return NSString(string: arg).expandingTildeInPath
    }
}

// MARK: - Pasted configuration

/// A server as its own instructions give it: the JSON made for other apps,
/// a command line, or an address. Each part of it had to be picked out and
/// typed into its own field.
nonisolated enum MCPPastedConfig {
    /// The servers in `text`, by name; the name is empty where none is given.
    static func servers(in text: String) -> [MCPServerConfig] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        if trimmed.contains("{") {
            // Instructions often show one entry without the braces around it.
            let bare = trimmed.hasSuffix(",") ? String(trimmed.dropLast()) : trimmed
            for candidate in [trimmed, "{\(bare)}"] {
                if let object = try? JSONSerialization.jsonObject(with: Data(candidate.utf8), options: .json5Allowed) as? [String: Any] {
                    return servers(in: object)
                }
            }
            return []
        }
        guard !trimmed.contains(where: \.isNewline) else { return [] }
        if let url = MCPRemoteText.url(trimmed) {
            return [MCPServerConfig(name: "", transport: .http(url: url.absoluteString, headers: nil), enabled: true)]
        }
        // A sentence isn't a command: only what servers are started with.
        var words = MCPCommandLine.split(trimmed)
        if words.first == "$" { words.removeFirst() }
        guard let command = words.first, words.count > 1,
              runners.contains(command) || command.hasPrefix("/") || command.hasPrefix("~/") else { return [] }
        return [MCPServerConfig(name: "", transport: .stdio(command: command, args: Array(words.dropFirst()), env: nil), enabled: true)]
    }

    private static let runners: Set<String> = [
        "npx", "uvx", "node", "python", "python3", "docker", "uv", "bunx", "bun", "deno", "pipx", "pnpm", "yarn"
    ]

    private static func servers(in object: [String: Any]) -> [MCPServerConfig] {
        // Claude Desktop, Cursor and LM Studio say "mcpServers", VS Code
        // "servers", on its own or under "mcp".
        for key in ["mcpServers", "servers", "mcp"] {
            if let inner = object[key] as? [String: Any] { return servers(in: inner) }
        }
        if let transport = transport(of: object) {
            return [MCPServerConfig(name: object["name"] as? String ?? "", transport: transport, enabled: true)]
        }
        return object.sorted { $0.key < $1.key }.compactMap { name, value in
            (value as? [String: Any]).flatMap(transport(of:)).map {
                MCPServerConfig(name: name, transport: $0, enabled: true)
            }
        }
    }

    private static func transport(of entry: [String: Any]) -> MCPTransport? {
        func texts(_ key: String) -> [String: String]? {
            guard let values = entry[key] as? [String: Any], !values.isEmpty else { return nil }
            return values.mapValues { $0 as? String ?? "\($0)" }
        }
        if let command = entry["command"] as? String, !command.isEmpty {
            let args = (entry["args"] as? [Any] ?? []).map { $0 as? String ?? "\($0)" }
            // Some give the whole line as the command.
            let words = args.isEmpty && entry["args"] == nil ? MCPCommandLine.split(command) : [command]
            return .stdio(command: words.first ?? command, args: Array(words.dropFirst()) + args, env: texts("env"))
        }
        if let address = (entry["url"] ?? entry["serverUrl"]) as? String, let url = MCPRemoteText.url(address) {
            return .http(url: url.absoluteString, headers: texts("headers"))
        }
        return nil
    }
}

// MARK: - Remote server text

/// The URL and "Header: value" text in the remote MCP server editors.
nonisolated enum MCPRemoteText {
    /// An http(s) URL with a host, or nil.
    static func url(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    /// One `Name: value` per line; blank lines and `#` comments are skipped.
    static func parseHeaders(_ raw: String) -> [String: String] {
        var result: [String: String] = [:]
        for rawLine in raw.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#"), let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { continue }
            result[name] = value
        }
        return result
    }

    static func formatHeaders(_ headers: [String: String]?) -> String {
        (headers ?? [:]).map { "\($0.key): \($0.value)" }.sorted().joined(separator: "\n")
    }
}

// MARK: - Secrets

/// A server's environment variable and header values: API keys and bearer
/// tokens, as often as not. They're kept in the Keychain; the saved server
/// list holds only their names.
nonisolated struct MCPSecrets: Codable, Equatable, Sendable {
    var env: [String: String] = [:]
    var headers: [String: String] = [:]

    var isEmpty: Bool {
        env.values.allSatisfy(\.isEmpty) && headers.values.allSatisfy(\.isEmpty)
    }
}

nonisolated extension MCPServerConfig {
    /// The config with every environment and header value blanked, and the
    /// values taken out.
    func splittingSecrets() -> (config: MCPServerConfig, secrets: MCPSecrets) {
        var stripped = self
        var secrets = MCPSecrets()
        switch transport {
        case .stdio(let command, let args, let env):
            secrets.env = env ?? [:]
            stripped.transport = .stdio(command: command, args: args, env: env?.mapValues { _ in "" })
        case .http(let url, let headers):
            secrets.headers = headers ?? [:]
            stripped.transport = .http(url: url, headers: headers?.mapValues { _ in "" })
        }
        return (stripped, secrets)
    }

    /// The config with its blank values filled from `secrets`. A value
    /// already there wins: it's either from before secrets moved to the
    /// Keychain, or newer than the Keychain's copy.
    func fillingSecrets(_ secrets: MCPSecrets?) -> MCPServerConfig {
        guard let secrets else { return self }
        func fill(_ values: [String: String]?, from stored: [String: String]) -> [String: String]? {
            guard var filled = values else { return nil }
            for (key, value) in filled where value.isEmpty {
                filled[key] = stored[key] ?? ""
            }
            return filled
        }
        var filled = self
        switch transport {
        case .stdio(let command, let args, let env):
            filled.transport = .stdio(command: command, args: args, env: fill(env, from: secrets.env))
        case .http(let url, let headers):
            filled.transport = .http(url: url, headers: fill(headers, from: secrets.headers))
        }
        return filled
    }

    /// Whether an environment or header value is waiting to be filled in,
    /// including a header that's only the word before its token.
    var hasBlankSecrets: Bool {
        let secrets = splittingSecrets().secrets
        let values: [String] = Array(secrets.env.values) + Array(secrets.headers.values)
        return values.contains { raw in
            let value = raw.trimmingCharacters(in: .whitespaces)
            return value.isEmpty || value == "Bearer"
        }
    }

    /// Whether any environment or header value is filled in.
    var hasSecretValues: Bool { !splittingSecrets().secrets.isEmpty }
}

/// Every server's secrets as one Keychain item, so removing or renaming a
/// server leaves nothing behind.
nonisolated enum MCPSecretStore {
    private static let service = AppFolder.keychain("com.localmind.app.mcp-secrets")
    private static let account = "servers"

    enum Loaded {
        case found([String: MCPSecrets])
        case none
        /// The Keychain couldn't be read; what it holds is left alone.
        case unreadable
    }

    static func load() -> Loaded {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return .none }
        guard status == errSecSuccess, let data = item as? Data,
              let secrets = try? JSONDecoder().decode([String: MCPSecrets].self, from: data)
        else { return .unreadable }
        return .found(secrets)
    }

    /// Replaces what's stored. False when the Keychain refused.
    @discardableResult
    static func save(_ secrets: [String: MCPSecrets]) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        if secrets.isEmpty {
            let status = SecItemDelete(query as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
        guard let data = try? JSONEncoder().encode(secrets) else { return false }
        let update = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return true }
        guard update == errSecItemNotFound else { return false }
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
}

/// The type a JSON Schema gives a value.
nonisolated enum JSONSchemaType {
    /// `"type"` is a name, or a list such as `["string", "null"]` for a value
    /// that may be left empty; the first that isn't null counts.
    static func name(in definition: [String: Any]) -> String? {
        if let name = definition["type"] as? String { return name }
        let names = (definition["type"] as? [Any])?.compactMap { $0 as? String }
        return names?.first { $0 != "null" }
    }

    /// The definition with its one real choice taken in: `"anyOf": [{"type":
    /// "integer"}, {"type": "null"}]` is how Python servers write a number
    /// that may be left out, and `allOf` with one entry how older ones refer
    /// to a type. Neither has a "type", so each was asked for as text.
    /// A definition with several real choices comes back as it was.
    static func unwrapped(_ definition: [String: Any]) -> [String: Any] {
        guard definition["type"] == nil, definition["enum"] == nil else { return definition }
        for key in ["anyOf", "oneOf", "allOf"] {
            guard let choices = definition[key] as? [[String: Any]] else { continue }
            let real = choices.filter { $0["type"] as? String != "null" }
            guard real.count == 1 else { continue }
            var own = definition
            own[key] = nil
            return unwrapped(real[0]).merging(own) { _, own in own }
        }
        return definition
    }
}
