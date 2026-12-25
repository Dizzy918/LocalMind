//
//  OAuthAndInsightsTests.swift
//  LocalMindTests
//
//  Covers the pure, protocol-level parts of MCP OAuth (PKCE, metadata
//  discovery, request building, token lifetime) and the usage-statistics
//  arithmetic. Both are deliberately separated from their I/O so they can be
//  verified without a live authorization server or a populated app.
//

import XCTest
@testable import LocalMind

// MARK: - PKCE

final class PKCETests: XCTestCase {

    func testChallengeMatchesRFC7636Example() {
        // The worked example from RFC 7636 appendix B — if this passes, the
        // SHA-256 + base64url derivation is right.
        let verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
        XCTAssertEqual(PKCEPair.challenge(for: verifier), "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    func testChallengeIsBase64URLWithoutPadding() {
        let pair = PKCEPair()
        XCTAssertFalse(pair.challenge.contains("="), "padding would be rejected in a query string")
        XCTAssertFalse(pair.challenge.contains("+"))
        XCTAssertFalse(pair.challenge.contains("/"))
        XCTAssertEqual(pair.method, "S256")
    }

    func testVerifiersAreUnique() {
        let first = PKCEPair()
        let second = PKCEPair()
        XCTAssertNotEqual(first.verifier, second.verifier)
        XCTAssertNotEqual(first.challenge, second.challenge)
    }

    func testVerifierLengthIsWithinSpec() {
        // RFC 7636 requires 43–128 characters.
        let verifier = PKCEPair().verifier
        XCTAssertGreaterThanOrEqual(verifier.count, 43)
        XCTAssertLessThanOrEqual(verifier.count, 128)
    }
}

// MARK: - Discovery & metadata

final class MCPOAuthMetadataTests: XCTestCase {

    func testParsesRequiredEndpoints() throws {
        let metadata = try XCTUnwrap(MCPOAuthMetadata(json: [
            "authorization_endpoint": "https://auth.example.com/authorize",
            "token_endpoint": "https://auth.example.com/token",
            "registration_endpoint": "https://auth.example.com/register",
            "scopes_supported": ["mcp.read", "mcp.write"]
        ]))
        XCTAssertEqual(metadata.authorizationEndpoint.absoluteString, "https://auth.example.com/authorize")
        XCTAssertEqual(metadata.tokenEndpoint.absoluteString, "https://auth.example.com/token")
        XCTAssertEqual(metadata.registrationEndpoint?.absoluteString, "https://auth.example.com/register")
        XCTAssertEqual(metadata.scopesSupported, ["mcp.read", "mcp.write"])
    }

    func testRejectsMetadataMissingEndpoints() {
        XCTAssertNil(MCPOAuthMetadata(json: ["authorization_endpoint": "https://a.example.com/authorize"]))
        XCTAssertNil(MCPOAuthMetadata(json: [:]))
    }

    func testRegistrationEndpointIsOptional() throws {
        let metadata = try XCTUnwrap(MCPOAuthMetadata(json: [
            "authorization_endpoint": "https://a.example.com/authorize",
            "token_endpoint": "https://a.example.com/token"
        ]))
        XCTAssertNil(metadata.registrationEndpoint)
    }

    func testDiscoveryTriesRootAndPathScopedLocations() throws {
        let server = try XCTUnwrap(URL(string: "https://mcp.example.com/servers/notes"))
        let urls = MCPOAuthMetadata.discoveryURLs(for: server).map(\.absoluteString)

        XCTAssertTrue(urls.contains("https://mcp.example.com/.well-known/oauth-authorization-server"))
        // Servers that namespace metadata under the resource path need the
        // path-aware variant, or discovery silently fails against them.
        XCTAssertTrue(urls.contains("https://mcp.example.com/.well-known/oauth-authorization-server/servers/notes"))
    }

    func testDiscoveryLooksUnderTheIssuersPathBeforeTheHostsRoot() throws {
        let issuer = try XCTUnwrap(URL(string: "https://login.example.com/tenant-1/v2.0/"))
        XCTAssertEqual(MCPOAuthMetadata.discoveryURLs(for: issuer).map(\.absoluteString), [
            "https://login.example.com/.well-known/oauth-authorization-server/tenant-1/v2.0",
            "https://login.example.com/.well-known/openid-configuration/tenant-1/v2.0",
            "https://login.example.com/tenant-1/v2.0/.well-known/openid-configuration",
            "https://login.example.com/.well-known/oauth-authorization-server",
            "https://login.example.com/.well-known/openid-configuration",
        ])
    }

