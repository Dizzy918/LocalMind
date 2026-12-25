//
//  MCPOAuth.swift
//  LocalMind
//
//  OAuth 2.1 for remote (HTTP) MCP servers.
//
//  The HTTP transport could only send static headers the user typed in by
//  hand, which works for a personal API key and not at all for the hosted
//  servers the ecosystem is moving to. Those speak the MCP authorization
//  spec: discover the authorization server, register a client dynamically,
//  run an authorization-code flow with PKCE, then send a bearer token and
//  refresh it when it expires.
//
//  The redirect comes back through the app's existing localmind:// URL scheme,
//  so there's no local HTTP server listening on a port for the callback.
//
//  Tokens live in the Keychain, never in UserDefaults or the config JSON —
//  those are readable by anything running as the user, and a leaked MCP token
//  can reach whatever the server is connected to.
//
//  The pure parts (PKCE derivation, metadata parsing, URL building) are
//  separated out so the protocol details are testable without a live server.
//

import CryptoKit
import Foundation
import Observation
#if os(macOS)
import AppKit
#endif

// MARK: - PKCE

/// Proof Key for Code Exchange (RFC 7636). Required by OAuth 2.1 — it stops an
/// intercepted authorization code from being redeemed by anyone but us, which
/// matters here because the redirect travels through a URL scheme any app on
/// the machine could in principle claim.
nonisolated struct PKCEPair: Sendable, Equatable {
    let verifier: String
    let challenge: String
    let method = "S256"

    init(verifier: String? = nil) {
        let raw = verifier ?? Self.randomVerifier()
        self.verifier = raw
        self.challenge = Self.challenge(for: raw)
    }

    /// 43–128 characters from the unreserved set, per the RFC.
    static func randomVerifier(byteCount: Int = 32) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        _ = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        return base64URL(Data(bytes))
    }

    static func challenge(for verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return base64URL(Data(digest))
    }

    /// base64url without padding — plain base64 would break in a query string.
    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

// MARK: - Server metadata

/// The subset of RFC 8414 authorization-server metadata we need.
nonisolated struct MCPOAuthMetadata: Sendable, Equatable {
    let authorizationEndpoint: URL
    let tokenEndpoint: URL
    let registrationEndpoint: URL?
    var scopesSupported: [String]
    /// The sign-in service's name for itself, as it writes it.
    let issuer: String?
    /// Whether it says it always signs its redirects with that name.
    let namesIssuerInRedirect: Bool
    /// The ways it lets an app prove itself when trading in a code. Empty
    /// when it doesn't say.
    let tokenAuthMethods: [String]
    /// The name the MCP server gives itself in its own document, sent as it's
    /// written there. nil when there's no such document.
    var resource: String?
    /// Where that document was, when the server had to point to it.
    var resourceMetadata: URL?
    /// Nothing was published: these are the addresses MCP 2025-03-26 has
    /// apps try then.
    private(set) var isAssumed = false

    /// Tells the registrations of different sign-in services apart.
    var registrationKey: String { issuer ?? tokenEndpoint.absoluteString }

    init?(json: [String: Any]) {
        guard let authorization = Self.webAddress(json["authorization_endpoint"]),
              let token = Self.webAddress(json["token_endpoint"]) else {
            return nil
        }
        self.authorizationEndpoint = authorization
        self.tokenEndpoint = token
        self.registrationEndpoint = Self.webAddress(json["registration_endpoint"])
        self.scopesSupported = (json["scopes_supported"] as? [String]) ?? []
        self.issuer = json["issuer"] as? String
        self.namesIssuerInRedirect = json["authorization_response_iss_parameter_supported"] as? Bool ?? false
        self.tokenAuthMethods = (json["token_endpoint_auth_methods_supported"] as? [String]) ?? []
    }

    /// Where a server that publishes nothing about signing in would take one.
    static func assumed(for server: URL) -> MCPOAuthMetadata? {
        guard var components = URLComponents(url: server, resolvingAgainstBaseURL: false) else { return nil }
        components.query = nil
        components.fragment = nil
        func address(_ path: String) -> String {
            components.path = path
            return components.url?.absoluteString ?? ""
        }
        var metadata = MCPOAuthMetadata(json: [
            "authorization_endpoint": address("/authorize"), "token_endpoint": address("/token"),
            "registration_endpoint": address("/register")
        ])
        metadata?.isAssumed = true
        return metadata
    }

    /// Whether a document found for `asked` is about that service. One that
    /// names another could pass codes and app secrets on to it. A service
    /// that leaves its name out is taken at its word, and Microsoft's writes
    /// a placeholder where an account's own directory goes.
    func isAbout(_ asked: String) -> Bool {
        func trimmed(_ text: String) -> String { text.hasSuffix("/") ? String(text.dropLast()) : text }
        guard let issuer else { return true }
        if trimmed(issuer) == trimmed(asked) { return true }
        guard let place = issuer.range(of: "{tenantid}") else { return false }
        let start = issuer[..<place.lowerBound], end = trimmed(String(issuer[place.upperBound...]))
        let whole = trimmed(asked)
        guard whole.hasPrefix(start), whole.hasSuffix(end), whole.count > start.count + end.count else { return false }
        return !whole.dropFirst(start.count).dropLast(end.count).contains("/")
    }

    /// An endpoint, only if it's a web address. Signing in opens the
    /// authorization endpoint, and a server could name a file or another
    /// app's link there, which macOS would have opened just the same.
    static func webAddress(_ value: Any?) -> URL? {
        guard let url = (value as? String).flatMap(URL.init(string:)),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              url.host?.isEmpty == false else { return nil }
        return url
    }

    /// Well-known metadata locations to try, in order. One that includes the
    /// server's path comes first: a host with several sign-in services
    /// (tenants, realms) answers for a different one at its root. OpenID
    /// services with a path, such as Microsoft Entra and Keycloak, publish
    /// theirs after it and nowhere else.
    static func discoveryURLs(for server: URL) -> [URL] {
        guard var components = URLComponents(url: server, resolvingAgainstBaseURL: false) else { return [] }
        var base = components.path
        while base.hasSuffix("/") { base.removeLast() }
        components.query = nil
        components.fragment = nil
        let oauth = "/.well-known/oauth-authorization-server"
        let openID = "/.well-known/openid-configuration"
        let paths = base.isEmpty ? [oauth, openID] : [oauth + base, openID + base, base + openID, oauth, openID]
        return paths.compactMap { path in
            components.path = path
            return components.url
        }
    }
}

