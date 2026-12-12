//
//  ScreenshotSeedTests.swift
//  LocalMindTests
//
//  Not a test: writes the sample workspace the README and landing-page
//  screenshots are taken from, through the app's own stores so the files are
//  exactly what the app reads. Skipped unless `SCREENSHOT_SEED_DIR` is set,
//  which only scripts/screenshots.sh does (as TEST_RUNNER_SCREENSHOT_SEED_DIR).
//
//  Everything is invented. Nothing here comes from a real user's data.
//

import XCTest
@testable import LocalMind

@MainActor
final class ScreenshotSeedTests: XCTestCase {

    func testSeedScreenshotWorkspace() throws {
        guard let seedDir = ProcessInfo.processInfo.environment["SCREENSHOT_SEED_DIR"], !seedDir.isEmpty else {
            throw XCTSkip("Only runs from scripts/screenshots.sh")
        }
        let home = URL(fileURLWithPath: seedDir, isDirectory: true)
        let base = home.appendingPathComponent("Library/Application Support/LocalMind", isDirectory: true)
        try FileManager.default.createDirectory(at: base.appendingPathComponent("profiles"), withIntermediateDirectories: true)

        // The profile, written the way ProfileStore writes it.
        let profile = UserProfile(displayName: "Sam", email: "", signInMethod: .guest,
                                  createdAt: Date().addingTimeInterval(-86_400 * 40))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(profile).write(to: base.appendingPathComponent("profiles/\(profile.id.uuidString).json"))

        let defaults = try XCTUnwrap(UserDefaults(suiteName: "LocalMindScreenshotSeed-\(UUID().uuidString)"))
        defaults.set(profile.id.uuidString, forKey: "activeProfileID")
        let store = DataStore(baseDirectoryOverride: base, defaults: defaults)

        // The test store starts unseeded; the app's starter agents, as it
        // seeds them on first launch.
        for template in Agent.starterTemplates() { store.saveAgent(template) }
        let agent = { (name: String) in store.agents.first { $0.name == name } }
        let researcher = agent("Researcher")
        let coder = agent("Coder")

        let work = Project(name: "Work", emoji: "💼", agentID: researcher?.id, profileID: profile.id)
        let thesis = Project(name: "Thesis", emoji: "🎓", profileID: profile.id)
        store.saveProject(work)
        store.saveProject(thesis)

        let now = Date()
        func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }

        func answer(_ text: String, at date: Date, agent: Agent? = nil, model: String = "qwen3:8b",
                    seconds: Double, tps: Double, tokens: Int, reasoning: String? = nil,
                    sources: [MessageSource]? = nil) -> ChatMessage {
            var m = ChatMessage(role: .assistant, content: text, timestamp: date)
            m.agentName = agent?.name
            m.agentEmoji = agent?.emoji
            m.modelUsed = model
            m.generationSeconds = seconds
            m.tokensPerSecond = tps
            m.completionTokens = tokens
            m.promptTokens = tokens * 4
            m.reasoning = reasoning
            m.sources = sources
            return m
        }

        func chat(_ title: String, _ emoji: String, _ messages: [ChatMessage], updated: Date,
                  project: Project? = nil, agent: Agent? = nil, pinned: Bool = false,
                  tags: [String] = []) -> Conversation {
            var c = Conversation(title: title, messages: messages, emoji: emoji, isPinned: pinned)
            c.projectID = project?.id
            c.agentID = agent?.id
            c.profileID = profile.id
            c.tags = tags
            c.updatedAt = updated
            return c
        }

        // The hero: a cited answer from the knowledge base.
        let report = chat("Q3 report: biggest risks", "📊", [
            ChatMessage(role: .user,
                        content: "What are the biggest risks in the Q3 board report, and what does it say about mitigating them?",
                        timestamp: ago(6)),
            answer("""
            The report names **three risks**, ranked by its own heat map:

            1. **Supplier concentration.** Two vendors supply 71% of components, and one has a single factory.
            2. **Mid-market churn.** Net revenue retention fell from 112% to 104% after the price change.
            3. **Hiring behind plan.** 38 of 52 engineers hired, which pushes the migration into Q2.

            **What the board approved:** qualifying a third supplier by February with eight weeks of safety stock, early-renewal pricing for mid-market accounts, and two contract teams for the migration.
            """, at: ago(5.8), agent: researcher, seconds: 5.3, tps: 41.6, tokens: 186,
                   reasoning: "The user wants risks and mitigations. The risk register is on page 14; mitigations are in the board resolutions on page 22. Rank by the report's own heat map.",
                   sources: [
                    MessageSource(documentName: "Q3-board-report.pdf", snippet: "Two suppliers account for 71% of component volume; Vendor B operates a single facility…"),
                    MessageSource(documentName: "Q3-board-report.pdf", snippet: "Net revenue retention declined to 104% (Q2: 112%), concentrated in accounts below 50 seats…"),
                    MessageSource(documentName: "Board-resolutions-Oct.docx", snippet: "Resolved: qualify a third supplier no later than February; maintain eight weeks of safety stock…")
                   ])
        ], updated: ago(5.8), project: work, agent: researcher, pinned: true)

