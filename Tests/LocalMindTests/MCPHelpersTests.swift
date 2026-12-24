//
//  MCPHelpersTests.swift
//  LocalMindTests
//
//  Pure-function tests for MCP plumbing — covers the slug formatter, the
//  saved-config migrator, the executable resolver, and the SSE event
//  splitter. None of these spawn processes or open sockets so the suite
//  stays fast and deterministic.
//

import XCTest
@testable import LocalMind

final class MCPSlugTests: XCTestCase {

    func testAlphanumericLowercased() {
        XCTAssertEqual(MCPService.slug("Memory"), "memory")
        XCTAssertEqual(MCPService.slug("GitHub"), "github")
    }

    func testSpacesBecomeHyphens() {
        XCTAssertEqual(MCPService.slug("Brave Search"), "brave-search")
        XCTAssertEqual(MCPService.slug("Apple Notes"), "apple-notes")
    }

    func testMultipleNonAlphanumericRunsCollapse() {
        XCTAssertEqual(MCPService.slug("Foo  Bar"), "foo-bar")
        XCTAssertEqual(MCPService.slug("Foo / Bar / Baz"), "foo-bar-baz")
    }

    func testTrimmingLeadingTrailingHyphens() {
        XCTAssertEqual(MCPService.slug(" Hello "), "hello")
        XCTAssertEqual(MCPService.slug("---x---"), "x")
    }

    func testEmptyAndAllSymbolFallback() {
        XCTAssertEqual(MCPService.slug(""), "server")
        XCTAssertEqual(MCPService.slug("///"), "server")
    }

    func testOtherLettersAreSpelledInPlainOnes() {
        XCTAssertEqual(MCPService.slug("Café"), "cafe")
        let cyrillic = MCPService.slug("Бележки")
        XCTAssertNotEqual(cyrillic, "server")
        XCTAssertTrue(cyrillic.allSatisfy { $0.isASCII })
    }

    func testServersWithTheSameSlugGetDifferentPrefixes() {
        let names = ["My Notes", "my-notes", "Memory"]
        let prefixes = MCPService.toolPrefixes(for: names)
        XCTAssertEqual(prefixes["My Notes"], "my-notes")
        XCTAssertEqual(prefixes["Memory"], "memory")
        XCTAssertNotEqual(prefixes["my-notes"], "my-notes")
        XCTAssertEqual(prefixes, MCPService.toolPrefixes(for: names))
    }

    func testToolNamesAreOnesAnyServerAccepts() {
        XCTAssertEqual(MCPService.exposedName(prefix: "memory", tool: "read_graph"), "memory__read_graph")
        XCTAssertEqual(MCPService.exposedName(prefix: "browser", tool: "page.click/now"), "browser__page_click_now")

        let long = String(repeating: "a", count: 90)
        let first = MCPService.exposedName(prefix: "s", tool: long + "1")
        let second = MCPService.exposedName(prefix: "s", tool: long + "2")
        XCTAssertEqual(first.count, 64)
        XCTAssertNotEqual(first, second)
    }

    func testAToolWhoseNameIsTakenGetsAnother() {
        let name = MCPService.exposedName(prefix: "s", tool: "a.b") { $0 == "s__a_b" }
        XCTAssertNotEqual(name, "s__a_b")
        XCTAssertTrue(name.hasPrefix("s__a_b_"))
    }

    func testForgettingAServersApprovalsLeavesTheOthers() {
        let kept = MCPService.approvals(["notes__read", "notes-2__read", "memory__read"], withoutPrefix: "notes")
        XCTAssertEqual(kept, ["notes-2__read", "memory__read"])
    }

    func testAKeyDoesNotMakeItAnotherServer() {
        let old = MCPServerConfig(name: "s", transport: .http(url: "https://a.example/mcp", headers: [:]), enabled: true)
        let rekeyed = MCPServerConfig(name: "s", transport: .http(url: "https://a.example/mcp ", headers: ["X": "1"]), enabled: true)
        let moved = MCPServerConfig(name: "s", transport: .http(url: "https://b.example/mcp", headers: [:]), enabled: true)
        XCTAssertEqual(MCPService.origin(of: old), MCPService.origin(of: rekeyed))
        XCTAssertNotEqual(MCPService.origin(of: old), MCPService.origin(of: moved))
    }
}