/// RFC 9728 protected-resource metadata: what the MCP spec has servers
/// publish first. It names the authorization server, which for hosted MCP
/// servers is often on another host entirely (an identity provider), so
/// looking only on the MCP server's own host never finds it.
nonisolated enum MCPProtectedResource {
    /// Path-scoped location first, as the spec prefers, then the root.
    static func metadataURLs(for server: URL) -> [URL] {
        guard var components = URLComponents(url: server, resolvingAgainstBaseURL: false) else { return [] }
        let path = components.path
        components.query = nil
        components.fragment = nil
        var candidates: [URL] = []
        if !path.isEmpty, path != "/" {
            components.path = "/.well-known/oauth-protected-resource" + path
            if let url = components.url { candidates.append(url) }
        }
        components.path = "/.well-known/oauth-protected-resource"
        if let url = components.url { candidates.append(url) }
        return candidates
    }

    /// The authorization servers a protected-resource document lists.
    static func authorizationServers(in json: [String: Any]) -> [URL] {
        ((json["authorization_servers"] as? [String]) ?? []).compactMap(URL.init(string:))
    }

    /// The permissions the document says this server uses.
    static func scopes(in json: [String: Any]) -> [String] {
        (json["scopes_supported"] as? [String]) ?? []
    }

    /// Whether a document's `resource` covers `server`: the same host, and the
    /// server's path or one above it. Another's would get tokens meant for it.
    static func covers(_ resource: String, server: URL) -> Bool {
        guard let named = URL(string: resource),
              named.scheme?.lowercased() == server.scheme?.lowercased(),
              named.host?.lowercased() == server.host?.lowercased(),
              port(of: named) == port(of: server) else { return false }
        func folder(_ path: String) -> String { path.hasSuffix("/") ? path : path + "/" }
        return folder(server.path).hasPrefix(folder(named.path))
    }

    private static func port(of url: URL) -> Int? {
        url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80)
    }

    /// The `resource` value (RFC 8707) the spec requires on authorization and
    /// token requests: the server URL without query or fragment, with the
    /// scheme and host lowercased.
    static func canonicalResource(for server: URL) -> String {
        guard var components = URLComponents(url: server, resolvingAgainstBaseURL: false) else {
            return server.absoluteString
        }
        components.scheme = components.scheme?.lowercased()
        components.host = components.host?.lowercased()
        components.query = nil
        components.fragment = nil
        if components.path == "/" { components.path = "" }
        return components.url?.absoluteString ?? server.absoluteString
    }
}

/// What a server says it wants when it turns a request down for lack of a
/// sign-in (the `WWW-Authenticate` header).
nonisolated struct MCPSignInChallenge: Sendable, Equatable {
    /// The server's own document about signing in, where it isn't in the
    /// usual place.
    var resourceMetadata: URL?
    /// The permissions this request needs.
    var scopes: [String] = []
    /// Signed in already, but without permission for this.
    var needsMoreAccess = false

    /// nil when signing in wouldn't help.
    init?(status: Int, header: String?) {
        let header = header ?? ""
        var values: [String: String] = [:]
        for match in header.matches(of: #/([A-Za-z_]+)\s*=\s*(?:"([^"]*)"|([^\s,"]+))/#) {
            let name = match.1.lowercased()
            if values[name] == nil { values[name] = String(match.2 ?? match.3 ?? "") }
        }
        needsMoreAccess = status == 403 && values["error"] == "insufficient_scope"
        guard status == 401 || needsMoreAccess else { return nil }
        resourceMetadata = MCPOAuthMetadata.webAddress(values["resource_metadata"])
        scopes = (values["scope"] ?? "").split(separator: " ").map(String.init)
    }
}

