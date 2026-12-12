# Roadmap

What's planned for LocalMind, roughly in order. This is a living document — items move as reality intervenes. Have an opinion? Open an issue.

## Near term

- **v1.0.0 release** — signed and notarized, with screenshots and a demo video; see [docs/LAUNCH-CHECKLIST.md](docs/LAUNCH-CHECKLIST.md)

## Next

- **Consolidate the multi-agent surfaces** — agents, teams, debate, auto-routing, and pipelines overlap; it isn't obvious which to reach for

## Shipped

- **Faster with long histories** — chats load on every core at launch, save in the background, and search runs in parallel; knowledge-base retrieval is vectorised and off the main thread
- **Profiles that keep to themselves** — chats, projects, tags, automations, focus sessions and remembered exchanges stay with the profile that made them, and a profile can be deleted with everything it owns
- **Chip-aware model recommendation** — onboarding weighs the processor (Intel, base M-series, Pro/Max/Ultra) as well as memory
- **Pipeline step transcripts** — each step shows what it was sent, how long it took, and its output, ready to copy
- **Knowledge base collection manager** — rename, merge, ungroup or delete collections; agents and projects follow a rename
- **Signed & notarized releases**, **Sparkle auto-updates** (EdDSA-signed), **first-run onboarding**, and the **community agent & pipeline gallery**
- **Shortcuts app intents** — Ask / Search Documents / New Chat, returning results to the shortcut
- **Conversation tags** — organize loose chats without forcing them into projects
- **Usage insights** — local-only stats computed from conversations on disk: tokens/sec by model, most-used agents, generation time
- **Tool calling for Apple Intelligence** — the on-device backend can call MCP tools
- **Remote MCP servers with OAuth** — discovery, dynamic client registration, and PKCE sign-in, with tokens kept in the Keychain
- **Tools in pipelines and the quick panel** — not just in chat
- **Drag & drop conversations** into projects in the sidebar, plus a Move to Project menu

## Later

- **Split DataStore internals** — load chat lists without decoding every message, for very large histories
- **Localization** — starting with the languages contributors bring
- **Local network sync** — move your data between your own Macs without any cloud (research stage)

## Explicit non-goals

- **No cloud backend, ever.** A hosted LocalMind defeats the point.
- **No telemetry**, including "anonymous usage statistics."
- **No cross-platform port** while it would dilute the native macOS experience.
