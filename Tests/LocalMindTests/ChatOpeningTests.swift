import AppKit
import SwiftUI
import XCTest
@testable import LocalMind

/// How long a click on a chat takes until it's drawn.
@MainActor
final class ChatOpeningTests: XCTestCase {
    private static let answer = """
    ## Pressure first

    Most of the loss came from **9 kilometres** of the network, where the night pressure rose above `8 bar`. The steps, in order:

    1. Put sensors in the manholes and *listen* for a winter
    2. Fit two valves
    3. Only then replace pipes

    | Year | Loss | Breaks |
    |---|---:|---:|
    | 2019 | 61% | 214 |
    | 2023 | 24% | 97 |

    ```python
    def loss(pumped, sold):
        # in percent
        return round((pumped - sold) / pumped * 100, 1)
    ```

    The lesson is dull: measure first, and spend where it shows.
    """

    private func open(_ count: Int) throws -> Double {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ChatOpening-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = DataStore(baseDirectoryOverride: folder)
        let suite = "ChatOpening-\(UUID().uuidString)"
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let manager = AIServiceManager(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        manager.setServiceForTesting(OpenAICompatibleService(baseURL: URL(string: "http://localhost:9")!, model: "none"))
        let generation = ChatGenerationService(dataStore: store, aiManager: manager)
        // Each its own words, so nothing is drawn from what's kept.
        let chat = Conversation(title: "Long", messages: (0..<count).map { index in
            ChatMessage(role: index % 2 == 0 ? .user : .assistant, content: index % 2 == 0 ? "Question \(index)-\(UUID())" : "\(index) \(UUID())\n\n" + Self.answer)
        })
        store.saveConversation(chat)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1_000, height: 800), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let start = Date()
        window.contentView = NSHostingView(rootView: ChatView(
            aiManager: manager, dataStore: store, generationService: generation, conversation: .constant(chat)
        ))
        window.layoutIfNeeded()
        window.contentView?.displayIfNeeded()
        // What's put off to the next turns of the run loop: where the chat
        // is scrolled to, and what's measured first.
        for _ in 0..<3 { RunLoop.main.run(until: Date().addingTimeInterval(0.001)) }
        window.layoutIfNeeded()
        window.contentView?.displayIfNeeded()
        return Date().timeIntervalSince(start)
    }

    func testALongChatOpensAsQuicklyAsAShortOne() throws {
        _ = try open(4)
        let times = try [10, 60, 400].map { count in (count, try (0..<3).map { _ in try open(count) }.min() ?? 0) }
        print("CHAT-OPENING " + times.map { "\($0.0): \(Int($0.1 * 1_000)) ms" }.joined(separator: ", "))
        XCTAssertLessThan(times[2].1, times[1].1 * 3 + 0.2)
    }
}