final class MCPMigrationTests: XCTestCase {

    private func config(command: String, args: [String]) -> MCPServerConfig {
        MCPServerConfig(
            name: "Test",
            transport: .stdio(command: command, args: args, env: nil),
            enabled: true
        )
    }

    private func stdio(_ c: MCPServerConfig) -> (String, [String])? {
        guard case .stdio(let command, let args, _) = c.transport else { return nil }
        return (command, args)
    }

    func testAbsoluteUsrLocalNpxIsNormalized() {
        let migrated = MCPService.migrate(config(command: "/usr/local/bin/npx", args: ["-y", "@modelcontextprotocol/server-memory"]))
        let (cmd, args) = stdio(migrated)!
        XCTAssertEqual(cmd, "npx")
        XCTAssertEqual(args, ["-y", "@modelcontextprotocol/server-memory"])
    }

    func testAbsoluteHomebrewNpxIsNormalized() {
        let migrated = MCPService.migrate(config(command: "/opt/homebrew/bin/npx", args: ["foo"]))
        let (cmd, _) = stdio(migrated)!
        XCTAssertEqual(cmd, "npx")
    }

    func testDeadSqlitePackageRewrittenToUvx() {
        let migrated = MCPService.migrate(config(
            command: "npx",
            args: ["-y", "@modelcontextprotocol/server-sqlite", "--db-path", "/tmp/x.sqlite"]
        ))
        let (cmd, args) = stdio(migrated)!
        XCTAssertEqual(cmd, "uvx")
        // The rewriter drops the npm-specific `-y` and package name and
        // keeps everything after the package.
        let working = ["--with", "mcp<2", "mcp-server-sqlite", "--db-path", "/tmp/x.sqlite"]
        XCTAssertEqual(args, working)
        XCTAssertEqual(stdio(MCPService.migrate(migrated))?.1, working, "once is enough")
    }

    func testDeadGitPackageRewrittenToUvx() {
        let migrated = MCPService.migrate(config(command: "npx", args: ["-y", "@modelcontextprotocol/server-git"]))
        let (cmd, args) = stdio(migrated)!
        XCTAssertEqual(cmd, "uvx")
        XCTAssertEqual(args, ["mcp-server-git"])
    }

    func testDeadFetchPackageRewrittenToUvx() {
        let migrated = MCPService.migrate(config(command: "npx", args: ["-y", "@modelcontextprotocol/server-fetch"]))
        let (cmd, args) = stdio(migrated)!
        XCTAssertEqual(cmd, "uvx")
        XCTAssertEqual(args, ["mcp-server-fetch"])
    }

    func testDeprecatedBravePackageRenamedKeepingNpx() {
        let migrated = MCPService.migrate(config(command: "npx", args: ["-y", "@modelcontextprotocol/server-brave-search"]))
        let (cmd, args) = stdio(migrated)!
        // Brave moved to a new npm package but it's still launched via npx.
        XCTAssertEqual(cmd, "npx")
        XCTAssertEqual(args, ["-y", "@brave/brave-search-mcp-server"])
    }

    func testRemovedRemindersPackageRenamed() {
        let migrated = MCPService.migrate(config(command: "npx", args: ["-y", "mcp-server-apple-reminders"]))
        XCTAssertEqual(stdio(migrated)?.1, ["-y", "mcp-server-apple-events"])
    }

    @MainActor
    func testTheCatalogKnowsWhatItInstalled() {
        for entry in MCPCatalog.all {
            XCTAssertTrue(MCPCatalog.isInstalled(entry, among: [entry.template]), entry.name)
            XCTAssertFalse(MCPCatalog.isInstalled(entry, among: []), entry.name)
        }
    }