/// LocalMind's registration with a sign-in service.
nonisolated struct MCPOAuthClient: Sendable, Equatable {
    var id: String
    var secret: String?
    /// How the service said to send the secret, if it did.
    var authMethod: String?
    /// The service it's with (`registrationKey`); nil for one saved before
    /// this was kept.
    var service: String?
    /// Typed in by the person, as services that don't register apps on their
    /// own need.
    var isTyped = false

    /// Whether the secret goes in a header, rather than among the fields.
    func usesHeader(with metadata: MCPOAuthMetadata) -> Bool {
        guard secret != nil else { return false }
        switch authMethod {
        case "client_secret_basic": return true
        case "client_secret_post": return false
        default:
            return metadata.tokenAuthMethods.isEmpty || metadata.tokenAuthMethods.contains("client_secret_basic")
        }
    }

    /// The header with both, each form-encoded first (RFC 6749 §2.3.1).
    var authorizationHeader: String {
        let pair = [id, secret ?? ""].map(MCPOAuthRequests.formEncoded).joined(separator: ":")
        return "Basic \(Data(pair.utf8).base64EncodedString())"
    }
}

/// A token set as returned by the token endpoint.
nonisolated struct MCPOAuthToken: Codable, Sendable, Equatable {
    var accessToken: String
    var refreshToken: String?
    var expiresAt: Date?
    var tokenType: String
    /// The permissions asked for with it, to ask for again along with more.
    var scopes: [String]?
    /// Where the server's document about signing in was, when it had to say:
    /// renewing after a relaunch needs it again.
    var resourceMetadata: URL?

    /// Treated as expired slightly early so a request isn't sent with a token
    /// that dies in flight.
    func isExpired(now: Date = Date(), leeway: TimeInterval = 60) -> Bool {
        guard let expiresAt else { return false }
        return now.addingTimeInterval(leeway) >= expiresAt
    }

    /// Whether to get a new one before sending it: it's about to expire, or
    /// it's the one the server has just `refused`.
    func needsRefresh(refused: String?) -> Bool {
        isExpired() || accessToken == refused
    }

    /// Many authorization servers call the type "bearer", and many MCP
    /// servers accept only "Bearer" in the header.
    var authorizationHeader: String {
        let isBearer = tokenType.isEmpty || tokenType.caseInsensitiveCompare("Bearer") == .orderedSame
        return "\(isBearer ? "Bearer" : tokenType) \(accessToken)"
    }

    init(accessToken: String, refreshToken: String? = nil, expiresAt: Date? = nil, tokenType: String = "Bearer") {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.tokenType = tokenType
    }

    init?(json: [String: Any], now: Date = Date()) {
        guard let access = json["access_token"] as? String else { return nil }
        self.accessToken = access
        self.refreshToken = json["refresh_token"] as? String
        self.tokenType = (json["token_type"] as? String) ?? "Bearer"
        if let lifetime = json["expires_in"] as? Double {
            self.expiresAt = now.addingTimeInterval(lifetime)
        } else if let lifetime = json["expires_in"] as? Int {
            self.expiresAt = now.addingTimeInterval(Double(lifetime))
        } else if let lifetime = (json["expires_in"] as? String).flatMap(Double.init) {
            // Some servers send the number as text; the token then never
            // looked expired, and wasn't refreshed when it was.
            self.expiresAt = now.addingTimeInterval(lifetime)
        } else {
            self.expiresAt = nil
        }
    }
}

// MARK: - Request building

