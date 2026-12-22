//
//  LocalNetworkAccessTests.swift
//  LocalMindTests
//

import XCTest
@testable import LocalMind

/// These run inside the app, so they ask the real question: does macOS let
/// LocalMind speak plain http to a server on the user's own network? A
/// refusal comes back at once, before anything is sent, so nothing has to be
/// listening at these addresses.
final class LocalNetworkAccessTests: XCTestCase {

    private func isRefusedAsInsecure(_ address: String) async throws -> Bool {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 2
        configuration.timeoutIntervalForResource = 2
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let url = try XCTUnwrap(URL(string: address))
        do {
            _ = try await session.data(from: url)
            return false
        } catch {
            return (error as? URLError)?.code == .appTransportSecurityRequiresSecureConnection
        }
    }

    func testServersOnTheUsersOwnNetworkAreReachable() async throws {
        for address in ["http://localhost:9", "http://127.0.0.1:9", "http://mac-studio.local:11434",
                        "http://mac-studio:11434", "http://192.168.1.20:11434", "http://10.0.0.5:1234",
                        "http://172.16.0.9:1234"] {
            let refused = try await isRefusedAsInsecure(address)
            XCTAssertFalse(refused, "\(address) was refused as insecure")
        }
    }

    func testTheInternetStillHasToBeHTTPS() async throws {
        let refused = try await isRefusedAsInsecure("http://example.com")
        XCTAssertTrue(refused)
    }

    func testWhereOllamaIs() {
        func address(_ typed: String) -> String? { OllamaAddress.url(from: typed)?.absoluteString }
        XCTAssertEqual(address("192.168.1.20"), "http://192.168.1.20:11434")
        XCTAssertEqual(address(" mac-studio.local:9000/ "), "http://mac-studio.local:9000")
        XCTAssertEqual(address("http://localhost:11434/api"), "http://localhost:11434")
        // Behind a proxy with a certificate: its port, not Ollama's.
        XCTAssertEqual(address("ollama.example.com"), "https://ollama.example.com")
        XCTAssertNil(address(""))
    }
}