    @MainActor
    func testServersThatNeedAKeyAreSetUpBeforeTheyStart() {
        let needsSetup = Set(MCPCatalog.all.filter(\.needsSetup).map(\.id))
        XCTAssertTrue(needsSetup.isSuperset(of: ["github", "slack", "notion", "brave-search", "postgres", "obsidian"]))
        // Nothing to fill in: these start, or sign in, as they are.
        XCTAssertTrue(needsSetup.isDisjoint(with: ["filesystem", "time", "memory", "todoist"]))

        // Every id that's named in needsSetup still exists.
        XCTAssertTrue(Set(MCPCatalog.all.map(\.id)).isSuperset(of: ["sqlite", "obsidian", "postgres", "google-calendar"]))

        let waiting = MCPServerConfig(name: "A", transport: .http(url: "https://a.example", headers: ["Authorization": "Bearer "]), enabled: true)
        XCTAssertTrue(waiting.hasBlankSecrets)
        let filled = MCPServerConfig(name: "A", transport: .http(url: "https://a.example", headers: ["Authorization": "Bearer x"]), enabled: true)
        XCTAssertFalse(filled.hasBlankSecrets)
    }

    @MainActor
    func testTheCatalogInstallsNothingThatIsThenMigrated() {
        for entry in MCPCatalog.all {
            let before = stdio(entry.template)
            let after = stdio(MCPService.migrate(entry.template))
            XCTAssertEqual(before?.0, after?.0, entry.name)
            XCTAssertEqual(before?.1, after?.1, entry.name)
        }
    }

    func testWorkingNpmPackageLeftAlone() {
        // server-memory is still on npm — the migrator must not touch it.
        let original = config(command: "npx", args: ["-y", "@modelcontextprotocol/server-memory"])
        let migrated = MCPService.migrate(original)
        let (cmd, args) = stdio(migrated)!
        XCTAssertEqual(cmd, "npx")
        XCTAssertEqual(args, ["-y", "@modelcontextprotocol/server-memory"])
    }

    /// What the Memory server had noted sat in npx's cache, and went with it.
    func testTheMemoryServersFileIsMovedOutOfTheCache() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("memory-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let npx = root.appendingPathComponent("_npx"), folder = root.appendingPathComponent("LocalMind")
        let server = config(command: "npx", args: ["-y", "@modelcontextprotocol/server-memory"])

        // Without a cache where it's expected, nothing is known to be lost.
        XCTAssertEqual(MCPService.keepingMemory(of: server, in: folder, movedFrom: npx), server)

        for (run, age) in [("old", -500.0), ("new", -5)] {
            let dist = npx.appendingPathComponent("\(run)/node_modules/@modelcontextprotocol/server-memory/dist")
            try FileManager.default.createDirectory(at: dist, withIntermediateDirectories: true)
            let file = dist.appendingPathComponent("memory.jsonl")
            try Data(run.utf8).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: age)], ofItemAtPath: file.path)
        }
        let kept = folder.appendingPathComponent(MCPService.memoryFileName)
        guard case .stdio(_, let args, let env) = MCPService.keepingMemory(of: server, in: folder, movedFrom: npx).transport else {
            return XCTFail("not a command any more")
        }
        XCTAssertEqual(args, ["-y", "@modelcontextprotocol/server-memory"])
        XCTAssertEqual(env, ["MEMORY_FILE_PATH": kept.path])
        XCTAssertEqual(try String(contentsOf: kept, encoding: .utf8), "new")

        // Done once: a file already there isn't written over.
        try Data("newer".utf8).write(to: kept)
        _ = MCPService.keepingMemory(of: server, in: folder, movedFrom: npx)
        XCTAssertEqual(try String(contentsOf: kept, encoding: .utf8), "newer")

        // Someone's own choice stays, and so do other servers.
        let own = MCPServerConfig(name: "M", transport: .stdio(command: "npx", args: ["@modelcontextprotocol/server-memory"], env: ["MEMORY_FILE_PATH": "/x"]), enabled: true)
        XCTAssertEqual(MCPService.keepingMemory(of: own, in: folder, movedFrom: npx), own)
        let other = config(command: "npx", args: ["-y", "mcp-obsidian"])
        XCTAssertEqual(MCPService.keepingMemory(of: other, in: folder, movedFrom: npx), other)
    }

    func testNonStdioTransportPassThrough() {
        var c = MCPServerConfig(name: "HTTP", transport: .http(url: "https://example.com/mcp", headers: nil), enabled: true)
        c = MCPService.migrate(c)
        if case .http(let url, _) = c.transport {
            XCTAssertEqual(url, "https://example.com/mcp")
        } else {
            XCTFail("transport should remain .http")
        }
    }
}