        let sync = chat("Refactor the sync engine", "💻", [
            ChatMessage(role: .user, content: "How do I add backoff to my retry loop?", timestamp: ago(52)),
            answer("""
            Use **exponential backoff with full jitter**, so failed clients don't retry in lockstep:

            ```swift
            func retry<T>(_ op: () async throws -> T)
                async throws -> T {
                var cap = 0.25, attempt = 1
                while true {
                    do { return try await op() }
                    catch where attempt < 5 {
                        let wait = Double.random(in: 0...cap)
                        try await Task.sleep(for: .seconds(wait))
                        cap = min(cap * 2, 30); attempt += 1
                    }
                }
            }
            ```
            """, at: ago(51), agent: coder, model: "qwen2.5-coder:14b", seconds: 6.8, tps: 28.4, tokens: 193)
        ], updated: ago(51), project: work, agent: coder)

        let lisbon = chat("Lisbon, 4 days in March", "✈️", [
            ChatMessage(role: .user, content: "Plan four relaxed days in Lisbon. We like food markets and walking, not museums.", timestamp: ago(60 * 20)),
            answer("Day 1: Alfama on foot, ending at Miradouro de Santa Luzia for sunset…", at: ago(60 * 20 - 1), seconds: 6.1, tps: 44.0, tokens: 268)
        ], updated: ago(60 * 20), tags: ["travel"])

        let others: [Conversation] = [
            chat("What's new in my documents", "🗂️", [
                ChatMessage(role: .user, content: "Summarize what changed in my documents since yesterday.", timestamp: ago(60 * 9)),
                answer("Two documents were added and one was updated…", at: ago(60 * 9 - 1), seconds: 5.0, tps: 43.1, tokens: 216)
            ], updated: ago(60 * 9)),
            chat("Literature review outline", "📚", [
                ChatMessage(role: .user, content: "Outline a literature review on gait analysis from monocular video.", timestamp: ago(60 * 26)),
                answer("1. Pose estimation for running…", at: ago(60 * 26 - 1), seconds: 8.0, tps: 39.2, tokens: 314)
            ], updated: ago(60 * 26), project: thesis),
            chat("Rust lifetimes, simply", "🦀", [
                ChatMessage(role: .user, content: "Explain lifetimes like I know Swift.", timestamp: ago(60 * 30)),
                answer("Think of a lifetime as the scope a borrow is valid for…", at: ago(60 * 30 - 1), seconds: 4.4, tps: 45.5, tokens: 200)
            ], updated: ago(60 * 30)),
            chat("Cover letter draft", "✉️", [
                ChatMessage(role: .user, content: "Tighten this cover letter to under 250 words.", timestamp: ago(60 * 50)),
                answer("Here's a tighter version…", at: ago(60 * 50 - 1), seconds: 3.9, tps: 46.0, tokens: 180)
            ], updated: ago(60 * 50), tags: ["career"]),
            chat("Sourdough schedule for Saturday", "🍞", [
                ChatMessage(role: .user, content: "I want bread by 6 pm Saturday. When do I feed the starter?", timestamp: ago(60 * 75)),
                answer("Feed it Friday at 9 pm…", at: ago(60 * 75 - 1), seconds: 3.1, tps: 47.2, tokens: 146)
            ], updated: ago(60 * 75))
        ]

        for c in [report, sync, lisbon] + others { store.saveConversation(c) }
        DataStore.waitForPendingSaves()

        // What scripts/screenshots.sh needs to point the app at.
        let manifest: [String: Any] = [
            "profileID": profile.id.uuidString,
            "openTabs": [report.id.uuidString, sync.id.uuidString, lisbon.id.uuidString],
            "activeTab": report.id.uuidString,
            "codeChat": sync.id.uuidString
        ]
        try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
            .write(to: home.appendingPathComponent("seed.json"))
    }
}