nonisolated enum MCPOAuthRequests {
    static let redirectURI = "localmind://oauth-callback"

    /// The URL the user is sent to in their browser to approve access.
    static func authorizationURL(
        metadata: MCPOAuthMetadata,
        clientID: String,
        pkce: PKCEPair,
        state: String,
        scopes: [String],
        resource: String? = nil
    ) -> URL? {
        guard var components = URLComponents(url: metadata.authorizationEndpoint, resolvingAgainstBaseURL: false) else {
            return nil
        }
        var items = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "code_challenge", value: pkce.challenge),
            URLQueryItem(name: "code_challenge_method", value: pkce.method),
            URLQueryItem(name: "state", value: state)
        ]
        if let resource { items.append(URLQueryItem(name: "resource", value: resource)) }
        let requested = scopes.isEmpty ? metadata.scopesSupported : scopes
        if !requested.isEmpty {
            items.append(URLQueryItem(name: "scope", value: requested.joined(separator: " ")))
        }
        components.queryItems = (components.queryItems ?? []) + items
        return components.url
    }

    /// Form body for exchanging an authorization code for tokens.
    /// Without the client's ID when a header names it.
    static func tokenExchangeBody(code: String, clientID: String?, clientSecret: String?, verifier: String, resource: String? = nil) -> String {
        var fields = [
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": redirectURI,
            "code_verifier": verifier
        ]
        if let clientID { fields["client_id"] = clientID }
        if let clientSecret { fields["client_secret"] = clientSecret }
        if let resource { fields["resource"] = resource }
        return formEncoded(fields)
    }

    static func refreshBody(refreshToken: String, clientID: String?, clientSecret: String?, resource: String? = nil) -> String {
        var fields = [
            "grant_type": "refresh_token",
            "refresh_token": refreshToken
        ]
        if let clientID { fields["client_id"] = clientID }
        if let clientSecret { fields["client_secret"] = clientSecret }
        if let resource { fields["resource"] = resource }
        return formEncoded(fields)
    }

    /// `application/x-www-form-urlencoded`, with the character set that
    /// actually escapes `+` and `&` — `.urlQueryAllowed` leaves both intact,
    /// which silently corrupts tokens containing them.
    static func formEncoded(_ fields: [String: String]) -> String {
        fields
            .sorted { $0.key < $1.key }
            .map { "\(formEncoded($0.key))=\(formEncoded($0.value))" }
            .joined(separator: "&")
    }

    static func formEncoded(_ text: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }

    /// Pulls `code` and `state` out of the localmind://oauth-callback redirect.
    static func parseCallback(_ url: URL) -> (code: String, state: String)? {
        guard url.scheme?.lowercased() == "localmind",
              url.host?.lowercased() == "oauth-callback",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let code = items.first(where: { $0.name == "code" })?.value,
              let state = items.first(where: { $0.name == "state" })?.value else {
            return nil
        }
        return (code, state)
    }

    /// Whether a redirect comes from the sign-in service that was asked, by
    /// the `iss` it carries (RFC 9207). Without looking, one service could
    /// pass on a code from another and be handed it. Compared as written: the
    /// spec rules out tidying either one first.
    static func isFrom(_ metadata: MCPOAuthMetadata, redirect url: URL) -> Bool {
        let named = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name == "iss" }?.value
        guard let named else { return !metadata.namesIssuerInRedirect }
        return metadata.issuer.map { $0 == named } ?? true
    }

    /// The error an authorization server redirects back with instead of a
    /// code — the user pressed Deny, say (RFC 6749 §4.1.2.1).
    static func parseCallbackError(_ url: URL) -> (error: String, description: String?, state: String?)? {
        guard url.scheme?.lowercased() == "localmind",
              url.host?.lowercased() == "oauth-callback",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let error = items.first(where: { $0.name == "error" })?.value else {
            return nil
        }
        // Form-encoded, so its spaces may come as plus signs.
        let description = items.first(where: { $0.name == "error_description" })?.value?
            .replacingOccurrences(of: "+", with: " ")
        return (error,
                description,
                items.first(where: { $0.name == "state" })?.value)
    }

    /// What to tell the user about a callback error.
    static func callbackErrorMessage(error: String, description: String?) -> String {
        if let description, !description.isEmpty { return description }
        switch error {
        case "access_denied": return "Access was denied in the browser."
        case "invalid_scope": return "The server doesn't offer the access LocalMind asked for."
        default: return "The server refused the sign-in (\(error))."
        }
    }
}

// MARK: - Keychain

/// Minimal Keychain wrapper for OAuth tokens, keyed by server name.
nonisolated enum MCPTokenStore {
    private static let service = AppFolder.keychain("com.localmind.app.mcp-oauth")

    static func save(_ token: MCPOAuthToken, for server: String) {
        guard let data = try? JSONEncoder().encode(token) else { return }
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: server
        ]
        SecItemDelete(query as CFDictionary)
        query[kSecValueData as String] = data
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(query as CFDictionary, nil)
    }

    static func load(for server: String) -> MCPOAuthToken? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: server,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(MCPOAuthToken.self, from: data)
    }

    /// An app's secret at a sign-in service is kept beside its tokens. The
    /// name can't be another server's: those have no line breaks.
    static func saveClientSecret(_ secret: String?, for server: String) {
        let account = server + "\nclient"
        guard let secret else { return delete(for: account) }
        save(MCPOAuthToken(accessToken: secret), for: account)
    }

    static func clientSecret(for server: String) -> String? {
        load(for: server + "\nclient")?.accessToken
    }

    static func delete(for server: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: server
        ]
        SecItemDelete(query as CFDictionary)
    }
}

// MARK: - Flow

enum MCPOAuthError: Error, LocalizedError {
    case discoveryFailed
    case registrationFailed(String)
    case authorizationFailed(String)
    case tokenExchangeFailed(String)
    /// The sign-in service at this host has apps registered by hand.
    case clientNeeded(host: String)
    case wrongServer(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .discoveryFailed:
            return "This server didn't advertise an OAuth configuration. It may not need sign-in, or may not support it."
        case .registrationFailed(let detail):
            return "Couldn't register with the authorization server: \(detail)"
        case .authorizationFailed(let detail):
            return "Authorization failed: \(detail)"
        case .tokenExchangeFailed(let detail):
            return "Couldn't complete sign-in: \(detail)"
        case .clientNeeded(let host):
            return "\(host) doesn't register apps on its own. Sign in with a client ID you made there."
        case .wrongServer(let detail):
            return "LocalMind didn't sign in, because \(detail). The address may be wrong, or the server set up wrongly."
        case .cancelled:
            return "Sign-in was cancelled."
        }
    }
}