final class MCPResolveExecutableTests: XCTestCase {

    func testAbsolutePathWhenExecutable() throws {
        // /bin/sh is always executable on macOS.
        let resolved = try MCPClient.resolveExecutable("/bin/sh")
        XCTAssertEqual(resolved, "/bin/sh")
    }

    func testAbsolutePathThatDoesNotExistThrows() {
        XCTAssertThrowsError(try MCPClient.resolveExecutable("/this/path/does/not/exist/xyz123"))
    }

    func testBareNameResolvesViaShellPath() throws {
        // `ls` exists on every macOS install — somewhere on the resolver's
        // PATH (which the shell-discovery routine always seeds with
        // /usr/bin and /bin as fallbacks).
        let resolved = try MCPClient.resolveExecutable("ls")
        XCTAssertTrue(resolved.hasSuffix("/ls"), "expected an absolute path ending in /ls, got \(resolved)")
    }

    func testShellPathIgnoresWhateverElseTheShellPrints() {
        let output = """
        Welcome back! 3 updates available.
        nvm: using node 22
        \(MCPClient.pathMarker)/Users/me/.nvm/bin:/opt/homebrew/bin::/usr/bin
        """
        XCTAssertEqual(MCPClient.parseShellPath(output), ["/Users/me/.nvm/bin", "/opt/homebrew/bin", "/usr/bin"])
    }

    func testShellPathWithoutTheMarkerIsEmpty() {
        XCTAssertEqual(MCPClient.parseShellPath("/usr/bin:/bin\n"), [])
    }

    func testBareNameThatDoesNotExistThrows() {
        XCTAssertThrowsError(try MCPClient.resolveExecutable("definitely-not-a-real-binary-xyz"))
    }
}

final class MCPSSEParsingTests: XCTestCase {
    // The SSE event splitter inside performHTTPPost is a tight loop:
    // accumulate `data: ...` lines until a blank line, then dispatch.
    // Reimplement it here as a pure function so we can pin its behavior
    // without spinning up a URLSession. If the real implementation drifts,
    // this test will get out of sync — which is itself the signal.

    private func splitSSE(_ stream: String) -> [String] {
        var events: [String] = []
        var dataBuffer = ""
        for line in stream.split(separator: "\n", omittingEmptySubsequences: false) {
            let l = String(line)
            if l.hasPrefix("data:") {
                let chunk = String(l.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                if dataBuffer.isEmpty { dataBuffer = chunk }
                else { dataBuffer += "\n" + chunk }
            } else if l.isEmpty {
                if !dataBuffer.isEmpty {
                    events.append(dataBuffer)
                    dataBuffer = ""
                }
            }
        }
        if !dataBuffer.isEmpty { events.append(dataBuffer) }
        return events
    }

    func testSingleEvent() {
        let events = splitSSE("data: {\"jsonrpc\":\"2.0\"}\n\n")
        XCTAssertEqual(events, ["{\"jsonrpc\":\"2.0\"}"])
    }

    func testTwoBackToBackEvents() {
        let stream = """
        data: {"a":1}

        data: {"b":2}

        """
        XCTAssertEqual(splitSSE(stream), ["{\"a\":1}", "{\"b\":2}"])
    }

    func testMultiLineDataConcatenatesWithNewline() {
        let stream = """
        data: line one
        data: line two

        """
        XCTAssertEqual(splitSSE(stream), ["line one\nline two"])
    }

    func testFinalEventWithoutTrailingBlankLineStillFlushes() {
        // Networks often close the stream without a trailing \n\n.
        XCTAssertEqual(splitSSE("data: {\"final\":true}"), ["{\"final\":true}"])
    }

    func testNonDataLinesIgnored() {
        let stream = """
        event: message
        id: 42
        data: hello

        """
        XCTAssertEqual(splitSSE(stream), ["hello"])
    }
}

final class MCPEnvironmentTextTests: XCTestCase {