    func testEndpointsThatAreNotWebAddressesAreRefused() {
        let token = "https://auth.example.com/token"
        for bad in ["file:///Applications/Calculator.app", "someapp://run?x=1", "https:", "/authorize"] {
            XCTAssertNil(MCPOAuthMetadata(json: ["authorization_endpoint": bad, "token_endpoint": token]), bad)
        }
        XCTAssertNotNil(MCPOAuthMetadata(json: [
            "authorization_endpoint": "http://localhost:3000/authorize", "token_endpoint": token,
        ]))
    }

    func testDiscoveryHandlesRootServerURL() throws {
        let server = try XCTUnwrap(URL(string: "https://mcp.example.com"))
        let urls = MCPOAuthMetadata.discoveryURLs(for: server)
        XCTAssertFalse(urls.isEmpty)
        XCTAssertTrue(urls.allSatisfy { $0.absoluteString.contains(".well-known") })
    }
}

// MARK: - Request building

final class MCPOAuthRequestTests: XCTestCase {

    private func metadata() -> MCPOAuthMetadata {
        MCPOAuthMetadata(json: [
            "authorization_endpoint": "https://auth.example.com/authorize",
            "token_endpoint": "https://auth.example.com/token"
        ])!
    }

    func testAuthorizationURLCarriesPKCEAndState() throws {
        let pkce = PKCEPair(verifier: "verifier-under-test-value-that-is-long-enough")
        let url = try XCTUnwrap(MCPOAuthRequests.authorizationURL(
            metadata: metadata(),
            clientID: "client-123",
            pkce: pkce,
            state: "state-abc",
            scopes: ["mcp.read"]
        ))
        let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }

        XCTAssertEqual(value("response_type"), "code")
        XCTAssertEqual(value("client_id"), "client-123")
        XCTAssertEqual(value("code_challenge"), pkce.challenge)
        XCTAssertEqual(value("code_challenge_method"), "S256")
        XCTAssertEqual(value("state"), "state-abc")
        XCTAssertEqual(value("scope"), "mcp.read")
        XCTAssertEqual(value("redirect_uri"), "localmind://oauth-callback")
        // The verifier itself must never travel to the authorization endpoint.
        XCTAssertFalse(url.absoluteString.contains(pkce.verifier))
    }

    func testAuthorizationURLFallsBackToAdvertisedScopes() throws {
        let metadata = MCPOAuthMetadata(json: [
            "authorization_endpoint": "https://auth.example.com/authorize",
            "token_endpoint": "https://auth.example.com/token",
            "scopes_supported": ["a", "b"]
        ])!
        let url = try XCTUnwrap(MCPOAuthRequests.authorizationURL(
            metadata: metadata, clientID: "c", pkce: PKCEPair(), state: "s", scopes: []
        ))
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(items.first { $0.name == "scope" }?.value, "a b")
    }

    func testTokenExchangeBodyIncludesVerifierNotChallenge() {
        let body = MCPOAuthRequests.tokenExchangeBody(
            code: "auth-code",
            clientID: "client-123",
            clientSecret: nil,
            verifier: "the-verifier"
        )
        XCTAssertTrue(body.contains("grant_type=authorization_code"))
        XCTAssertTrue(body.contains("code=auth-code"))
        XCTAssertTrue(body.contains("code_verifier=the-verifier"))
        XCTAssertFalse(body.contains("client_secret"))
    }

    func testRefreshBodyUsesRefreshGrant() {
        let body = MCPOAuthRequests.refreshBody(refreshToken: "r1", clientID: "c1", clientSecret: "s1")
        XCTAssertTrue(body.contains("grant_type=refresh_token"))
        XCTAssertTrue(body.contains("refresh_token=r1"))
        XCTAssertTrue(body.contains("client_secret=s1"))
    }

    func testFormEncodingEscapesReservedCharacters() {
        // `.urlQueryAllowed` leaves + and & intact, which would corrupt a token
        // containing either — this is the reason for the custom character set.
        let encoded = MCPOAuthRequests.formEncoded(["token": "a+b&c=d e"])
        XCTAssertEqual(encoded, "token=a%2Bb%26c%3Dd%20e")
    }

