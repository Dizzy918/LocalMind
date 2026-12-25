# LocalMind

**The private AI assistant that reads your documents, remembers your conversations, and works while you sleep — without your data ever leaving your Mac.**

![macOS](https://img.shields.io/badge/macOS-15%2B-black?logo=apple)
![Swift](https://img.shields.io/badge/Swift-6-orange?logo=swift)
![License](https://img.shields.io/badge/License-MIT-blue)
[![Build](https://github.com/Dizzy918/LocalMind/actions/workflows/build.yml/badge.svg)](https://github.com/Dizzy918/LocalMind/actions/workflows/build.yml)

[**Download**](https://github.com/Dizzy918/LocalMind/releases) · [Privacy](PRIVACY.md) · [Roadmap](ROADMAP.md) · [Changelog](CHANGELOG.md) · [vs. Alternatives](docs/COMPARISON.md) · [Community Packs](community/)

## Why LocalMind

Plenty of apps run AI models on a Mac. LocalMind is what goes **on top** of them: a native assistant layer that makes local models genuinely useful.

- 📚 **Chat with your documents** — drop in PDFs or watch a whole folder; answers come back with **citations**, OCR included, embedded entirely on-device
- 🤖 **Agents, teams & debate** — reusable specialist personas that can answer in parallel, critique each other over rounds, and chain into pipelines (draft → review → revise)
- ⏰ **Automations** — *"every morning at 9, summarize what's new in my documents"* — results arrive as unread conversations
- 🧠 **Cross-chat memory** — opt-in recall of your past conversations, searched locally
- 🃏 **Study** — flashcards and quizzes from a topic, an answer or a document, back just before you'd forget them
- 🎙️ **Hands-free voice mode** — speak, pause, hear the answer, repeat — recognition and speech are all on-device
- ⌨️ **Ask from anywhere** — a global hotkey summons a floating bubble over any app; the Services menu sends selected text to a chat, or corrects it in place

It's a native Swift/SwiftUI app (no Electron), MIT-licensed, with **no telemetry, no account, and no cloud fallback** — every network connection the app can make is documented in [PRIVACY.md](PRIVACY.md). It works with the backends you already have: **Ollama, LM Studio, Apple Intelligence, or any OpenAI-compatible server**.

## Full feature list

<details>
<summary><strong>Expand — everything LocalMind does</strong></summary>


- **Multiple AI Backends** — Apple Intelligence, Ollama, LM Studio, and any OpenAI-compatible server
- **Auto-detection** — automatically discovers running AI servers and connects
- **Modern Chat UI** — centered content column, suggestion chips, hover actions, markdown rendering
- **What LocalMind Can Do** — a page of the best things to try, each with a button that starts it, from a new chat or the Help menu
- **Go to Anything** — ⌘K finds a chat, a project, a tool or a command as you type, or starts a chat with what you typed
- **Your Colors** — eight accent colors, a light and a dark look, and a black background for dark mode (Settings → General)
- **A Page Beside the Chat** — **More** → **Edit Beside the Chat** opens an answer as a page to write on: change it by hand, or ask for a change to all of it or to what's selected, and take any change back
- **Charts** — **Show as Chart** under a table in an answer draws its numbers, to copy as a picture
- **Bookmarks and Follow-ups** — keep the answers worth finding again (⇧⌘B lists them), and pick from questions to go on with under each answer
- **Study** — the model makes flashcards from a topic, an answer or a document (⇧⌘Y); cards come back after longer and longer waits as you learn them, and a quiz checks what stuck
- **Message Editing** — edit past user messages to fork the conversation from that point, or rewrite an answer to steer what comes next
- **Two Layouts** — Classic (sidebar and chat) or Tabbed (tabs you drag into order, with the sidebar as a drawer), in Settings → General; any chat can open in a window of its own
- **Readable at Any Size** — View → Bigger Text (⌘+) and Smaller Text (⌘−) size conversations from 11 to 24 points
- **Regenerate Responses** — get a different answer with one click; **More** → **Regenerate As** under an answer for a shorter, more detailed or simpler one, or one from another model
- **Pin & Archive** — pin important conversations to the top, archive old ones, from the sidebar or the Chat menu; ⌘-click or ⇧-click several chats to delete, archive, tag or move them together; the list is grouped by Today, Yesterday, Previous 7 Days and so on, a deleted chat (from the sidebar or Chat → Delete…) can be brought back with Undo, and archived chats can be cleared out together
- **Multi-format Export** — Word, Markdown, JSON, HTML, plain text, or PDF on pages of your paper size, or Share to Mail, Messages and Notes; every chat at once as JSON or as a folder of Markdown files; **More** → **Save As** under an answer for a Word, PDF or Markdown file of it alone; **Copy as Plain Text** takes one answer, or a whole chat, without its Markdown, for Mail or a web form
- **Keep Typing** — send the next message while an answer is still being written: it waits above the message box, where it can be edited or taken off, and goes when the answer is done
- **Temporary Chats** — a chat that is never written to disk or remembered and is gone when you quit, unless you choose Keep This Chat
- **Back Up and Move** — everything in one file, settings included, and back from it on this Mac or a new one; every day or week by itself, if you like (Settings → Data)
- **Bring Your Chats Along** — import your history with File → Import Chats…: the zip ChatGPT or Claude sends when you ask for your data, an Open WebUI export, or in one click the chats LM Studio keeps on your Mac
- **Profiles** — more than one person can use LocalMind on a Mac, each with their own chats, projects, tags, automations, focus sessions and Personal Context; a profile can be deleted with its chats, projects, automations and focus sessions from Settings → Profile or the sign-in screen
- **Token Counter** — approximate token count shown per conversation, in orange once the chat outgrows the context window
- **Voice Input** — speech-to-text with live waveform visualization and auto-punctuation
- **Text-to-Speech** — read AI responses aloud, from the first sentence on while the rest is still being written, in the voice and at the speed you pick
- **Vision** — drag & drop or paste images for analysis, up to six to a message, or pick any window or screen to send a picture of it (requires a model that reads them, like Gemma 3)
- **File Attachments** — right-click a file in the Finder → Open With → LocalMind, drop it on the Dock icon, or drop PDFs, Office, Pages, Numbers, Keynote and OpenDocument files, spreadsheets, emails, calendars, contacts, subtitles, notebooks, text files and zip archives directly into the chat, or a link from your browser to attach the page. Type or paste an address in a message and **Read This Page** does the same. They wait as chips above the message box and show folded in the chat; a file longer than the model reads at once can be read to its end part by part (**Read All of It**), or go into the knowledge base with one click
- **To-dos to Reminders** — **More** → **Add to Reminders…** under an answer picks out what has to be done, with dates, and puts what you tick in the Reminders app
- **Reports** (⌥⌘E) — several pages on a subject: a plan first, then a section at a time, each looked up in your documents (or one group of them) and with its sources, to save as Word or PDF
- **Code that runs** — **Run** on a JavaScript block shows what it prints; and a model you allow to works out sums, dates and the tables you attach with a short program, shut off from your files and the internet
- **Today** (⌥⌘Y) — your calendar, reminders and plans for the day, summed up by your model; and once connected, any chat answers “What do I have on Friday?”
- **Plans** (⌥⌘S) — a goal as steps with a day for each, to tick off, break down and catch up on; the next one waits in every new chat
- **Mini Apps** (⌥⌘U) — say what a small app should do and your model makes it: a timer, a tracker, a game. It runs offline, keeps what you put in it, and changes when you ask
- **Write** (⌥⌘K) — an email, a reply, a letter, a post or a speech from a few words of what it has to say, in your tone and language, then on to Mail
- **Practice** — a job interview, a difficult talk, an oral exam or a new language, with your model on the other side, hints when you’re stuck, and honest feedback after
- **Proofread** (⌥⌘G) — mistakes in a text or file underlined, each change beside it to take or leave, with the reason if you ask; or have it clearer, shorter, more formal or friendlier
- **Translate** (⌥⌘L) — a window for any text or file, from a line to a book: the original on the left, the translation on the right, in 40-odd languages, formal or informal
- **Questions in this chat** — a list in the header of a long chat, to go back to any of its questions
- **Compare Documents** — two versions of a contract, a paper or any other file, whatever the format: every sentence added, removed or reworded, worked out exactly, and **Explain the Changes** has the model say what they mean
- **Studio** — one button in the sidebar for everything made in a place of its own: notes, reader, mind maps, tables, podcasts, slides, reports, study cards, translations
- **Slides** (⌥⌘P) — a presentation from a topic, an answer or a document, to show from LocalMind or save for PowerPoint, Keynote or as a PDF
- **Notes** (⌥⌘J) — your own notes, with your model at hand to go on, rewrite or begin one; chats can answer from the ones you choose, and say which
- **Reader** (⌥⌘O) — books, papers and web articles to read in the app: find any word (⌘F), have a passage explained or translated, highlight it, ask without spoilers, have it read aloud, and be reminded of the story so far
- **Tables** (⌥⌘B) — ask a spreadsheet or bank statement in your own words; the model says what to look up, the app does the sums exactly and draws them
- **Mind maps** (⌥⌘I) — a subject, an answer or a document drawn as branches; go deeper into any of them, ask about it, add your own, and save the map as a picture
- **Podcasts** (⌥⌘A) — two voices talk through a subject, an answer or a document, made and spoken on this Mac; follow the words as they’re said, or save the sound
- **Record a meeting** (⌥⌘R) — it's written down on your Mac and written up in a new chat: the main points, what was decided, and who does what (macOS 26; it hears what the microphone hears)
- **Recordings** — attach a voice memo, a meeting or a video and ask about it; it's written down on your Mac, with times (macOS 26, in the languages macOS recognizes)
- **Chat with Your Documents** — add PDFs, Word, PowerPoint, Excel, Pages, Numbers, Keynote, OpenDocument, EPUB, FictionBook, Kindle books without a lock, HTML, RTF, emails and exported mailboxes, Evernote notebooks, Notion exports, WhatsApp and Telegram chats, bank files (OFX, QIF, camt.053, MT940), calendars, contacts, subtitles, Jupyter notebooks, source code, images and web pages to a local knowledge base; relevant passages are retrieved, **cited**, and grounded into answers. Click a source to read the passage; for a PDF it names the page and opens it there, with the passage marked. Scanned PDFs and images are read with on-device OCR (Vision). Embeds on-device via Apple's NaturalLanguage by default, or via Ollama's `nomic-embed-text` for higher-quality retrieval — nothing is uploaded. A file changed after it was added is read again. **Show Text** on a document shows what was read in it, to check a scan or a saved page
- **Exact Figures** — sums, percentages, unit conversions, days between dates, the time elsewhere and the totals of a spreadsheet's columns are worked out by LocalMind and handed to the model, so they're right even with a small one, in some twenty languages
- **Agents** — create reusable AI personas, each with its own instructions, pinned backend & model, creativity level, and tool/knowledge-base access; assign one per conversation. Ships with starter agents (Researcher, Coder, Writer, Critic)
- **Projects** — group conversations into workspaces that carry defaults: a project picks the agent, the files its chats answer from, and standing context every chat inside inherits
- **Agent Pipelines** — chain agents into reusable workflows (Writer drafts → Critic reviews → Writer revises); each step transforms the previous step's output, shows what it was sent and how long it took, and the run saves as a conversation
- **Automations** — schedule a prompt to run daily, on weekdays, on the days of the week you pick, once a month or once on a day you choose; the answer arrives as an unread conversation ("every morning, summarize what's new in my documents"); name a web page or a news feed in it and it reads what's there that day; or pick Run on a Schedule… in the menu of something you asked in a chat; each profile has its own; **Open LocalMind at login** keeps them going after a restart
- **Agent Team** — send one prompt, with files if you like, to up to 4 agents at once and watch them answer in parallel, side by side — even across different backends (Ollama next to Apple Intelligence); then synthesize their answers into one, or continue any answer as a normal chat
- **Auto-Routing** — flip a conversation to "Auto" and each message is classified and routed to the best-fitting agent; every answer is labeled with the agent and model that produced it
- **Debate Mode** — after a team run, agents read each other's answers, critique them, and revise over multiple rounds; an impartial moderator can declare a winner
- **Background Generation** — switching conversations no longer cancels an answer; chats generate in parallel, with a spinner in the sidebar while streaming and an unread dot when a reply finished elsewhere (kept across relaunches, cleared all at once with Chat → Mark All as Read); answers that land while you're in another app are counted on the Dock icon, with an optional notification that opens the chat
- **Visible Reasoning** — thinking models' chain-of-thought streams into a collapsed 💭 disclosure instead of being discarded, with a live "Thinking…" state
- **Smart Context** — messages are selected by token budget (not just count), and a rolling summary keeps the gist of older messages in context on long conversations
- **Cross-Chat Memory** — opt-in recall of relevant exchanges from your other conversations, searched entirely on-device; say “Remember that I'm vegetarian” and one click has every chat know it
- **In-App Model Manager** — pull Ollama models with a progress bar, update or delete them, see which are in memory and free it, and browse any backend's catalogue without touching a terminal (Settings → Providers)
- **Hands-Free Voice Mode** — a full spoken conversation loop: talk, pause, and the answer is read back to you, then it listens again — all on-device
- **Automation** — Shortcuts actions that return the answer to your workflow (plain text if you like), ask about files (a Quick Action in the Finder that summarizes a PDF, say), open a chat by name, search your documents or add files and web pages to them, plus `localmind://ask?prompt=…&agent=Coder` for scripts and other apps (`tool=` and `project=` work too; add `&id=` and a chat's id, from Copy Link, to ask in that chat)
- **Ask LocalMind Anywhere** — select text in any Mac app and right-click → Services → "Ask LocalMind" to send it straight to a chat, or "Summarize with LocalMind" to get a summary; the second works on files in the Finder too
- **Floating Bubble** — a global hotkey opens a small window over any app that answers like the main window does, with agents, memory and context, and keeps generating after you dismiss it; Insert (⌘↩) puts the answer where you were typing
- **Knowledge Collections** — group documents into named sets and point each agent at just the collections it needs; rename, merge or remove them from the Collections menu
- **Watched Folders** — point the knowledge base at a folder and its files are indexed and kept in sync automatically as they change on disk
- **Rich Answers** — headings, lists, tables, quotes and syntax-highlighted code blocks render as formatted text in chats, the quick panel and exports
- **Diagrams** — Mermaid flowcharts, sequence diagrams, charts and mind maps are drawn in the chat, on your Mac; double-click one to open it larger, or copy or save it
- **Page Preview** — HTML pages and SVG drawings a model writes open running in a window of their own, kept offline unless you let them load things
- **Per-Message Stats** — every answer shows the model, tokens/sec, and generation time
- **Agent Import/Export** — share agent packs as JSON files (Settings → Agents)
- **Per-Agent Tool Allowlists** — limit an agent to specific MCP tools, or disable tools for it entirely; pre-approved tools also work in team runs
- **Per-Conversation Model & Temperature** — pin a specific model or creativity level for one chat without changing your global default
- **Compare Models Side-by-Side** — regenerate any answer with another model and keep the one you prefer
- **Conversation Branches** — editing or regenerating saves the previous version so you can restore it; **New Chat from Here** on an answer, or **Duplicate** on a chat, copies the conversation so you can take it another way; **Quote in Reply** puts a message, or just the words selected in it (⇧⌘R), in the message box as a quote, and **Edit Answer** rewrites an answer, keeping the model's own as an earlier version
- **Tool-Call Approval & Audit** — approve each MCP tool call before it runs and review a log of what the AI did
- **Full-Text Search** — multi-word search across all conversation content, not just titles
- **Find in Conversation** — ⌘F inside any chat jumps between matches with the active one spotlighted; a chat opened from the sidebar's search results starts on the words you searched for
- **Prompt Library** — save prompts you reuse and insert them from the input bar's book button, or type `/` and part of a name; blanks like `{{language}}` are filled in by typing, Tab goes to the next
- **MCP Server Catalog** — 27 one-click servers across files, dev, web, productivity, communication, and Apple apps: filesystem, Git, GitHub, PostgreSQL, SQLite, Kubernetes, web fetch, DuckDuckGo & Brave search, browser automation (Playwright), YouTube transcripts, Google Maps, **Gmail, Google Calendar, Google Drive, Notion, Slack, Todoist**, **Apple Suite (Mail/Messages/Calendar/Reminders/Contacts), Apple Reminders, Apple Shortcuts, AppleScript, Apple Notes**, Obsidian vaults, memory, sequential thinking, and time. You supply your own API keys/OAuth — nothing is brokered through a cloud
- **Servers That Ask and Show** — a tool can ask you something while it runs, in a small form or on a web page; pictures it returns, such as screenshots, show in the chat; and the prompts a server offers come up under `/`
- **Custom & Remote MCP Servers** — add any server as a command on your Mac or as a URL; remote servers that use the MCP authorization spec are signed in to from the server's menu (OAuth with PKCE, tokens in the Keychain), with a client ID of your own where the service needs one; keys in a server's environment or headers are kept in the Keychain too
- **Stop All** — when several chats are generating at once, the sidebar shows a count with a one-click kill switch
- **Custom Tools** — create reusable AI tools with instructions of their own; Settings → Tools has a few to start from
- **Menu Bar App** — quick access from the menu bar without switching windows
- **Global Hotkey** — summon a floating bubble window from anywhere
- **Focus Timer** — Pomodoro-style focus sessions in their own window (Window → Focus Timer, ⇧⌘F) that keep running when it's closed, with pauses, breaks and the minutes left in the menu bar
- **Draft Recovery** — unsent messages are auto-saved and restored
- **Conversation Compression** — large conversations are automatically gzip-compressed on disk
- **Memory Pressure Monitoring** — pauses background polling and notifies you when system memory is low
- **Dark & Light Mode** — follow macOS or pick one, with a one-click toggle
- **Fully Private** — everything runs locally, data stored in `~/Library/Application Support/LocalMind/`

</details>

## Screenshots

<!-- Drop your own screenshots into docs/images/ and reference them here, e.g.:
     ![Chat](docs/images/chat.png)
     ![Agent Team](docs/images/agent-team.png)
     Screenshots aren't committed automatically — a full-screen capture would
     include whatever else is on your desktop. -->

_Add screenshots to `docs/images/` and link them here._

## Requirements

- **To run:** macOS 15 (Sequoia) or later. The Apple Intelligence backend additionally requires macOS 26+ on supported hardware; every other backend works on macOS 15+.
- **To build from source:** full **Xcode 26 or later** (download from the App Store). The Apple Intelligence backend builds against the Foundation Models SDK introduced in Xcode 26.
- One of the following AI backends:
  - [Ollama](https://ollama.com) (recommended)
  - [LM Studio](https://lmstudio.ai)
  - Any OpenAI-compatible local server
  - Apple Intelligence (on supported hardware)

## Getting Started

### 1. Clone the repository

```bash
git clone https://github.com/Dizzy918/LocalMind.git
cd LocalMind
```

### 2. Build and Run

**Option A: Using Xcode (GUI)**

```bash
open LocalMind.xcodeproj
```

Select the **LocalMind** scheme, choose **My Mac** as the destination, and hit `Cmd + R`.

**Option B: Using Command Line**

```bash
# Build the app
xcodebuild -project LocalMind.xcodeproj -scheme LocalMind -configuration Debug -destination 'platform=macOS' build
```

`xcodebuild` builds but doesn't launch the app — open the resulting `LocalMind.app` from `~/Library/Developer/Xcode/DerivedData/`, or just use Option A to build and run from Xcode.

The one external dependency is [Sparkle](https://sparkle-project.org), for software updates; Xcode fetches it on the first build. [Mermaid](https://mermaid.js.org), which draws diagrams, is included as one file in `LocalMind/Resources`. Everything else uses Apple's frameworks.

### 3. Set up an AI backend

The app will auto-detect any running local AI server. Pick whichever fits your needs:

#### Option A: Ollama (recommended for most users)

Best for: easy setup, wide model selection, terminal-friendly.

```bash
# Install Ollama
brew install ollama

# Start the server (leave running in a background terminal)
ollama serve

# Pull a model (in another terminal)
ollama pull qwen3.5:9b
```

**Ollama on another computer?** Turn on *Expose Ollama to the network* in its settings there, then type that computer's address in Settings → Providers → Ollama Settings.

**Recommended models by use case:**

| Use case | Model | Size | Notes |
|----------|-------|------|-------|
| General chat (balanced) | `qwen3.5:9b` | ~7 GB | Default. Good at most tasks, reads images, uses tools |
| Faster, smaller | `qwen3.5:4b` | ~4 GB | Quick on lower-end Macs |
| Coding | `qwen2.5-coder:7b` | ~4.5 GB | Specifically tuned for code |
| More capable | `gemma4:12b` | ~8 GB | Slower, for 24 GB+ RAM |
| Highest quality | `qwen3.6:35b` | ~23 GB | Needs a Pro, Max or Ultra chip with 48 GB+ RAM |

Hardware guidance:
- **8 GB RAM**: stick to 3B–4B models (`qwen3.5:4b`, `llama3.2:3b`)
- **16 GB RAM**: 7B–9B models work comfortably
- **32 GB RAM**: can run 14B–20B models
- **64 GB+ RAM**: 32B–70B models become viable

#### Option B: LM Studio (GUI alternative)

Best for: model discovery via a UI, easy switching between models.

1. Download from [lmstudio.ai](https://lmstudio.ai)
2. Search and download a model (e.g. `Llama 3.1 8B Instruct`)
3. Go to the **Developer** tab (**Local Server** in older versions) → load your model → click **Start Server**
4. LocalMind will auto-detect it on `http://localhost:1234`

**Using LM Studio Bionic?** Bionic is LM Studio's agent app and runs local models through LM Studio, so LocalMind connects to the same LM Studio server: keep LM Studio running with its server started. If you turned on **Require authentication** in LM Studio's server settings, create an API token on its Developer page and paste it into LocalMind's **Settings → Providers → OpenAI-Compatible Server → API token**.

#### Option C: Apple Intelligence (zero setup)

Best for: Apple Silicon Macs with macOS 26+, when you want something that just works.

- No installation needed — uses the on-device Foundation Models
- Lower quality than 7B+ Ollama models, but instant and battery-friendly
- Requires Apple Intelligence to be enabled in System Settings

#### Option D: Any OpenAI-compatible server

LocalMind speaks the OpenAI API spec, so it works with:
- [Jan](https://jan.ai)
- [Text Generation WebUI](https://github.com/oobabooga/text-generation-webui)
- [llama.cpp server](https://github.com/ggerganov/llama.cpp)
- vLLM, llamafile, koboldcpp, etc.

Point LocalMind at the server's base URL in Settings → Providers.

### Vision (Image Analysis) Setup

To analyze images, you need a vision-capable model. The ones recommended above all are, apart from the coding one:

```bash
ollama pull qwen3.5:9b
# or, on a Mac with less memory:
ollama pull qwen3.5:4b
```

Then in LocalMind:
1. Click the sidebar model picker, select it
2. Drag an image into the chat (or paste with `Cmd + V`)
3. Ask a question about the image

### Performance Tips

- **First message takes 10-30 seconds** while the model loads into RAM. Subsequent messages are instant.
- LocalMind keeps Ollama models loaded for **1 hour** after the last message to avoid reload latency
- For best speed, close other RAM-heavy apps (Chrome, Docker) before chatting
- M-series Macs are dramatically faster than Intel Macs due to unified memory architecture

Once a backend is running, LocalMind will detect it automatically and show a green status indicator in the sidebar.

## Project Structure

```
LocalMind/
├── LocalMindApp.swift          # App entry point, window setup, menu bar
├── ContentView.swift           # Main layout (sidebar + chat)
├── Models/
│   ├── ChatMessage.swift       # Message model with image/file/reasoning support
│   ├── Conversation.swift      # Conversation model with emoji/title/project
│   ├── Arithmetic.swift        # Sums in a message, worked out for the model
│   ├── DateSums.swift          # Days until, between and after dates
│   ├── MonthNames.swift        # The months in other languages
│   ├── UnitSums.swift          # Miles in km, °F in °C and other units
│   ├── WorldClock.swift        # The time here and elsewhere, for questions about it
│   ├── AIParameters.swift      # Temperature, top-p, context settings
│   ├── Agent.swift             # AI personas (prompt + backend/model + capabilities)
│   ├── Project.swift           # Workspaces with inherited defaults
│   ├── AgentPipeline.swift     # Chained multi-agent workflows
│   ├── AppAppearance.swift     # Match System / Light / Dark
│   ├── AppLayout.swift         # Main-window layout choice
│   ├── ConversationExport.swift # Markdown, text and HTML exports
│   ├── MarkdownHTML.swift      # Message markdown as HTML (exports, PDF)
│   ├── MarkdownFence.swift     # Fenced code blocks, shared by chat, voice and exports
│   ├── LinkReferences.swift    # Links whose address is listed further down
│   ├── SyntaxHighlighter.swift # Keyword, string, comment and number colours for code
│   ├── PromptSnippet.swift     # Saved reusable prompts
│   ├── CustomTool.swift        # User-defined AI tools
│   ├── UserProfile.swift       # Local profiles with Personal Context
│   └── FocusSession.swift      # Focus timer sessions
├── Services/
│   ├── AIServiceProtocol.swift # Backend protocol + AIServiceError
│   ├── AIServiceManager.swift  # Auto-detection, polling, cross-backend routing
│   ├── ChatGenerationService.swift # Background generation, auto-routing, rolling summary
│   ├── ChatMemoryStore.swift   # On-device cross-conversation memory
│   ├── ScheduleService.swift   # Scheduled/automated runs
│   ├── OllamaService.swift     # Ollama API client + model pull/delete
│   ├── OpenAICompatibleService.swift  # OpenAI-compatible API client
│   ├── AppleFoundationModelService.swift  # Apple Intelligence
│   ├── Backup.swift            # Everything in one file, and back from it
│   ├── ServerTokenStore.swift  # API token for the OpenAI-compatible server (Keychain)
│   ├── ModelRecommender.swift  # First-model suggestion for this Mac
│   ├── ModelPullModel.swift    # Model downloads that outlive Settings
│   ├── TokenEstimator.swift    # Token counts for context budgeting
│   ├── ModelImage.swift        # Images sized for vision models
│   ├── KnowledgeBaseStore.swift # Documents, collections, OCR, watched folders
│   ├── SpreadsheetText.swift   # Excel, OpenDocument and CSV sheets as text
│   ├── ColumnFigures.swift     # Totals of a sheet's columns, so the model needn't add up
│   ├── AskedPeriod.swift       # "Last month" in such a question, as days
│   ├── TableQuestions.swift    # Adds up the rows a question names
│   ├── WebPageClutter.swift    # Menus, adverts and hidden parts left out of web pages
│   ├── WebPageImporter.swift   # A web page's readable text for the knowledge base
│   ├── EmailText.swift         # Saved emails (.eml) as text
│   ├── MailboxText.swift       # Exported mailboxes (.mbox)
│   ├── EvernoteText.swift      # Exported notebooks (.enex)
│   ├── NotionExport.swift      # Page names and databases in Notion's export
│   ├── MailboxQuestions.swift  # "What did Ana write last week?"
│   ├── ChatLogText.swift       # WhatsApp and Telegram exports by day
│   ├── ChatLogQuestions.swift  # "What did we talk about last week?"
│   ├── KindleText.swift        # .mobi and .azw3 books
│   ├── BankFileText.swift      # OFX, QIF and camt.053 bank files as tables
│   ├── EmbeddingProvider.swift # Embedding backends (NaturalLanguage, Ollama)
│   ├── EmbeddingService.swift  # On-device embeddings
│   ├── LexicalSearch.swift     # BM25 keyword scoring + rank fusion
│   ├── MCPCatalog.swift        # One-click MCP server presets
│   ├── MCPService.swift        # MCP server lifecycle and tool routing
│   ├── MCPClient.swift         # MCP over stdio and HTTP
│   ├── MCPModels.swift         # JSON-RPC and MCP types
│   ├── MCPOAuth.swift          # OAuth for remote MCP servers
│   ├── DataStore.swift         # JSON persistence with compression + search
│   ├── ProfileStore.swift      # Profiles on this Mac
│   ├── UsageInsights.swift     # Local usage statistics
│   ├── LocalMindIntents.swift  # Shortcuts actions
│   ├── AppServices.swift       # Services for App Intents
│   ├── UpdaterService.swift    # Sparkle updates
│   ├── VoiceManager.swift      # Speech recognition + TTS
│   ├── FocusTimerModel.swift   # The running focus session
│   ├── NotificationPresenter.swift # Shows notifications while LocalMind is in front
│   ├── PDFPagination.swift     # Paper-sized pages for the PDF export
│   ├── HotkeyManager.swift     # Global keyboard shortcut
│   ├── BubbleWindowController.swift  # Floating bubble window
│   └── MemoryPressureMonitor.swift   # System memory monitoring
├── Theme/
│   ├── Theme.swift             # Design system (colors, typography, spacing)
│   └── Components.swift        # Reusable UI components (bubbles, reasoning, status)
└── Views/
    ├── ChatView.swift          # Chat interface with streaming + ⌘F search
    ├── ChatTabBar.swift        # Tabs layout
    ├── TabPickerView.swift     # New-tab page: reopen or start a chat
    ├── AgentTeamView.swift     # Parallel agents, debate rounds, moderator, synthesis
    ├── AgentSettingsView.swift # Create/edit/manage agents + pipelines
    ├── ProjectEditorView.swift # Project workspace editor
    ├── FilesToAdd.swift       # Files for a project or agent, in its editor
    ├── PipelineViews.swift     # Pipeline editor + runner
    ├── AutomationsSettingsView.swift # Scheduled-run editor
    ├── ModelManagerView.swift  # In-app model pull/delete/browse
    ├── KnowledgeBaseView.swift # Documents, collections and watched folders
    ├── MCPSettingsView.swift   # MCP servers and tools
    ├── CustomToolSettingsView.swift # User-defined tools
    ├── VoiceModeView.swift     # Hands-free voice conversation
    ├── QuickActionPanel.swift  # Menu-bar quick panel
    ├── SavedPromptList.swift   # Saved prompts offered after "/"
    ├── WaitingMessageRow.swift # The message sent after the current answer
    ├── FirstWordWait.swift     # What an answer waits for before its first word
    ├── FocusTimerView.swift    # Focus timer with AI-suggested goals
    ├── UsageInsightsView.swift # Usage statistics
    ├── OnboardingView.swift    # First run: backend and first model
    ├── SignInView.swift        # Sign in / choose a profile
    ├── ProfileSettingsView.swift # Profile, Personal Context, memory import
    ├── CircularImageCropper.swift # Profile picture cropper
    ├── SidebarView.swift       # Navigation, projects, conversation history
    ├── SettingsView.swift      # Preferences panel
    ├── BubbleView.swift        # Floating window view
    └── MessageMarkdownView.swift  # Markdown message renderer
Config/
└── Info.plist                  # URL scheme, Services menu, Sparkle feed
```

## Keyboard Shortcuts

| Shortcut | Action |
|----------|--------|
| `Return` or `Cmd + Return` | Send message; while an answer is being written, send it next |
| `Option + Return` | New line in the message |
| `Cmd + L` | Put the cursor in the message box |
| `Cmd + N` | New conversation (new tab in the tabbed layout) |
| `Cmd + Shift + N` | New window |
| `Cmd + Option + N` | New temporary chat |
| `Cmd + T` | Open a conversation by name (in a tab, in the tabbed layout) |
| `Cmd + Shift + T` | Reopen the closed tab (tabbed layout) |
| `Cmd + W` | Close the tab (tabbed layout) or the window |
| `Ctrl + Tab` / `Ctrl + Shift + Tab` | Next / previous tab, or next / previous chat in the sidebar without tabs |
| `Cmd + 1` … `Cmd + 9` | The tab at that place; `Cmd + 9` the last |
| `Ctrl + Cmd + S` | Toggle the sidebar |
| `Esc` or `Cmd + .` | Stop the answer that's coming in |
| `Cmd + R` | Regenerate the last answer |
| `Cmd + Shift + R` | Quote the selected text in your reply |
| `Cmd + Shift + C` | Copy the last answer |
| `Cmd + F` / `Cmd + G` / `Cmd + Shift + G` | Find in conversation / next match / previous match |
| `Cmd + Option + F` | Search all chats in the sidebar |
| `Cmd + Shift + F` | Focus Timer |
| `Cmd + +` / `Cmd + -` / `Cmd + 0` | Bigger / smaller / standard text in conversations |
| `Cmd + P` / `Cmd + Shift + P` | Print the conversation / Page Setup |
| `Cmd + V` | Paste an image or text |
| `Up / Down` | Navigate prompt history |
| `/` | Saved prompts by name, in the message box, the bubble and the menu bar panel |
| `Option + Space` | Toggle floating bubble (global; off by default, change it in Settings → General → Hotkeys) |

## Configuration

All settings are available in the app's Settings panel (`Cmd + ,`):

- **AI Backend** — choose preferred backend or let auto-detect decide, and pull/delete models in-app
- **Model Selection** — pick from available models on your server
- **Agents** — create and manage AI personas and pipelines; assign one from the chat header, or run several at once via "Ask multiple agents"
- **Automations** — schedule prompts to run on a timetable
- **System Prompt** — customize the default AI personality
- **Temperature / Top-P** — tune generation parameters
- **Context Limit** — control how many messages are sent as context (a rolling summary preserves older ones)
- **Memory** — opt in to cross-conversation recall
- **Auto-Read Responses** — toggle automatic text-to-speech

### Automation & integration

- **Shortcuts** — seven actions; Ask and Search, unlike the URL scheme, hand the result *back* to your shortcut (macOS runs them only in a build signed with a developer team, as the releases are):
  - **Ask LocalMind** — prompt (plus an optional project, custom tool, pipeline, chat, agent or files) in, the answer out, so it can feed the next step. Runs through the normal pipeline, so it gets the agent's persona, your knowledge base, memory, and tools. "Save to History" is on by default; turn it off for shortcuts that run on a loop.
  - **Search LocalMind Documents** — returns the passages that match, without generating an answer; pick a project to search only its files
  - **Add Files to LocalMind** — adds files to your documents, a collection or a project
  - **Add Web Page to LocalMind** — downloads a page once and adds its text to your documents, optionally into a collection
  - **Open LocalMind Chat** — opens one of your chats, picked by name
  - **New LocalMind Chat** — opens a fresh conversation
  - **Start Focus Session in LocalMind** — starts the Focus Timer without bringing the app to the front
- **URL scheme** — `localmind://ask?prompt=Summarize%20this&agent=Coder` (or `localmind://new`) from scripts or other apps, with `tool=` for a custom tool and `project=` for a project, by name; `localmind://open?id=…`, from a chat's **Copy Link**, opens that chat. Fire-and-forget: it starts the ask but returns nothing, so prefer the Shortcuts actions when you need the answer.
- **Services menu** — select text in any app → right-click → Services → "Ask LocalMind", or "Summarize with LocalMind" for a summary of it, or of files selected in the Finder; "Correct Spelling and Grammar with LocalMind" and "Rewrite More Clearly with LocalMind" change the selected text in place; "Reply with LocalMind" and "Proofread in LocalMind" open it in Write or Proofread
- See [docs/DISTRIBUTION.md](docs/DISTRIBUTION.md) for building signed releases and publishing a Homebrew cask

## Running Tests

Unit tests live in `Tests/LocalMindTests/` and UI smoke tests in `Tests/LocalMindUITests/` — both wired into the `LocalMind` scheme, no setup needed. See [Tests/README.md](Tests/README.md) for the file-by-file breakdown.

The suite can't cover anything needing a live model, a real MCP server, or the
system's Shortcuts database — [docs/QA-CHECKLIST.md](docs/QA-CHECKLIST.md) is the
manual pass for those, run before tagging a release.

```bash
xcodebuild test \
  -project LocalMind.xcodeproj \
  -scheme LocalMind \
  -destination 'platform=macOS'
```

Tests cover the core models, DataStore (save / load / search / compression), and AIServiceError descriptions.

## Data Storage

All data is stored locally at:
```
~/Library/Application Support/LocalMind/
├── conversations/         # Chat history (JSON, gzip-compressed if >50KB)
├── agents/                # Your agents
├── pipelines/             # Agent pipelines
├── projects/              # Projects
├── prompt_snippets/       # Snippets
├── custom_tools/          # User-defined tools
├── focus_sessions/        # Focus timer records
├── profiles/              # One file per profile
├── knowledge-base.json    # Indexed documents and their vectors
├── chat_memory.json       # What "Remember past chats" has indexed
└── scheduled_runs.json    # Automations
```

Settings live in the app's preferences; the OpenAI-compatible server's token, MCP servers' keys and their sign-ins live in the macOS Keychain. If one of the single files above can't be read, it's moved aside as `<name>.unreadable-<time>` rather than overwritten, so it can still be recovered.

None of it ever leaves your machine. [PRIVACY.md](PRIVACY.md) lists every network connection the app can make.

## License

MIT License. See [LICENSE](LICENSE) for details.