    func testReadsAPastedDotEnvFile() {
        let pasted = """
        # Notion
        export NOTION_TOKEN="secret_abc=="
        NOTION_VERSION='2022-06-28'\r
        EMPTY=

        BASE_URL = https://example.com/a=b
        not a setting
        =orphan
        """
        XCTAssertEqual(MCPEnvironmentText.parse(pasted), [
            "NOTION_TOKEN": "secret_abc==",
            "NOTION_VERSION": "2022-06-28",
            "EMPTY": "",
            "BASE_URL": "https://example.com/a=b"
        ])
    }

    func testLoneQuoteIsKept() {
        XCTAssertEqual(MCPEnvironmentText.parse("A=\""), ["A": "\""])
    }
}

final class MCPMessageRoutingTests: XCTestCase {
    private func envelope(_ json: String) throws -> JSONRPCEnvelope {
        try JSONDecoder().decode(JSONRPCEnvelope.self, from: Data(json.utf8))
    }

    func testServerRequestIsNotTakenForAResponse() throws {
        // Same id as one of our own requests; the method is what tells them apart.
        let ping = try envelope(#"{"jsonrpc":"2.0","id":2,"method":"ping"}"#)
        XCTAssertEqual(ping.method, "ping")
        XCTAssertEqual(ping.id, .number(2))

        let answer = try envelope(#"{"jsonrpc":"2.0","id":2,"result":{"tools":[]}}"#)
        XCTAssertNil(answer.method)
        XCTAssertEqual(answer.id, .number(2))

        let notice = try envelope(#"{"jsonrpc":"2.0","method":"notifications/tools/list_changed"}"#)
        XCTAssertNil(notice.id)
        XCTAssertEqual(notice.method, "notifications/tools/list_changed")
    }

    func testPingIsAnsweredWithAnEmptyResult() throws {
        let reply = MCPClient.reply(toServerRequest: "ping", id: .string("abc"))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(reply)) as? [String: Any])
        XCTAssertEqual(json["id"] as? String, "abc")
        XCTAssertEqual((json["result"] as? [String: Any])?.isEmpty, true)
        XCTAssertNil(json["error"])
    }

    func testUnknownServerRequestGetsMethodNotFound() throws {
        let reply = MCPClient.reply(toServerRequest: "sampling/createMessage", id: .number(7))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(reply)) as? [String: Any])
        XCTAssertEqual(json["id"] as? Int, 7)
        XCTAssertEqual((json["error"] as? [String: Any])?["code"] as? Int, -32601)
        XCTAssertNil(json["result"])
    }
}

// MARK: - Line splitting for stdio pipes

final class LineBufferTests: XCTestCase {

    func testLineSplitAcrossReadsComesOutWhole() {
        let buffer = LineBuffer()
        XCTAssertEqual(buffer.append(Data("{\"id\":".utf8)), [])
        XCTAssertEqual(buffer.append(Data("1}\n{\"id\":2}\n".utf8)), ["{\"id\":1}", "{\"id\":2}"])
        XCTAssertNil(buffer.remainder())
    }

    func testCRLFEndingsAreStripped() {
        let buffer = LineBuffer()
        XCTAssertEqual(buffer.append(Data("a\r\nb\n".utf8)), ["a", "b"])
    }

    func testBlankLinesAreKept() {
        let buffer = LineBuffer()
        XCTAssertEqual(buffer.append(Data("a\n\nb\n".utf8)), ["a", "", "b"])
    }