    func testCallbackParsingExtractsCodeAndState() throws {
        let url = try XCTUnwrap(URL(string: "localmind://oauth-callback?code=abc&state=xyz"))
        let parsed = try XCTUnwrap(MCPOAuthRequests.parseCallback(url))
        XCTAssertEqual(parsed.code, "abc")
        XCTAssertEqual(parsed.state, "xyz")
    }

    func testCallbackParsingRejectsOtherURLs() throws {
        // The app's other localmind:// routes must not be mistaken for a
        // redirect, or a normal "ask" would be swallowed by the OAuth handler.
        XCTAssertNil(MCPOAuthRequests.parseCallback(URL(string: "localmind://ask?prompt=hi")!))
        XCTAssertNil(MCPOAuthRequests.parseCallback(URL(string: "localmind://oauth-callback?code=only")!))
    }

    func testCallbackErrorsAreRecognised() throws {
        let denied = try XCTUnwrap(MCPOAuthRequests.parseCallbackError(
            URL(string: "localmind://oauth-callback?error=access_denied&state=abc")!
        ))
        XCTAssertEqual(denied.error, "access_denied")
        XCTAssertEqual(denied.state, "abc")
        XCTAssertEqual(MCPOAuthRequests.callbackErrorMessage(error: denied.error, description: denied.description),
                       "Access was denied in the browser.")

        let described = try XCTUnwrap(MCPOAuthRequests.parseCallbackError(
            URL(string: "localmind://oauth-callback?error=server_error&error_description=Try%20later")!
        ))
        XCTAssertEqual(MCPOAuthRequests.callbackErrorMessage(error: described.error, description: described.description),
                       "Try later")

        let plus = try XCTUnwrap(MCPOAuthRequests.parseCallbackError(
            URL(string: "localmind://oauth-callback?error=x&error_description=The+user+said+no")!
        ))
        XCTAssertEqual(plus.description, "The user said no")

        XCTAssertNil(MCPOAuthRequests.parseCallbackError(URL(string: "localmind://oauth-callback?code=x&state=y")!))
        XCTAssertNil(MCPOAuthRequests.parseCallbackError(URL(string: "localmind://ask?error=x")!))
        XCTAssertNil(MCPOAuthRequests.parseCallback(URL(string: "https://example.com/oauth-callback?code=a&state=b")!))
    }

    func testARedirectFromAnotherSignInServiceIsRefused() throws {
        func metadata(_ extra: [String: Any]) throws -> MCPOAuthMetadata {
            try XCTUnwrap(MCPOAuthMetadata(json: extra.merging([
                "authorization_endpoint": "https://a.example.com/authorize", "token_endpoint": "https://a.example.com/token"
            ]) { old, _ in old }))
        }
        let ours = URL(string: "localmind://oauth-callback?code=a&state=b&iss=https%3A%2F%2Fa.example.com")!
        let other = URL(string: "localmind://oauth-callback?code=a&state=b&iss=https%3A%2F%2Fevil.example.com")!
        let unsigned = URL(string: "localmind://oauth-callback?code=a&state=b")!
        let plain = try metadata(["issuer": "https://a.example.com"])
        XCTAssertTrue(MCPOAuthRequests.isFrom(plain, redirect: ours))
        XCTAssertFalse(MCPOAuthRequests.isFrom(plain, redirect: other))
        XCTAssertTrue(MCPOAuthRequests.isFrom(plain, redirect: unsigned))
        let signing = try metadata(["issuer": "https://a.example.com", "authorization_response_iss_parameter_supported": true])
        XCTAssertFalse(MCPOAuthRequests.isFrom(signing, redirect: unsigned))
        XCTAssertTrue(MCPOAuthRequests.isFrom(try metadata([:]), redirect: ours))
    }
}

// MARK: - What a server asks for

final class MCPSignInChallengeTests: XCTestCase {