/// Runs one piece of work per key at a time: callers that arrive while it's
/// under way wait for that result instead of starting it again.
///
/// Its members are the main actor's, but not the class itself: Swift 6.3
/// crashes optimising the end of a generic class that is.
nonisolated final class SharedWork<Value: Sendable> {
    @MainActor private var running: [String: Task<Value, Never>] = [:]

    @MainActor
    func run(_ key: String, _ work: @escaping @MainActor () async -> Value) async -> Value {
        if let task = running[key] { return await task.value }
        let task = Task { await work() }
        running[key] = task
        let value = await task.value
        running[key] = nil
        return value
    }
}

/// Drives the browser-based authorization flow and keeps tokens fresh.
@MainActor
@Observable
final class MCPOAuthService {
    static let shared = MCPOAuthService()

    /// In-flight authorization, waiting on the browser redirect.
    private struct PendingAuthorization {
        let serverName: String
        let metadata: MCPOAuthMetadata
        let client: MCPOAuthClient
        let pkce: PKCEPair
        let state: String
        let resource: String
        let continuation: CheckedContinuation<MCPOAuthToken, Error>
    }

    /// How long to wait for the browser to come back before giving up. Closing
    /// the browser tab sends nothing back, so without a limit the sign-in
    /// would wait forever.
    static let callbackTimeout: TimeInterval = 300

    @ObservationIgnored private var pending: PendingAuthorization?

    /// The servers that turned a request down until someone signs in, or
    /// signs in with more access, and what each wants.
    private(set) var challenges: [String: MCPSignInChallenge] = [:]

    func note(_ challenge: MCPSignInChallenge, from serverName: String) {
        if challenges[serverName] != challenge { challenges[serverName] = challenge }
    }

    private let session = URLSession(configuration: .ephemeral)
    /// Shows the sign-in page; tests answer it themselves.
    private let openPage: @MainActor (URL) -> Void