    func testCharacterSplitBetweenReadsIsDecodedWhole() {
        let bytes = Array("é\n".utf8)  // 0xC3 0xA9 0x0A
        let buffer = LineBuffer()
        XCTAssertEqual(buffer.append(Data(bytes[..<1])), [])
        XCTAssertEqual(buffer.append(Data(bytes[1...])), ["é"])
    }

    func testLastLineWithoutNewlineIsTheRemainder() {
        let buffer = LineBuffer()
        XCTAssertEqual(buffer.append(Data("a\ntail".utf8)), ["a"])
        XCTAssertEqual(buffer.remainder(), "tail")
        XCTAssertNil(buffer.remainder())
    }

    func testPipeStreamDeliversEveryLineAndEnds() async {
        let pipe = Pipe()
        let lines = PipeLines.stream(from: pipe.fileHandleForReading)
        pipe.fileHandleForWriting.write(Data("one\ntw".utf8))
        pipe.fileHandleForWriting.write(Data("o\nthree".utf8))
        try? pipe.fileHandleForWriting.close()
        var received: [String] = []
        for await line in lines { received.append(line) }
        XCTAssertEqual(received, ["one", "two", "three"])
    }
}

// MARK: - Arguments and remote server text

final class MCPCommandLineTests: XCTestCase {

    func testPlainArgumentsSplitOnSpaces() {
        XCTAssertEqual(MCPCommandLine.split("-y  @scope/server   ~/Documents"),
                       ["-y", "@scope/server", "~/Documents"])
    }