    func testTheHeaderSaysWhereToLookAndWhatIsNeeded() throws {
        let challenge = try XCTUnwrap(MCPSignInChallenge(
            status: 401, header: #"Bearer realm="x", resource_metadata="https://a.example.com/meta", scope="notes.read notes.write""#
        ))
        XCTAssertEqual(challenge.resourceMetadata?.absoluteString, "https://a.example.com/meta")
        XCTAssertEqual(challenge.scopes, ["notes.read", "notes.write"])
        XCTAssertFalse(challenge.needsMoreAccess)
        XCTAssertNil(MCPSignInChallenge(status: 401, header: #"Bearer resource_metadata="file:///etc/passwd""#)?.resourceMetadata)
        XCTAssertNotNil(MCPSignInChallenge(status: 401, header: nil))
    }

    func testOnlyMissingPermissionsMakeARefusalAReasonToSignInAgain() throws {
        XCTAssertNil(MCPSignInChallenge(status: 403, header: nil))
        let challenge = try XCTUnwrap(MCPSignInChallenge(status: 403, header: "Bearer error=insufficient_scope, scope=admin"))
        XCTAssertTrue(challenge.needsMoreAccess)
        XCTAssertEqual(challenge.scopes, ["admin"])
        let message = MCPClient.httpFailureMessage(status: 403, body: "", challenge: challenge)
        XCTAssertTrue(message.contains("more access"), message)
        XCTAssertTrue(message.contains("admin"), message)
        XCTAssertTrue(MCPClient.httpFailureMessage(status: 401, body: "", hasOwnKey: true).contains("Authorization header"))
    }

    func testAServersDocumentHasToBeAboutThatServer() throws {
        let server = try XCTUnwrap(URL(string: "https://Mcp.example.com/team/mcp"))
        for good in ["https://mcp.example.com", "https://mcp.example.com:443/", "https://mcp.example.com/team", "https://mcp.example.com/team/mcp"] {
            XCTAssertTrue(MCPProtectedResource.covers(good, server: server), good)
        }
        for bad in ["https://evil.example.com/team/mcp", "http://mcp.example.com/team/mcp", "https://mcp.example.com/te",
                    "https://mcp.example.com/team/mcp/other", "https://mcp.example.com:8443"] {
            XCTAssertFalse(MCPProtectedResource.covers(bad, server: server), bad)
        }
    }

    func testASignInServiceHasToBeTheOneNamed() throws {
        func isAbout(_ issuer: String?, _ asked: String) throws -> Bool {
            var json: [String: Any] = ["authorization_endpoint": "https://a.example.com/a", "token_endpoint": "https://a.example.com/t"]
            json["issuer"] = issuer
            return try XCTUnwrap(MCPOAuthMetadata(json: json)).isAbout(asked)
        }
        XCTAssertTrue(try isAbout("https://a.example.com", "https://a.example.com/"))
        XCTAssertTrue(try isAbout(nil, "https://a.example.com"))
        XCTAssertFalse(try isAbout("https://b.example.com", "https://a.example.com"))
        let microsoft = "https://login.microsoftonline.com/{tenantid}/v2.0"
        XCTAssertTrue(try isAbout(microsoft, "https://login.microsoftonline.com/common/v2.0"))
        XCTAssertFalse(try isAbout(microsoft, "https://login.microsoftonline.com/a/b/v2.0"))
        XCTAssertFalse(try isAbout(microsoft, "https://login.microsoftonline.com/v2.0"))
    }

    func testAnAppsSecretIsSentTheWayTheServiceTakesIt() throws {
        func metadata(_ methods: [String]) throws -> MCPOAuthMetadata {
            try XCTUnwrap(MCPOAuthMetadata(json: [
                "authorization_endpoint": "https://a.example.com/a", "token_endpoint": "https://a.example.com/t",
                "token_endpoint_auth_methods_supported": methods
            ]))
        }
        var client = MCPOAuthClient(id: "a b", secret: "c:d")
        XCTAssertTrue(client.usesHeader(with: try metadata(["client_secret_basic", "client_secret_post"])))
        XCTAssertFalse(client.usesHeader(with: try metadata(["client_secret_post"])))
        XCTAssertEqual(client.authorizationHeader, "Basic " + Data("a%20b:c%3Ad".utf8).base64EncodedString())
        client.authMethod = "client_secret_post"
        XCTAssertFalse(client.usesHeader(with: try metadata([])))
        XCTAssertFalse(MCPOAuthClient(id: "x").usesHeader(with: try metadata(["client_secret_basic"])))
    }
}

// MARK: - Token lifetime

final class MCPOAuthTokenTests: XCTestCase {

    func testTokenParsesExpiryFromLifetime() throws {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let token = try XCTUnwrap(MCPOAuthToken(json: [
            "access_token": "at", "refresh_token": "rt", "expires_in": 3600, "token_type": "Bearer"
        ], now: now))
        XCTAssertEqual(token.accessToken, "at")
        XCTAssertEqual(token.refreshToken, "rt")
        XCTAssertEqual(token.expiresAt?.timeIntervalSince1970 ?? 0, 1_003_600, accuracy: 1)
    }

    func testTokenParsesALifetimeSentAsText() throws {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let token = try XCTUnwrap(MCPOAuthToken(json: ["access_token": "at", "expires_in": "3600"], now: now))
        XCTAssertEqual(token.expiresAt, Date(timeIntervalSince1970: 1_003_600))
    }

    func testTokenWithoutExpiryNeverLooksExpired() throws {
        let token = try XCTUnwrap(MCPOAuthToken(json: ["access_token": "at"]))
        XCTAssertFalse(token.isExpired())
    }

    func testTokenExpiresEarlyByTheLeeway() {
        let now = Date()
        // 30s of life left, but the 60s leeway should treat it as expired so a
        // request isn't sent with a token that dies mid-flight.
        let token = MCPOAuthToken(accessToken: "at", expiresAt: now.addingTimeInterval(30))
        XCTAssertTrue(token.isExpired(now: now, leeway: 60))
        XCTAssertFalse(token.isExpired(now: now, leeway: 10))
    }

    func testATokenTheServerRefusedIsRenewedBeforeItExpires() {
        let token = MCPOAuthToken(accessToken: "abc")
        XCTAssertFalse(token.needsRefresh(refused: nil))
        XCTAssertFalse(token.needsRefresh(refused: "older"))
        XCTAssertTrue(token.needsRefresh(refused: "abc"))
        XCTAssertTrue(MCPOAuthToken(accessToken: "abc", expiresAt: .distantPast).needsRefresh(refused: nil))
    }

    func testAuthorizationHeaderDefaultsToBearer() {
        XCTAssertEqual(MCPOAuthToken(accessToken: "abc", tokenType: "").authorizationHeader, "Bearer abc")
        XCTAssertEqual(MCPOAuthToken(accessToken: "abc", tokenType: "bearer").authorizationHeader, "Bearer abc")
        XCTAssertEqual(MCPOAuthToken(accessToken: "abc", tokenType: "DPoP").authorizationHeader, "DPoP abc")
    }

    func testTokenRoundTripsThroughCodable() throws {
        let token = MCPOAuthToken(accessToken: "a", refreshToken: "r", expiresAt: Date(), tokenType: "Bearer")
        let decoded = try JSONDecoder().decode(MCPOAuthToken.self, from: JSONEncoder().encode(token))
        XCTAssertEqual(decoded.accessToken, token.accessToken)
        XCTAssertEqual(decoded.refreshToken, token.refreshToken)
    }
}

// MARK: - Usage insights

final class UsageInsightsTests: XCTestCase {

    private func assistant(
        model: String?,
        tps: Double? = nil,
        seconds: Double? = nil,
        completionTokens: Int? = nil,
        agent: String? = nil,
        at date: Date = Date()
    ) -> ChatMessage {
        var message = ChatMessage(role: .assistant, content: "answer", timestamp: date)
        message.modelUsed = model
        message.tokensPerSecond = tps
        message.generationSeconds = seconds
        message.completionTokens = completionTokens
        message.agentName = agent
        return message
    }

    func testEmptyHistoryProducesEmptyInsights() {
        let insights = UsageInsights.compute(from: [])
        XCTAssertEqual(insights.totalConversations, 0)
        XCTAssertEqual(insights.assistantMessages, 0)
        XCTAssertNil(insights.averageTokensPerSecond)
        XCTAssertFalse(insights.hasMeasuredTokens)
    }

    func testCountsMessagesAndConversations() {
        let convo = Conversation(title: "t", messages: [
            ChatMessage(role: .user, content: "q"),
            assistant(model: "qwen3:8b")
        ])
        let insights = UsageInsights.compute(from: [convo])
        XCTAssertEqual(insights.totalConversations, 1)
        XCTAssertEqual(insights.totalMessages, 2)
        XCTAssertEqual(insights.assistantMessages, 1, "user turns aren't answers")
    }

    func testGroupsByModelAndAveragesThroughput() throws {
        let convo = Conversation(title: "t", messages: [
            assistant(model: "fast", tps: 20),
            assistant(model: "fast", tps: 40),
            assistant(model: "slow", tps: 5)
        ])
        let insights = UsageInsights.compute(from: [convo])

        // Sorted by volume, so the most-used model reads first.
        XCTAssertEqual(insights.models.first?.name, "fast")
        XCTAssertEqual(insights.models.first?.messages, 2)
        XCTAssertEqual(try XCTUnwrap(insights.models.first?.averageTokensPerSecond), 30, accuracy: 0.001)
    }

    func testOverallThroughputWeighsEveryAnswerAlike() throws {
        // Three answers from the model in daily use and one quick try of a
        // fast one: the overall figure is about the daily model.
        let convo = Conversation(title: "t", messages: [
            assistant(model: "daily", tps: 10),
            assistant(model: "daily", tps: 10),
            assistant(model: "daily", tps: 10),
            assistant(model: "tried", tps: 90)
        ])
        let insights = UsageInsights.compute(from: [convo])
        XCTAssertEqual(try XCTUnwrap(insights.averageTokensPerSecond), 30, accuracy: 0.001)
    }

    func testEqualCountsAreOrderedByName() {
        let convo = Conversation(title: "t", messages: [
            assistant(model: "mistral"), assistant(model: "llama"), assistant(model: "qwen"),
            assistant(model: "gemma"), assistant(model: "gemma")
        ])
        XCTAssertEqual(UsageInsights.compute(from: [convo]).models.map(\.name),
                       ["gemma", "llama", "mistral", "qwen"])
    }

    func testUnattributedAnswersGroupUnderUnknown() {
        let insights = UsageInsights.compute(from: [
            Conversation(title: "t", messages: [assistant(model: nil)])
        ])
        XCTAssertEqual(insights.models.first?.name, "Unknown")
    }

    func testOnlyMeasuredTokensAreCounted() {
        let convo = Conversation(title: "t", messages: [
            assistant(model: "m", completionTokens: 100),
            assistant(model: "m", completionTokens: nil)   // estimated only
        ])
        let insights = UsageInsights.compute(from: [convo])
        // The estimated answer must not contribute a fabricated number.
        XCTAssertEqual(insights.measuredCompletionTokens, 100)
        XCTAssertTrue(insights.hasMeasuredTokens)
    }

    func testNoMeasuredTokensLeavesTheTotalNil() {
        let insights = UsageInsights.compute(from: [
            Conversation(title: "t", messages: [assistant(model: "m", tps: 12)])
        ])
        XCTAssertNil(insights.measuredCompletionTokens,
                     "reporting 0 would imply the backend measured zero tokens")
        XCTAssertFalse(insights.hasMeasuredTokens)
    }

    func testSumsGenerationTime() {
        let insights = UsageInsights.compute(from: [
            Conversation(title: "t", messages: [
                assistant(model: "m", seconds: 1.5),
                assistant(model: "m", seconds: 2.5)
            ])
        ])
        XCTAssertEqual(insights.totalGenerationSeconds, 4.0, accuracy: 0.001)
    }

    func testGroupsByAgent() {
        let insights = UsageInsights.compute(from: [
            Conversation(title: "t", messages: [
                assistant(model: "m", agent: "Coder"),
                assistant(model: "m", agent: "Coder"),
                assistant(model: "m", agent: "Writer"),
                assistant(model: "m")           // no agent — excluded
            ])
        ])
        XCTAssertEqual(insights.agents.count, 2)
        XCTAssertEqual(insights.agents.first?.name, "Coder")
        XCTAssertEqual(insights.agents.first?.messages, 2)
    }

    func testPipelineStepsCountTowardsTheirAgent() {
        let insights = UsageInsights.compute(from: [
            Conversation(title: "t", messages: [
                assistant(model: "m", agent: "Writer (step 1)"),
                assistant(model: "m", agent: "Critic (step 2)"),
                assistant(model: "m", agent: "Writer (step 3)"),
                assistant(model: "m", agent: "LocalMind (step 4)")   // default assistant
            ])
        ])
        XCTAssertEqual(insights.agents.map(\.name), ["Writer", "Critic"])
        XCTAssertEqual(insights.agents.first?.messages, 2)
        XCTAssertEqual(UsageInsights.agentName(fromLabel: "Step (step) maker"), "Step (step) maker")
        XCTAssertNil(UsageInsights.agentName(fromLabel: "  "))
        XCTAssertNil(UsageInsights.agentName(fromLabel: "Assistant (step 2)"), "older pipeline runs")
    }

    func testBusiestDayPicksTheHighestCount() throws {
        let calendar = Calendar(identifier: .gregorian)
        let day1 = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 1, hour: 9)))
        let day2 = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 2, hour: 9)))

        let insights = UsageInsights.compute(from: [
            Conversation(title: "t", messages: [
                assistant(model: "m", at: day1),
                assistant(model: "m", at: day2),
                assistant(model: "m", at: day2)
            ])
        ], calendar: calendar)

        let busiest = try XCTUnwrap(insights.busiestDay)
        XCTAssertEqual(busiest.messages, 2)
        XCTAssertEqual(calendar.component(.day, from: busiest.day), 2)
    }
}

