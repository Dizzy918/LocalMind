# Launch posts (drafts)

Ready-to-edit drafts for the "Launch week" section of [LAUNCH-CHECKLIST.md](LAUNCH-CHECKLIST.md).
**Don't post until the blockers there are done**: a signed and notarized `v1.0.0` release, screenshots,
the demo video and the icon. A Show HN that links to an empty Releases page gets one chance and wastes it.

Fill in the `[brackets]` once the release exists. Rewrite the drafts in your own voice. Readers on these
sites notice marketing copy and punish it.

---

## Show HN

**Title** (80 chars max):

> Show HN: LocalMind – a native macOS AI assistant for local models, no telemetry

**URL:** https://github.com/Dizzy918/LocalMind

**First comment** (post it yourself right after submitting):

> Hi HN, I'm Radoslav, a student in Sofia. LocalMind is a native Swift/SwiftUI Mac app that sits on top of
> the local model runners you already have (Ollama, LM Studio, Apple Intelligence, or any OpenAI-compatible
> server) and adds the parts I kept missing:
>
> - Chat with your documents: drop in PDFs or watch a folder; answers come back with citations. Embedding
>   and OCR happen on-device.
> - Agents you can run side by side, have debate each other, or chain into pipelines (draft → review → revise).
> - Scheduled automations ("every morning, summarize what's new in this folder"). The result shows up as an
>   unread chat.
> - MCP tools with per-call approval and an audit log, including remote servers with OAuth.
> - A global hotkey bubble, a Services menu entry, and Shortcuts actions that return the answer.
>
> There's no account and no telemetry, and there's no cloud fallback. PRIVACY.md lists every network
> connection the app can make. It's MIT-licensed.
>
> Things I'd like feedback on: [the agent surfaces overlap (agents, teams, debate, auto-routing, pipelines),
> and I'm unsure which ones earn their place]; [retrieval quality with NaturalLanguage embeddings vs.
> nomic-embed-text]. What it doesn't do yet: [be honest here, e.g. no local-network sync, macOS 15+ only].
>
> Download: [release link] · 60-second demo: [video link]

Post Tuesday–Thursday, around 15:00–16:00 Sofia time (8–9am US Eastern). Stay in the comments all day.

---

## r/LocalLLaMA

**Title:**

> I built a native macOS front-end for Ollama/LM Studio with cited document chat, agent pipelines and scheduled automations. Fully local, MIT

**Body:**

> [demo video / GIF first: drag a folder of PDFs in → ask → cited answer, with Wi-Fi off]
>
> LocalMind is a Swift/SwiftUI app (not Electron) that uses whatever backend you already run: Ollama,
> LM Studio (API-token servers included), any OpenAI-compatible endpoint, or Apple Intelligence on macOS 26.
>
> What it adds on top of the runner:
> - **Document RAG with citations**: PDFs, Word, EPUB, code, and scanned docs via on-device OCR. Embeddings
>   from Apple NaturalLanguage, or `nomic-embed-text` through Ollama.
> - **Agents**: per-agent model/backend/temperature, tool allowlists, knowledge collections. Run up to 4 in
>   parallel across different backends, make them debate, or chain them into pipelines.
> - **Automations**: scheduled prompts whose answers land as unread chats.
> - **MCP**: 27 one-click servers, per-call approval and an audit log.
> - Per-message tokens/sec and real token counts from the backend.
>
> No telemetry, no account. Every outbound connection is listed in PRIVACY.md.
>
> Repo: https://github.com/Dizzy918/LocalMind · Download: [release link]
>
> I'd especially like reports from people running [LM Studio / big-context models / many MCP servers].

Flair: "Resources" or "Other". Check the subreddit's current self-promotion rule before posting.

---

## r/macapps

**Title:**

> LocalMind: a native, private AI assistant for your Mac. Local models only, no account, free & open source

**Body:**

> [3–4 screenshots: chat with citations, agent team, menu-bar bubble, dark mode]
>
> I wanted a Mac-native way to use local AI models that felt like a real Mac app: menu bar, global hotkey,
> Services menu, Shortcuts, Spotlight, light/dark mode. LocalMind connects to Ollama, LM Studio or Apple
> Intelligence. Your chats and documents never leave your Mac.
>
> - Ask from anywhere: hotkey bubble over any app, or select text → right-click → Ask LocalMind
> - Chat with a folder of documents, with citations
> - Scheduled automations and hands-free voice mode, all on-device
>
> Free, MIT-licensed, macOS 15+. [release link]

---

## Product Hunt

Needs the icon, 4–5 gallery images (1270×760) and the video first.

- **Tagline** (60 chars max): `A private AI assistant for your Mac that never phones home`
- **Topics:** Mac, Artificial Intelligence, Open Source, Privacy
- **Maker comment:** reuse the Show HN comment above, shorter, and lead with the problem it solves.
