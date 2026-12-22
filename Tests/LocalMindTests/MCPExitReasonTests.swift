//
//  MCPExitReasonTests.swift
//  LocalMindTests
//

import XCTest
@testable import LocalMind

final class MCPExitReasonTests: XCTestCase {
    /// As npm 10 writes it.
    func testAnOldNodeIsNamed() {
        let message = MCPExitReason.message(status: 1, stderr: [
            "npm warn EBADENGINE Unsupported engine {",
            "npm warn EBADENGINE   package: '@modelcontextprotocol/server-filesystem@2.5.0',",
            "npm warn EBADENGINE   required: { node: '>=24' },",
            "npm warn EBADENGINE   current: { node: 'v20.11.0', npm: '10.2.4' }",
            "npm warn EBADENGINE }",
            "SyntaxError: The requested module 'node:fs' does not provide an export named 'x'",
            "Node.js v20.11.0"
        ])
        XCTAssertTrue(message.hasPrefix("This server needs Node.js 24 or newer, and this Mac has 20.11.0."), message)
    }

    func testAMissingPackageIsNamed() {
        let message = MCPExitReason.message(status: 1, stderr: [
            "npm error code E404",
            "npm error 404 Not Found - GET https://registry.npmjs.org/@acme%2fnope - Not found",
            "npm error 404  '@acme/nope@*' is not in this registry.",
            "npm error A complete log of this run can be found in: /Users/x/.npm/_logs/1.log"
        ])
        XCTAssertEqual(message, "npm has no package called @acme/nope. Check its name.")
    }

    func testOtherwiseTheErrorItselfIsShown() {
        XCTAssertEqual(MCPExitReason.message(status: 1, stderr: [
            "Traceback (most recent call last):", "  File \"server.py\", line 1", "ModuleNotFoundError: No module named 'mcp'"
        ]), "Server process exited (status 1): ModuleNotFoundError: No module named 'mcp'")
        XCTAssertEqual(MCPExitReason.message(status: 1, stderr: [
            "Error: BRAVE_API_KEY is required", "    at main (index.js:3:9)", "", "Node.js v22.1.0"
        ]), "Server process exited (status 1): Error: BRAVE_API_KEY is required")
        XCTAssertEqual(MCPExitReason.message(status: 2, stderr: ["usage: server --key KEY"]),
                       "Server process exited (status 2): usage: server --key KEY")
        XCTAssertTrue(MCPExitReason.message(status: 127, stderr: []).contains("before responding"))
    }
}