// MARK: - Protected-resource discovery

final class MCPProtectedResourceTests: XCTestCase {

    func testMetadataURLsTryPathScopedLocationFirst() throws {
        let server = try XCTUnwrap(URL(string: "https://mcp.example.com/servers/notes?x=1"))
        let urls = MCPProtectedResource.metadataURLs(for: server).map(\.absoluteString)
        XCTAssertEqual(urls, [
            "https://mcp.example.com/.well-known/oauth-protected-resource/servers/notes",
            "https://mcp.example.com/.well-known/oauth-protected-resource"
        ])
    }

    func testMetadataURLsForRootServer() throws {
        let server = try XCTUnwrap(URL(string: "https://mcp.example.com"))
        XCTAssertEqual(MCPProtectedResource.metadataURLs(for: server).map(\.absoluteString),
                       ["https://mcp.example.com/.well-known/oauth-protected-resource"])
    }

    func testAuthorizationServersAreReadFromTheDocument() {
        // Hosted servers usually delegate sign-in to an identity provider on
        // another host; that's only discoverable through this document.
        let servers = MCPProtectedResource.authorizationServers(in: [
            "resource": "https://mcp.example.com",
            "authorization_servers": ["https://login.example.org/tenant"]
        ])
        XCTAssertEqual(servers.map(\.absoluteString), ["https://login.example.org/tenant"])
        XCTAssertTrue(MCPProtectedResource.authorizationServers(in: [:]).isEmpty)
    }