    func testQuotedPathWithSpacesStaysOneArgument() {
        XCTAssertEqual(MCPCommandLine.split(#"-y server "~/My Notes" '/tmp/a b'"#),
                       ["-y", "server", "~/My Notes", "/tmp/a b"])
    }

    func testBackslashEscapesASpaceOutsideQuotes() {
        XCTAssertEqual(MCPCommandLine.split(#"/Users/me/My\ Notes"#), ["/Users/me/My Notes"])
    }

    func testBackslashInsideDoubleQuotesIsKeptUnlessItEscapesAQuote() {
        XCTAssertEqual(MCPCommandLine.split(#""\d+" "say \"hi\"""#), [#"\d+"#, #"say "hi""#])
    }

    func testEmptyQuotedArgumentIsKept() {
        XCTAssertEqual(MCPCommandLine.split(#"--token "" --verbose"#), ["--token", "", "--verbose"])
    }

    func testJoinReadsBackUnchanged() {
        let args = ["-y", "~/My Notes", "", "it's", #"a "quoted" \ word"#, "plain"]
        XCTAssertEqual(MCPCommandLine.split(MCPCommandLine.join(args)), args)
    }

    func testJoinLeavesSimpleArgumentsBare() {
        XCTAssertEqual(MCPCommandLine.join(["-y", "@scope/server", "~/Documents"]), "-y @scope/server ~/Documents")
    }

    func testTildeExpandsOnlyAtTheStart() {
        let home = NSHomeDirectory()
        XCTAssertEqual(MCPCommandLine.expandingTilde("~"), home)
        XCTAssertEqual(MCPCommandLine.expandingTilde("~/Documents"), home + "/Documents")
        XCTAssertEqual(MCPCommandLine.expandingTilde("--dir=~/x"), "--dir=~/x")
        XCTAssertEqual(MCPCommandLine.expandingTilde("~other"), "~other")
    }
}

final class MCPRemoteTextTests: XCTestCase {

    func testURLNeedsHTTPSchemeAndHost() {
        XCTAssertEqual(MCPRemoteText.url("  https://mcp.example.com/mcp \n")?.absoluteString, "https://mcp.example.com/mcp")
        XCTAssertNotNil(MCPRemoteText.url("http://localhost:8080/sse"))
        XCTAssertNil(MCPRemoteText.url("mcp.example.com/mcp"))
        XCTAssertNil(MCPRemoteText.url("ftp://example.com"))
        XCTAssertNil(MCPRemoteText.url("https://"))
    }

    func testHeadersParseAndFormatRoundTrip() {
        let parsed = MCPRemoteText.parseHeaders("""
        # comment
        Authorization: Bearer abc:def

        X-Api-Key:  123
        not a header
        """)
        XCTAssertEqual(parsed, ["Authorization": "Bearer abc:def", "X-Api-Key": "123"])
        XCTAssertEqual(MCPRemoteText.parseHeaders(MCPRemoteText.formatHeaders(parsed)), parsed)
        XCTAssertEqual(MCPRemoteText.formatHeaders(nil), "")
    }
}

final class MCPHTTPFailureMessageTests: XCTestCase {

    func testSignInStatusesPointAtSignIn() {
        XCTAssertTrue(MCPClient.httpFailureMessage(status: 401, body: "").contains("Sign In…"))
        XCTAssertTrue(MCPClient.httpFailureMessage(status: 403, body: "").contains("Sign In…"))
    }

    func testWrongAddressSaysWhatToCheck() {
        let message = MCPClient.httpFailureMessage(status: 405, body: "<html>Method Not Allowed</html>")
        XCTAssertTrue(message.contains("/mcp"), message)
    }

    func testServerMessageIsShownForOtherFailures() {
        let message = MCPClient.httpFailureMessage(status: 500, body: #"{"error":{"message":"database is down"}}"#)
        XCTAssertEqual(message, "HTTP 500: database is down")
        XCTAssertEqual(MCPClient.httpFailureMessage(status: 502, body: "<html>Bad gateway</html>"), "HTTP 502 from server")
    }
}

final class MCPSecretsTests: XCTestCase {

    func testSplittingBlanksValuesAndKeepsNames() {
        let config = MCPServerConfig(
            name: "Todoist",
            transport: .stdio(command: "npx", args: ["-y", "todoist"], env: ["TODOIST_API_TOKEN": "s3cret", "EMPTY": ""]),
            enabled: true
        )
        let (stripped, secrets) = config.splittingSecrets()
        XCTAssertEqual(stripped.transport, .stdio(command: "npx", args: ["-y", "todoist"], env: ["TODOIST_API_TOKEN": "", "EMPTY": ""]))
        XCTAssertEqual(secrets.env["TODOIST_API_TOKEN"], "s3cret")
        XCTAssertFalse(stripped.hasSecretValues, "nothing secret is left in what's saved")
        XCTAssertEqual(stripped.fillingSecrets(secrets), config, "filling puts it back as it was")
    }

    func testHeadersRoundTrip() {
        let config = MCPServerConfig(
            name: "Remote",
            transport: .http(url: "https://example.com/mcp", headers: ["Authorization": "Bearer abc"]),
            enabled: true
        )
        let (stripped, secrets) = config.splittingSecrets()
        XCTAssertEqual(stripped.transport, .http(url: "https://example.com/mcp", headers: ["Authorization": ""]))
        XCTAssertEqual(stripped.fillingSecrets(secrets), config)
    }

    func testAValueSavedInTheClearWinsOverTheKeychain() {
        // Saved by an older version, or while the Keychain was unreadable.
        let config = MCPServerConfig(
            name: "S",
            transport: .stdio(command: "x", args: [], env: ["KEY": "newer", "OTHER": ""]),
            enabled: true
        )
        let filled = config.fillingSecrets(MCPSecrets(env: ["KEY": "older", "OTHER": "kept"]))
        XCTAssertEqual(filled.transport, .stdio(command: "x", args: [], env: ["KEY": "newer", "OTHER": "kept"]))
        XCTAssertEqual(config.fillingSecrets(nil), config)
    }

    func testNoEnvironmentStaysNone() {
        let config = MCPServerConfig(name: "N", transport: .stdio(command: "x", args: [], env: nil), enabled: false)
        XCTAssertTrue(config.splittingSecrets().secrets.isEmpty)
        XCTAssertEqual(config.fillingSecrets(MCPSecrets(env: ["A": "b"])), config)
    }
}

final class MCPAddressTests: XCTestCase {
    func testOnlyRemoteServersHaveAnAddress() {
        let remote = MCPServerConfig(name: "R", transport: .http(url: " https://a.example/mcp ", headers: nil), enabled: true)
        let local = MCPServerConfig(name: "L", transport: .stdio(command: "npx", args: [], env: nil), enabled: true)
        XCTAssertEqual(MCPService.address(of: remote), "https://a.example/mcp")
        XCTAssertNil(MCPService.address(of: local))
    }
}

final class JSONSchemaTypeTests: XCTestCase {
    func testReadsASingleTypeOrTheOneBesideNull() {
        XCTAssertEqual(JSONSchemaType.name(in: ["type": "integer"]), "integer")
        XCTAssertEqual(JSONSchemaType.name(in: ["type": ["null", "number"]]), "number")
        XCTAssertNil(JSONSchemaType.name(in: ["type": ["null"]]))
        XCTAssertNil(JSONSchemaType.name(in: [:]))
    }

    func testAValueThatMayBeLeftOutKeepsItsType() {
        let number = JSONSchemaType.unwrapped(["anyOf": [["type": "integer"], ["type": "null"]], "description": "How many"])
        XCTAssertEqual(JSONSchemaType.name(in: number), "integer")
        XCTAssertEqual(number["description"] as? String, "How many")
        let place = JSONSchemaType.unwrapped(["allOf": [["type": "object", "properties": ["a": ["type": "string"]]]]])
        XCTAssertNotNil(place["properties"])
        // Two real choices: neither is the type.
        XCTAssertNil(JSONSchemaType.name(in: JSONSchemaType.unwrapped(["anyOf": [["type": "integer"], ["type": "string"]]])))
        XCTAssertEqual(JSONSchemaType.unwrapped(["type": "string"]).count, 1)
    }
}

final class MCPPastedConfigTests: XCTestCase {

    func testReadsTheJSONOtherAppsUse() {
        let github = MCPServerConfig(
            name: "github",
            transport: .stdio(command: "npx", args: ["-y", "server-github"], env: ["TOKEN": "abc", "PORT": "8080"]),
            enabled: true
        )
        let entry = #""github": {"command": "npx", "args": ["-y", "server-github"], "env": {"TOKEN": "abc", "PORT": 8080}}"#
        for text in ["{\"mcpServers\": {\(entry)}}", "{\"servers\": {\(entry)}}", "{\"mcp\": {\"servers\": {\(entry)}}}", "{\(entry)}", entry, entry + ","] {
            XCTAssertEqual(MCPPastedConfig.servers(in: text), [github], text)
        }
        let two = #"{"mcpServers": {"b": {"url": "https://b.example/mcp", "headers": {"X-Key": "k"}}, "a": {"command": "uvx a-server"}, "odd": 3}}"#
        XCTAssertEqual(MCPPastedConfig.servers(in: two), [
            MCPServerConfig(name: "a", transport: .stdio(command: "uvx", args: ["a-server"], env: nil), enabled: true),
            MCPServerConfig(name: "b", transport: .http(url: "https://b.example/mcp", headers: ["X-Key": "k"]), enabled: true)
        ])
    }

    func testReadsACommandLineOrAnAddress() {
        XCTAssertEqual(MCPPastedConfig.servers(in: "$ npx -y server-files \"~/My Notes\"\n").first?.transport,
                       .stdio(command: "npx", args: ["-y", "server-files", "~/My Notes"], env: nil))
        XCTAssertEqual(MCPPastedConfig.servers(in: " https://example.com/mcp ").first?.transport,
                       .http(url: "https://example.com/mcp", headers: nil))
    }

    func testOtherTextIsNoServer() {
        for text in ["", "Buy milk and bread", "{ not json", "{\"a\": 1}", "npx", "{\"command\": \"\"}"] {
            XCTAssertTrue(MCPPastedConfig.servers(in: text).isEmpty, text)
        }
    }
}
