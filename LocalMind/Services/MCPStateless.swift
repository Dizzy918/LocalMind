//
//  MCPStateless.swift
//  LocalMind
//
//  The parts of MCP 2026-07-28 that differ from the versions before it: no
//  `initialize` handshake and no session. Each request says which version it
//  speaks, and over HTTP repeats some of its body in headers, which a server
//  must check. MCPClient turns to this when a server refuses `initialize`.
//

import Foundation

nonisolated enum MCPStateless {
    static let version = "2026-07-28"

    /// The server doesn't speak the version asked for; its answer lists those
    /// it does.
    static let unsupportedVersionCode = -32022

    /// What every request carries in its `_meta`.
    static func meta(clientVersion: String, answersQuestions: Bool = false) -> [String: Any] {
        [
            "io.modelcontextprotocol/protocolVersion": version,
            "io.modelcontextprotocol/clientInfo": ["name": "LocalMind", "version": clientVersion],
            "io.modelcontextprotocol/clientCapabilities": capabilities(answersQuestions: answersQuestions)
        ]
    }

    /// What LocalMind offers a server, in every version of the protocol.
    static func capabilities(answersQuestions: Bool) -> [String: Any] {
        answersQuestions ? ["elicitation": ["form": [String: Any](), "url": [String: Any]()]] : [:]
    }

    /// A tool's argument that is also sent as a header.
    struct HeaderParameter: Equatable, Sendable {
        /// Where the argument is: `["target", "region"]` for one inside another.
        let path: [String]
        /// The header's name after "Mcp-Param-".
        let header: String
        /// "string", "integer" or "boolean".
        let type: String
    }

    /// The arguments of a tool to send as headers, from the `x-mcp-header`
    /// marks in its schema. nil when a mark breaks the rules: the tool must
    /// then not be offered.
    static func headerParameters(inSchema schema: Any) -> [HeaderParameter]? {
        var found: [HeaderParameter] = []
        guard collect(schema, path: [], reachable: true, into: &found) else { return nil }
        guard Set(found.map { $0.header.lowercased() }).count == found.count else { return nil }
        return found.sorted { $0.header < $1.header }
    }

    /// Keywords whose value is data rather than more schema.
    private static let dataKeywords: Set<String> = ["const", "default", "enum", "examples", "x-mcp-header"]

    private static func collect(_ node: Any, path: [String], reachable: Bool, into found: inout [HeaderParameter]) -> Bool {
        if let list = node as? [Any] {
            return list.allSatisfy { collect($0, path: path, reachable: false, into: &found) }
        }
        guard let schema = node as? [String: Any] else { return true }
        if let mark = schema["x-mcp-header"] {
            guard reachable, !path.isEmpty, let header = mark as? String, isToken(header),
                  let type = schema["type"] as? String, ["string", "integer", "boolean"].contains(type) else { return false }
            found.append(HeaderParameter(path: path, header: header, type: type))
        }
        for (keyword, value) in schema where !dataKeywords.contains(keyword) {
            if keyword == "properties", let properties = value as? [String: Any] {
                for (name, property) in properties {
                    guard collect(property, path: path + [name], reachable: reachable, into: &found) else { return false }
                }
            } else if !collect(value, path: path, reachable: false, into: &found) {
                return false
            }
        }
        return true
    }

    /// Whether `text` may be part of a header's name (RFC 9110's token).
    private static func isToken(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.allSatisfy { byte in
            switch byte {
            case UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
                 UInt8(ascii: "a")...UInt8(ascii: "z"):
                return true
            default:
                return "!#$%&'*+-.^_`|~".utf8.contains(byte)
            }
        }
    }

    /// The headers a request over HTTP repeats its body in.
    static func headers(method: String, name: String?, parameters: [HeaderParameter] = [],
                        arguments: [String: Any] = [:]) -> [String: String] {
        var headers = ["MCP-Protocol-Version": version, "Mcp-Method": method]
        if let name { headers["Mcp-Name"] = headerValue(name) }
        for parameter in parameters {
            var value: Any? = arguments
            for step in parameter.path { value = (value as? [String: Any])?[step] }
            if let text = text(of: value, type: parameter.type) {
                headers["Mcp-Param-\(parameter.header)"] = headerValue(text)
            }
        }
        return headers
    }

    /// An argument as a header writes it; nil when it wasn't given.
    private static func text(of value: Any?, type: String) -> String? {
        guard let value, !(value is NSNull) else { return nil }
        switch type {
        case "boolean":
            return (value as? Bool).map { $0 ? "true" : "false" }
        case "integer":
            if let number = value as? Int { return String(number) }
            return (value as? Double).flatMap { Int(exactly: $0) }.map(String.init)
        default:
            return value as? String
        }
    }

    /// `text` as a header's value: itself when it's plain ASCII, or in the
    /// spec's Base64 wrapping.
    static func headerValue(_ text: String) -> String {
        let isPlain = text.utf8.allSatisfy { (0x20...0x7E).contains($0) || $0 == 0x09 }
            && text.first != " " && text.first != "\t" && text.last != " " && text.last != "\t"
            && !(text.hasPrefix("=?base64?") && text.hasSuffix("?="))
        return isPlain ? text : "=?base64?\(Data(text.utf8).base64EncodedString())?="
    }

    /// What a server that asks something back wanted to know, for the error
    /// its tool call ends with when LocalMind has no way to answer it.
    static func unansweredQuestion(in result: Any) -> String? {
        guard let result = result as? [String: Any], result["resultType"] as? String == "input_required" else { return nil }
        let requests = (result["inputRequests"] as? [String: Any])?.values.compactMap { $0 as? [String: Any] } ?? []
        let messages = requests.compactMap { ($0["params"] as? [String: Any])?["message"] as? String }.sorted()
        return "The tool needs more information, which LocalMind can't give it"
            + (messages.isEmpty ? "." : ": \(messages.joined(separator: " "))")
    }
}

/// What a server says about itself in answer to `server/discover`.
nonisolated struct MCPDiscoverResponse: Decodable, Sendable {
    let supportedVersions: [String]
    let capabilities: MCPServerCapabilities?
    let serverInfo: MCPImplementation?

    private enum CodingKeys: String, CodingKey { case supportedVersions, capabilities, meta = "_meta" }
    private struct Meta: Decodable {
        let serverInfo: MCPImplementation?
        enum CodingKeys: String, CodingKey { case serverInfo = "io.modelcontextprotocol/serverInfo" }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        supportedVersions = try container.decode([String].self, forKey: .supportedVersions)
        capabilities = try? container.decodeIfPresent(MCPServerCapabilities.self, forKey: .capabilities)
        serverInfo = (try? container.decodeIfPresent(Meta.self, forKey: .meta))?.serverInfo
    }
}
