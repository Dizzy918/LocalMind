# LocalMind Tests

Unit tests for LocalMind's core logic, using Apple's [XCTest framework](https://developer.apple.com/documentation/xctest).

## Setup

The `LocalMindTests` target is already committed to `project.pbxproj` and wired into the `LocalMind` scheme — no manual setup needed. Open the project and press **⌘U**, or use the command line below. CI runs the suite on every push via the `test` job in `.github/workflows/build.yml`.

## Running

```bash
xcodebuild test \
  -project LocalMind.xcodeproj \
  -scheme LocalMind \
  -destination 'platform=macOS'
```

## Test Files

| File | Coverage |
|------|----------|
| `ConversationTests.swift` | Conversation model, title generation, codable round-trips, graceful fallback for unknown tool types |
| `DataStoreTests.swift` | Save, retrieve, delete, search across titles and message content, multi-word search, sorting |
| `AIServiceErrorTests.swift` | All error cases have user-facing descriptions and actionable recovery suggestions |
| `NewConversationSendTests.swift` | Regression guard for the new-conversation send race — every binding mutation in `sendMessage()` is observable on the next read |
| `ImportedMemoryTests.swift` | Cross-AI memory import parser tolerates markdown fences, leading prose, and other messy shapes |
| `MCPHelpersTests.swift` | Pure-function MCP plumbing — slug formatter, saved-config migrator, executable resolver, SSE event splitter |
| `EmbeddingTests.swift` | Retrieval math — cosine similarity edge cases and the document chunker (paragraph packing, hard-splitting) |
| `StressTests.swift` | Races and load without a live model — health-poll ticks driven directly, 60 concurrent generations, cancelled MCP approvals, failed-write durability, vision and model-selection detection |

## UI Smoke Tests

`LocalMindUITests/LocalMindUITests.swift` launches the real app, signed in as a guest and past the first-run wizard, and clicks through the main screens: the first-run wizard, the welcome screen, typing in the message field, the Agent Team sheet, every Settings tab and the Focus Timer window. One more sends a message and waits for the answer, against `scripts/fake-model-server.py`, a stand-in for LM Studio that replies with a fixed sentence; it's skipped unless the server is running and `TEST_RUNNER_LOCALMIND_FAKE_MODEL=1` is set. CI runs them all in the `ui-tests` job, which also launches the built app the ordinary way and checks that it opens a window.

```bash
xcodebuild test \
  -project LocalMind.xcodeproj \
  -scheme LocalMind \
  -destination 'platform=macOS' \
  -only-testing:LocalMindUITests
```

With the message test, quit LM Studio first: the server takes its port. The test points the app at the server for its own launch only, so the backend you've chosen stays as it was.

```bash
scripts/fake-model-server.py &
TEST_RUNNER_LOCALMIND_FAKE_MODEL=1 xcodebuild test -project LocalMind.xcodeproj -scheme LocalMind -destination 'platform=macOS' -only-testing:LocalMindUITests
```

The first run asks for permission to control the app (Accessibility).

## Adding New Tests

1. Add a new `.swift` file under `Tests/LocalMindTests/`. The folder is synchronized with the target, so Xcode picks it up without being told.
2. `import XCTest` and `@testable import LocalMind`.
3. Naming: `[Subject]Tests.swift`.

## What's NOT Tested

Manual testing required for:

- Live AI streaming responses
- File system migrations between LocalAIHelper → LocalMind
- Voice recognition / speech synthesis
- macOS UI behavior beyond the smoke tests (sidebar, window state, hotkeys)
