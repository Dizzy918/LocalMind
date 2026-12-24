//
//  OAuthFlowTests.swift
//  LocalMindTests
//
//  Signing in to a remote MCP server from start to finish, against a tiny
//  scripted sign-in service on 127.0.0.1. The test plays the browser.
//

import XCTest
@testable import LocalMind

/// What the scripted sign-in service has handed out so far.
private final class ScriptedSignIn: @unchecked Sendable {
    private let lock = NSLock()
    private var clients = 0
    private var tokens = 0

    var registrations: Int {
        lock.lock(); defer { lock.unlock() }
        return clients
    }

    func respond(path: String, headers: String) -> String {
        lock.lock(); defer { lock.unlock() }
        let host = headers.components(separatedBy: "\r\n")
            .first { $0.lowercased().hasPrefix("host:") }
            .map { $0.dropFirst(5).trimmingCharacters(in: .whitespaces) } ?? ""
        switch path {
        case "/.well-known/oauth-protected-resource/mcp":
            return ScriptedHTTPServer.json(#"{"authorization_servers":["http://\#(host)/realm"],"scopes_supported":["notes"]}"#)
        case "/.well-known/oauth-authorization-server/realm":
            return ScriptedHTTPServer.json(#"{"authorization_endpoint":"http://\#(host)/authorize","token_endpoint":"http://\#(host)/token","registration_endpoint":"http://\#(host)/register"}"#)
        case "/.well-known/oauth-protected-resource/elsewhere":
            return ScriptedHTTPServer.json(#"{"resource":"https://other.example.com/mcp","authorization_servers":["http://\#(host)/realm"]}"#)
        case "/.well-known/oauth-protected-resource/byhand":
            return ScriptedHTTPServer.json(#"{"resource":"http://\#(host)/","authorization_servers":["http://\#(host)/closed"]}"#)
        case "/.well-known/oauth-authorization-server/closed":
            return ScriptedHTTPServer.json(#"{"issuer":"http://\#(host)/closed","authorization_endpoint":"http://\#(host)/authorize","token_endpoint":"http://\#(host)/token"}"#)
        case "/register":
            clients += 1
            return ScriptedHTTPServer.json(#"{"client_id":"client-\#(clients)"}"#)
        case "/token":
            tokens += 1
            return ScriptedHTTPServer.json(#"{"access_token":"access-\#(tokens)","refresh_token":"renew-\#(tokens)","token_type":"bearer"}"#)
        default:
            return "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        }
    }
}

@MainActor
final class OAuthFlowTests: XCTestCase {

    private var server: ScriptedHTTPServer!
    private let script = ScriptedSignIn()
    private let mcpName = "OAuth flow \(UUID().uuidString)"
    private var openedPages: [URL] = []

    override func setUpWithError() throws {
        try super.setUpWithError()
        let script = script
        server = try ScriptedHTTPServer(handler: { path, headers, _ in script.respond(path: path, headers: headers) })
        try server.start()
    }

    override func tearDown() {
        MCPOAuthService.shared.forget(serverName: mcpName)
        server?.stop()
        server = nil
        super.tearDown()
    }

    private var serverURL: URL { server.baseURL.appendingPathComponent("mcp") }

    private func query(_ url: URL) -> [String: String] {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
    }

    /// Where the redirect goes, known only once the service is made.
    @MainActor
    private final class Browser {
        weak var service: MCPOAuthService?
    }

    /// A service whose sign-in page redirects straight back with `answer`
    /// and the state it was given.
    private func service(answering answer: String) -> MCPOAuthService {
        let browser = Browser()
        let made = MCPOAuthService(openPage: { [weak self] page in
            self?.openedPages.append(page)
            let state = self?.query(page)["state"] ?? ""
            Task { @MainActor in
                browser.service?.handleCallback(URL(string: "localmind://oauth-callback?\(answer)&state=\(state)")!)
            }
        })
        browser.service = made
        return made
    }

    func testSigningInRegistersAsksForTheServersScopesAndTradesTheCode() async throws {
        let token = try await service(answering: "code=c1").signIn(serverName: mcpName, serverURL: serverURL)
        XCTAssertEqual(token.accessToken, "access-1")
        XCTAssertEqual(token.authorizationHeader, "Bearer access-1")

        let asked = query(try XCTUnwrap(openedPages.first))
        XCTAssertEqual(asked["client_id"], "client-1")
        XCTAssertEqual(asked["scope"], "notes")
        XCTAssertEqual(asked["resource"], serverURL.absoluteString)
        let trade = try XCTUnwrap(server.receivedBodies.last)
        XCTAssertTrue(trade.contains("code=c1"))
        XCTAssertTrue(trade.contains("client_id=client-1"))
        XCTAssertTrue(trade.contains("code_verifier="))
    }

    func testARefusedSignInSaysSoAndTheNextOneRegistersAfresh() async throws {
        do {
            _ = try await service(answering: "error=access_denied").signIn(serverName: mcpName, serverURL: serverURL)
            XCTFail("a refused sign-in returned a token")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Authorization failed: Access was denied in the browser.")
        }
        XCTAssertEqual(script.registrations, 1)

        // The same registration used to come back for good, even once the
        // sign-in service had forgotten it.
        _ = try await service(answering: "code=c2").signIn(serverName: mcpName, serverURL: serverURL)
        XCTAssertEqual(script.registrations, 2)
        XCTAssertEqual(query(try XCTUnwrap(openedPages.last))["client_id"], "client-2")
    }

    func testARefusedTokenIsRenewedByAServiceThatNeverSignedIn() async throws {
        _ = try await service(answering: "code=c1").signIn(serverName: mcpName, serverURL: serverURL)
        try XCTSkipUnless(MCPTokenStore.load(for: mcpName) != nil, "no Keychain here")

        // As after a relaunch: nothing cached, so what to ask and whom is
        // found again.
        let relaunched = MCPOAuthService(openPage: { _ in XCTFail("renewing opened the browser") })
        let renewed = await relaunched.validToken(for: mcpName, serverURL: serverURL, refused: "access-1")
        XCTAssertEqual(renewed?.accessToken, "access-2")
        let body = try XCTUnwrap(server.receivedBodies.last)
        XCTAssertTrue(body.contains("grant_type=refresh_token"))
        XCTAssertTrue(body.contains("refresh_token=renew-1"))
        XCTAssertTrue(body.contains("client_id=client-1"))
        XCTAssertEqual(MCPTokenStore.load(for: mcpName)?.refreshToken, "renew-2")
    }

    func testMoreAccessIsAskedForAlongWithWhatWasGiven() async throws {
        let service = service(answering: "code=c1")
        _ = try await service.signIn(serverName: mcpName, serverURL: serverURL)
        try XCTSkipUnless(MCPTokenStore.load(for: mcpName) != nil, "no Keychain here")
        service.note(try XCTUnwrap(MCPSignInChallenge(
            status: 403, header: #"Bearer error="insufficient_scope", scope="notes admin""#
        )), from: mcpName)
        _ = try await service.signIn(serverName: mcpName, serverURL: serverURL)
        XCTAssertEqual(query(try XCTUnwrap(openedPages.last))["scope"], "notes admin")
        XCTAssertNil(service.challenges[mcpName])
    }

    func testAServerWhoseDetailsAreForAnotherAddressIsNotSignedInTo() async throws {
        do {
            _ = try await service(answering: "code=c1").signIn(
                serverName: mcpName, serverURL: server.baseURL.appendingPathComponent("elsewhere"))
            XCTFail("signed in")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("other.example.com"), error.localizedDescription)
        }
        XCTAssertTrue(openedPages.isEmpty)
    }

    func testAServiceThatRegistersNoAppsTakesATypedClientID() async throws {
        let address = server.baseURL.appendingPathComponent("byhand")
        let service = service(answering: "code=c1")
        do {
            _ = try await service.signIn(serverName: mcpName, serverURL: address)
            XCTFail("signed in without a client ID")
        } catch MCPOAuthError.clientNeeded(let host) {
            XCTAssertEqual(host, "127.0.0.1")
        }
        _ = try await service.signIn(serverName: mcpName, serverURL: address, typed: MCPOAuthClient(id: "mine", secret: "s3cret"))
        let asked = query(try XCTUnwrap(openedPages.last))
        XCTAssertEqual(asked["client_id"], "mine")
        XCTAssertEqual(asked["resource"], server.baseURL.absoluteString + "/", "as the server writes it")
        let expected = "Basic " + Data("mine:s3cret".utf8).base64EncodedString()
        XCTAssertTrue(server.receivedHeaders.last?.contains(expected) ?? false)
        XCTAssertFalse(server.receivedBodies.last?.contains("s3cret") ?? true)
        // It isn't asked for again after signing out.
        service.signOut(serverName: mcpName)
        _ = try await service.signIn(serverName: mcpName, serverURL: address)
        XCTAssertEqual(query(try XCTUnwrap(openedPages.last))["client_id"], "mine")
    }

    func testCancellingEndsTheWait() async throws {
        let service = MCPOAuthService(openPage: { _ in })
        let signingIn = Task { try await service.signIn(serverName: mcpName, serverURL: serverURL) }
        // The request reaches the browser step once the client registers.
        let start = Date()
        while script.registrations == 0, Date().timeIntervalSince(start) < 10 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        try await Task.sleep(nanoseconds: 200_000_000)
        service.cancelSignIn()
        do {
            _ = try await signingIn.value
            XCTFail("a cancelled sign-in returned a token")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Sign-in was cancelled.")
        }
    }
}