    init(openPage: @escaping @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }) {
        self.openPage = openPage
    }

    /// A valid access token for the server, refreshing when it's about to
    /// expire. nil when the user has never signed in to this server.
    ///
    /// The metadata and client caches are in memory only, so after a relaunch
    /// they're empty while the Keychain still holds a token. Passing the
    /// server URL lets an expired token be refreshed by rediscovering the
    /// metadata and reading the registered client back from defaults —
    /// otherwise the stale token is sent and the server rejects every call
    /// until the user signs in again.
    ///
    /// `refused` is an access token the server turned down, though it didn't
    /// look expired: it was revoked, or came without a lifetime.
    func validToken(for serverName: String, serverURL: URL? = nil, refused: String? = nil) async -> MCPOAuthToken? {
        guard let stored = MCPTokenStore.load(for: serverName) else { return nil }
        guard stored.needsRefresh(refused: refused), let refresh = stored.refreshToken else { return stored }

        let refreshed = await refreshes.run(serverName) {
            await self.refresh(with: refresh, for: serverName, serverURL: serverURL)
        }
        // What's saved now: nothing if the user signed out meanwhile.
        return refreshed ?? MCPTokenStore.load(for: serverName)
    }

    /// Refreshes under way, by server. Calls sent together all found the token
    /// expired and each refreshed it. Many servers accept a refresh token
    /// once, and take a second use for theft and sign the user out.
    @ObservationIgnored private let refreshes = SharedWork<MCPOAuthToken?>()

    /// Trades the refresh token in for a new access token; nil if that failed
    /// or the sign-in it belongs to is gone.
    private func refresh(with refresh: String, for serverName: String, serverURL: URL?) async -> MCPOAuthToken? {
        // Signed out, removed or pointed at another address while this waited:
        // saving would sign it back in, with a token meant for the old server.
        func isStillCurrent() -> Bool {
            MCPTokenStore.load(for: serverName)?.refreshToken == refresh
        }

        if cachedMetadata[serverName] == nil, let serverURL,
           let discovered = try? await discoverMetadata(
            for: serverURL, resourceMetadata: MCPTokenStore.load(for: serverName)?.resourceMetadata
           ) {
            guard isStillCurrent() else { return nil }
            cachedMetadata[serverName] = discovered
        }
        if cachedClients[serverName] == nil { cachedClients[serverName] = Self.savedClient(for: serverName) }
        // A server that moved to another sign-in service: neither the token
        // nor the registration is any use there, or any of its business.
        guard let metadata = cachedMetadata[serverName], let client = cachedClients[serverName],
              client.service == nil || client.service == metadata.registrationKey else { return nil }

        let inHeader = client.usesHeader(with: metadata)
        guard let refreshed = try? await exchange(
            body: MCPOAuthRequests.refreshBody(
                refreshToken: refresh,
                clientID: inHeader ? nil : client.id,
                clientSecret: inHeader ? nil : client.secret,
                resource: metadata.resource ?? serverURL.map(MCPProtectedResource.canonicalResource(for:))
            ),
            authorization: inHeader ? client.authorizationHeader : nil,
            at: metadata.tokenEndpoint
        ), isStillCurrent() else {
            return nil
        }
        // Servers often omit the refresh token on refresh; keep the old one so
        // the next expiry can still be handled without a browser round trip.
        var updated = refreshed
        if updated.refreshToken == nil { updated.refreshToken = refresh }
        let old = MCPTokenStore.load(for: serverName)
        updated.scopes = old?.scopes
        updated.resourceMetadata = old?.resourceMetadata
        MCPTokenStore.save(updated, for: serverName)
        return updated
    }

    @ObservationIgnored private var cachedMetadata: [String: MCPOAuthMetadata] = [:]
    @ObservationIgnored private var cachedClients: [String: MCPOAuthClient] = [:]

    /// Runs the full flow: discover, register, open the browser, wait for the
    /// redirect, exchange the code. Returns the stored token.
    ///
    /// `typed` is a client ID (and secret) the person made at the sign-in
    /// service, for one that throws `clientNeeded` without.
    @discardableResult
    func signIn(serverName: String, serverURL: URL, typed: MCPOAuthClient? = nil) async throws -> MCPOAuthToken {
        do {
            let token = try await authorize(serverName: serverName, serverURL: serverURL, typed: typed)
            // A failed attempt that this one replaced may have dropped it,
            // and it's needed to renew the token after a relaunch.
            if let client = cachedClients[serverName] { Self.saveClient(client, for: serverName) }
            challenges[serverName] = nil
            return token
        } catch {
            // A sign-in service that no longer knows this client shows an
            // error page and never comes back, and every new attempt used
            // the same registration. The next one registers afresh. (While
            // there's still a token, it's what renews it.)
            var keepsClient = isSignedIn(serverName: serverName)
            // One typed in is only given up when it didn't work.
            if case MCPOAuthError.cancelled = error, Self.savedClient(for: serverName)?.isTyped == true { keepsClient = true }
            if !keepsClient { Self.dropClient(for: serverName) }
            throw error
        }
    }

    private func authorize(serverName: String, serverURL: URL, typed: MCPOAuthClient?) async throws -> MCPOAuthToken {
        let forgottenBefore = timesForgotten[serverName, default: 0]
        let challenge = challenges[serverName]
        let before = MCPTokenStore.load(for: serverName)
        guard let metadata = try await discoverMetadata(
            for: serverURL, resourceMetadata: challenge?.resourceMetadata ?? before?.resourceMetadata,
            // It asked for a sign-in, so it must take one somewhere.
            assuming: challenge != nil
        ) else {
            throw MCPOAuthError.discoveryFailed
        }
        cachedMetadata[serverName] = metadata

        let client: MCPOAuthClient
        if var typed {
            typed.isTyped = true
            typed.service = metadata.registrationKey
            client = typed
        } else {
            client = try await clientCredentials(for: serverName, metadata: metadata)
        }
        cachedClients[serverName] = client

        // What the server just said it needs, or else all it says it uses.
        // For more access, that and what was given before: a service may
        // hand out only what's asked for this time.
        var scopes = challenge?.scopes ?? []
        if challenge?.needsMoreAccess == true {
            let had = before?.scopes ?? []
            scopes = had + scopes.filter { !had.contains($0) }
        }
        if scopes.isEmpty { scopes = metadata.scopesSupported }

        let pkce = PKCEPair()
        let state = PKCEPair.randomVerifier(byteCount: 16)
        let resource = metadata.resource ?? MCPProtectedResource.canonicalResource(for: serverURL)
        guard let authorizationURL = MCPOAuthRequests.authorizationURL(
            metadata: metadata,
            clientID: client.id,
            pkce: pkce,
            state: state,
            scopes: scopes,
            resource: resource
        ) else {
            throw MCPOAuthError.authorizationFailed("Couldn't build the authorization URL.")
        }

        // Abandon any earlier attempt rather than leaving its caller hanging.
        pending?.continuation.resume(throwing: MCPOAuthError.cancelled)

        var token: MCPOAuthToken = try await withCheckedThrowingContinuation { continuation in
            pending = PendingAuthorization(
                serverName: serverName,
                metadata: metadata,
                client: client,
                pkce: pkce,
                state: state,
                resource: resource,
                continuation: continuation
            )
            openPage(authorizationURL)
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(Self.callbackTimeout * 1_000_000_000))
                self?.cancelSignIn(ifState: state, reason: .authorizationFailed(
                    "The browser didn't come back within \(Int(Self.callbackTimeout / 60)) minutes. Try signing in again."
                ))
            }
        }

        // Removed, or pointed at another address, while the code was being
        // traded in: there's no longer a server this token belongs to.
        guard timesForgotten[serverName, default: 0] == forgottenBefore else { throw MCPOAuthError.cancelled }
        token.scopes = scopes.isEmpty ? nil : scopes
        token.resourceMetadata = metadata.resourceMetadata
        MCPTokenStore.save(token, for: serverName)
        return token
    }

    /// How often each server has been forgotten, for a sign-in to notice
    /// that it happened while it was under way.
    @ObservationIgnored private var timesForgotten: [String: Int] = [:]

    /// Called by the app's URL handler when the browser redirects back.
    /// Returns whether the URL was an OAuth callback we were waiting for.
    @discardableResult
    func handleCallback(_ url: URL) -> Bool {
        // Denied or refused: end the attempt now. Ignoring the redirect left
        // the sign-in waiting until the five-minute timeout, which then
        // blamed the browser for not coming back.
        if let failure = MCPOAuthRequests.parseCallbackError(url) {
            if let awaiting = pending, failure.state == nil || failure.state == awaiting.state {
                pending = nil
                // Its words are only worth showing if they're the service's own.
                guard MCPOAuthRequests.isFrom(awaiting.metadata, redirect: url) else {
                    awaiting.continuation.resume(throwing: MCPOAuthError.authorizationFailed("The redirect didn't match the request."))
                    return true
                }
                awaiting.continuation.resume(throwing: MCPOAuthError.authorizationFailed(
                    MCPOAuthRequests.callbackErrorMessage(error: failure.error, description: failure.description)
                ))
            }
            return true
        }
        guard let (code, state) = MCPOAuthRequests.parseCallback(url),
              let awaiting = pending else { return false }
        // A mismatched state means this redirect isn't the one we started —
        // the CSRF check the flow exists to provide.
        guard state == awaiting.state, MCPOAuthRequests.isFrom(awaiting.metadata, redirect: url) else {
            pending = nil
            awaiting.continuation.resume(throwing: MCPOAuthError.authorizationFailed("The redirect didn't match the request."))
            return true
        }
        pending = nil

        let client = awaiting.client
        let inHeader = client.usesHeader(with: awaiting.metadata)
        Task {
            do {
                let token = try await exchange(
                    body: MCPOAuthRequests.tokenExchangeBody(
                        code: code,
                        clientID: inHeader ? nil : client.id,
                        clientSecret: inHeader ? nil : client.secret,
                        verifier: awaiting.pkce.verifier,
                        resource: awaiting.resource
                    ),
                    authorization: inHeader ? client.authorizationHeader : nil,
                    at: awaiting.metadata.tokenEndpoint
                )
                awaiting.continuation.resume(returning: token)
            } catch {
                awaiting.continuation.resume(throwing: error)
            }
        }
        return true
    }

    /// Abandons the sign-in that's waiting on the browser, if any.
    func cancelSignIn() {
        guard let awaiting = pending else { return }
        pending = nil
        awaiting.continuation.resume(throwing: MCPOAuthError.cancelled)
    }

    /// Ends the pending sign-in only if it's still the one with this state,
    /// so a timeout from an earlier attempt can't cancel a newer one.
    private func cancelSignIn(ifState state: String, reason: MCPOAuthError) {
        guard let awaiting = pending, awaiting.state == state else { return }
        pending = nil
        awaiting.continuation.resume(throwing: reason)
    }

    /// Forgets the token, and the client registration it came with: signing
    /// out and in again is what someone tries when a sign-in stops working,
    /// and that used to bring back the same registration. One typed in by
    /// hand stays, unless `all` is to go.
    func signOut(serverName: String, all: Bool = false) {
        MCPTokenStore.delete(for: serverName)
        if all || Self.savedClient(for: serverName)?.isTyped != true { Self.dropClient(for: serverName) }
        cachedMetadata[serverName] = nil
        cachedClients[serverName] = nil
    }

    /// Signs out, and ends a sign-in under way, for a server that's gone or
    /// now points somewhere else. Its tokens and client id were
    /// issued for the old address; a server added later under the same name
    /// must not be sent them.
    func forget(serverName: String) {
        timesForgotten[serverName, default: 0] += 1
        // A sign-in still open in the browser would save its token here when
        // it came back.
        if pending?.serverName == serverName { cancelSignIn() }
        signOut(serverName: serverName, all: true)
        challenges[serverName] = nil
    }

    func isSignedIn(serverName: String) -> Bool {
        MCPTokenStore.load(for: serverName) != nil
    }

    // MARK: - Steps

    /// Follows the MCP spec's order: the server's protected-resource
    /// document names its authorization server, whose metadata is then read.
    /// Servers that predate that document are tried directly on their own
    /// host, as before; and with `assuming`, one that publishes nothing gets
    /// the addresses the oldest version of the spec gives.
    private func discoverMetadata(
        for serverURL: URL, resourceMetadata: URL?, assuming: Bool = false
    ) async throws -> MCPOAuthMetadata? {
        var candidates = MCPProtectedResource.metadataURLs(for: serverURL)
        if let resourceMetadata { candidates = [resourceMetadata] + candidates.filter { $0 != resourceMetadata } }
        for candidate in candidates {
            guard let json = await fetchJSON(candidate) else { continue }
            let resource = json["resource"] as? String
            if let resource, !MCPProtectedResource.covers(resource, server: serverURL) {
                throw MCPOAuthError.wrongServer("the server's sign-in details are for another address, \(resource)")
            }
            for issuer in MCPProtectedResource.authorizationServers(in: json) {
                guard var metadata = try await authorizationServerMetadata(at: issuer, named: true) else { continue }
                // Ask for what this server needs, not for everything its
                // sign-in service offers, which can cover other apps and be
                // refused outright.
                let scopes = MCPProtectedResource.scopes(in: json)
                if !scopes.isEmpty { metadata.scopesSupported = scopes }
                metadata.resource = resource
                if candidate == resourceMetadata { metadata.resourceMetadata = candidate }
                return metadata
            }
        }
        if let found = try await authorizationServerMetadata(at: serverURL, named: false) { return found }
        return assuming ? MCPOAuthMetadata.assumed(for: serverURL) : nil
    }

    /// `named`: the server gave `issuer` as its sign-in service, so what's
    /// found there has to be about that one.
    private func authorizationServerMetadata(at issuer: URL, named: Bool) async throws -> MCPOAuthMetadata? {
        var other: String?
        for candidate in MCPOAuthMetadata.discoveryURLs(for: issuer) {
            guard let json = await fetchJSON(candidate), let metadata = MCPOAuthMetadata(json: json) else { continue }
            if !named || metadata.isAbout(issuer.absoluteString) { return metadata }
            other = metadata.issuer
        }
        if let other {
            throw MCPOAuthError.wrongServer("its sign-in service, \(issuer.absoluteString), calls itself \(other)")
        }
        return nil
    }

    private func fetchJSON(_ url: URL) async -> [String: Any]? {
        guard let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    /// Reuses a previously registered client, otherwise registers one
    /// dynamically (RFC 7591) so the user never has to create an app
    /// registration by hand.
    private func clientCredentials(for serverName: String, metadata: MCPOAuthMetadata) async throws -> MCPOAuthClient {
        // One made with another service is unknown to this one.
        if let saved = Self.savedClient(for: serverName),
           saved.service == nil || saved.service == metadata.registrationKey {
            return saved
        }

        guard let registrationEndpoint = metadata.registrationEndpoint else {
            throw MCPOAuthError.clientNeeded(host: metadata.authorizationEndpoint.host ?? "This service")
        }

        // An app on someone's Mac can't keep a secret, so none is asked for
        // unless the service insists.
        let methods = metadata.tokenAuthMethods
        let method = methods.isEmpty || methods.contains("none") ? "none"
            : methods.first { ["client_secret_basic", "client_secret_post"].contains($0) } ?? "none"

        var request = URLRequest(url: registrationEndpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "client_name": "LocalMind",
            // Left out, a service takes it for a website, whose redirect
            // has to be an https address, and may turn ours down.
            "application_type": "native",
            "redirect_uris": [MCPOAuthRequests.redirectURI],
            "grant_types": ["authorization_code", "refresh_token"],
            "response_types": ["code"],
            "token_endpoint_auth_method": method
        ])

        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let clientID = json["client_id"] as? String else {
            // Nothing was there after all: it wants an API key, most likely.
            if metadata.isAssumed { throw MCPOAuthError.discoveryFailed }
            throw MCPOAuthError.registrationFailed("The authorization server rejected the registration.")
        }

        let client = MCPOAuthClient(
            id: clientID, secret: json["client_secret"] as? String,
            authMethod: json["token_endpoint_auth_method"] as? String, service: metadata.registrationKey
        )
        Self.saveClient(client, for: serverName)
        return client
    }

    /// The secret goes to the Keychain with the tokens, the rest to defaults.
    private static func saveClient(_ client: MCPOAuthClient, for serverName: String) {
        var record = ["client_id": client.id]
        record["auth_method"] = client.authMethod
        record["service"] = client.service
        if client.isTyped { record["typed"] = "yes" }
        UserDefaults.standard.set(record, forKey: clientDefaultsKey(for: serverName))
        MCPTokenStore.saveClientSecret(client.secret, for: serverName)
    }

    private static func dropClient(for serverName: String) {
        UserDefaults.standard.removeObject(forKey: clientDefaultsKey(for: serverName))
        MCPTokenStore.saveClientSecret(nil, for: serverName)
    }

    private static func clientDefaultsKey(for serverName: String) -> String {
        "mcpOAuthClient.\(serverName)"
    }

    private static func savedClient(for serverName: String) -> MCPOAuthClient? {
        guard let saved = UserDefaults.standard.dictionary(forKey: clientDefaultsKey(for: serverName)),
              let id = saved["client_id"] as? String else { return nil }
        return MCPOAuthClient(
            id: id,
            // Earlier versions kept it in defaults.
            secret: MCPTokenStore.clientSecret(for: serverName) ?? saved["client_secret"] as? String,
            authMethod: saved["auth_method"] as? String, service: saved["service"] as? String,
            isTyped: saved["typed"] != nil
        )
    }

    private func exchange(body: String, authorization: String?, at endpoint: URL) async throws -> MCPOAuthToken {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        // GitHub answers in another format unless asked for this one.
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let authorization { request.setValue(authorization, forHTTPHeaderField: "Authorization") }
        request.httpBody = Data(body.utf8)

        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse else {
            throw MCPOAuthError.tokenExchangeFailed("The token endpoint couldn't be reached.")
        }
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        // Some answer a refusal with a 200.
        if let error = json?["error"] as? String {
            throw MCPOAuthError.tokenExchangeFailed(json?["error_description"] as? String ?? error)
        }
        guard (200...299).contains(http.statusCode) else {
            let detail = String(data: data, encoding: .utf8).map { String($0.prefix(200)) } ?? ""
            throw MCPOAuthError.tokenExchangeFailed(detail.isEmpty ? "HTTP \(http.statusCode)" : detail)
        }
        guard let json, let token = MCPOAuthToken(json: json) else {
            throw MCPOAuthError.tokenExchangeFailed("The token response couldn't be read.")
        }
        return token
    }
}