    func testCanonicalResourceDropsQueryAndLowercasesHost() throws {
        let server = try XCTUnwrap(URL(string: "HTTPS://MCP.Example.com/mcp?session=1#frag"))
        XCTAssertEqual(MCPProtectedResource.canonicalResource(for: server), "https://mcp.example.com/mcp")
        let root = try XCTUnwrap(URL(string: "https://mcp.example.com/"))
        XCTAssertEqual(MCPProtectedResource.canonicalResource(for: root), "https://mcp.example.com")
    }

    func testResourceTravelsOnAuthorizationAndTokenRequests() throws {
        let metadata = try XCTUnwrap(MCPOAuthMetadata(json: [
            "authorization_endpoint": "https://auth.example.com/authorize",
            "token_endpoint": "https://auth.example.com/token"
        ]))
        let url = try XCTUnwrap(MCPOAuthRequests.authorizationURL(
            metadata: metadata, clientID: "c", pkce: PKCEPair(), state: "s", scopes: [],
            resource: "https://mcp.example.com/mcp"
        ))
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(items.first { $0.name == "resource" }?.value, "https://mcp.example.com/mcp")

        let exchange = MCPOAuthRequests.tokenExchangeBody(
            code: "k", clientID: "c", clientSecret: nil, verifier: "v", resource: "https://mcp.example.com/mcp"
        )
        XCTAssertTrue(exchange.contains("resource=https%3A%2F%2Fmcp.example.com%2Fmcp"))
        let refresh = MCPOAuthRequests.refreshBody(
            refreshToken: "r", clientID: "c", clientSecret: nil, resource: "https://mcp.example.com/mcp"
        )
        XCTAssertTrue(refresh.contains("resource=https%3A%2F%2Fmcp.example.com%2Fmcp"))
    }
}

@MainActor
final class SharedWorkTests: XCTestCase {
    func testCallsMadeTogetherShareOneRun() async {
        let shared = SharedWork<Int>()
        final class Counter { var runs = 0 }
        let counter = Counter()
        let work: @MainActor () async -> Int = {
            counter.runs += 1
            try? await Task.sleep(for: .milliseconds(50))
            return counter.runs
        }
        async let first = shared.run("server", work)
        async let second = shared.run("server", work)
        async let other = shared.run("another", work)
        _ = await (first, second, other)
        XCTAssertEqual(counter.runs, 2, "one for each server, not one for each call")

        _ = await shared.run("server", work)
        XCTAssertEqual(counter.runs, 3, "a finished run isn't reused")
    }
}
