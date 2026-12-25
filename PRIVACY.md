# Privacy

LocalMind's core promise: **your conversations, documents, and memory never leave your Mac.** This page lists every network connection the app can make, so you can verify the claim instead of taking our word for it.

## What stays on your Mac (everything)

| Data | Where it lives |
|------|----------------|
| Conversations | `~/Library/Application Support/LocalMind/conversations/` |
| Knowledge base documents & embeddings | `~/Library/Application Support/LocalMind/knowledge-base.json` |
| Cross-chat memory index | `~/Library/Application Support/LocalMind/` |
| Agents, projects, pipelines, snippets, automations | `~/Library/Application Support/LocalMind/` |
| Profiles (name, personal context) | `~/Library/Application Support/LocalMind/profiles/` |
| Chats for Spotlight, only if you turn on Settings → General → Find chats with Spotlight | macOS’s own search index. What you type in Spotlight is macOS’s business: it can ask Apple for web suggestions, which System Settings → Spotlight turns off |
| Settings | `~/Library/Preferences` (UserDefaults) |
| Keys and tokens: the OpenAI-compatible server's token, MCP servers' environment variables and headers, MCP sign-in tokens | Your login Keychain |

Apart from the Keychain items, all of it is plain JSON on your disk (long chats gzip-compressed). You can read it, back it up, or delete it at any time. There is no account, no sign-up, and no server-side anything.

## Every network connection, listed

LocalMind makes **no connections to the internet on its own** — only when you ask for something that needs one. Here is the complete list of what it connects to:

1. **`localhost` AI backends.** Ollama (`127.0.0.1:11434`), LM Studio (`127.0.0.1:1234`), or any OpenAI-compatible server URL you configure. Your prompts go to that process on your machine and nowhere else. The exception is a *cloud model* you add to Ollama yourself (their names usually end in `cloud`): Ollama runs those on its own servers. LocalMind marks them, never picks one for you, and says so above the message box of a chat set to one. If you point the OpenAI-compatible backend at another machine, your prompts go to that server — that's your choice and under your control. A server on your own network can be reached over plain http (macOS asks for permission to use the local network first); one on the internet needs https.

2. **Model downloads.** When you pull a model from the in-app Model Manager, LocalMind asks your local Ollama daemon to download it; Ollama then fetches it from `ollama.com`. LocalMind never talks to the registry itself.

3. **MCP servers you install.** MCP tools run as local processes you configure (typically via `npx`, which downloads the server package from the npm registry on first run). A tool like "Web Search" will, obviously, search the web when an agent calls it. A *remote* MCP server you add by URL is reached over HTTPS, and signing in to it talks to that server's own sign-in pages. MCP tools are off by default, opt-in per agent, and every configured server is visible in Settings → MCP Servers.

4. **Web pages you add.** Adding a page to the knowledge base by its address, dropping a link into a chat, clicking **Read This Page** over a message that names one, or the Shortcuts action that adds a page downloads that one page, once, when you ask; only its text is kept. If scripts build the page in the browser, LocalMind asks before opening it as a browser would, without cookies; the page may then load things from other sites. An automation whose prompt names pages downloads them each time it runs, while **Read the web pages it names** is on in it. Nothing else is fetched and the address isn't sent anywhere else.

5. **Software updates.** Update checks fetch a static file from this repository's GitHub releases to compare version numbers. No identifier, no telemetry — a plain HTTPS GET that can be turned off in Settings → About → Check for updates automatically.

6. **Sign in with Apple, where a build offers it.** Choosing it hands the sign-in to macOS, which talks to Apple. LocalMind keeps what Apple returns (an ID for your account, and your name and email the first time) in the local profile, and sends it nowhere. Email and guest profiles make no connection at all.

7. **Pages a model writes, if you allow it.** Preview runs an HTML page or drawing from an answer in a window of its own with the internet blocked. If the page wants scripts or pictures from other sites, the window names them, and they load only when you click **Load from Internet**, for that window. A mini app never loads anything from the internet. What you put in one is kept on your Mac with the app, and an app made to ask your model something sends that to the model you chose.

That's the whole list.

## What LocalMind does not do

- **No telemetry, no analytics, no crash reporting.** There is no tracking SDK in the binary. Nothing is phoned home, ever.
- **No accounts.** Profiles in LocalMind are local display names, not cloud identities. Each keeps its chats, projects, automations, focus sessions, remembered exchanges and tool approvals apart from the others. The knowledge base, agents, pipelines, prompt snippets, custom tools and settings are shared by every profile, so a document one person imports can ground another’s answers. Profiles also share one macOS user account and its files: for real privacy between people, give each their own Mac login.
- **No silent cloud fallback.** If no local backend is available, the app says so — it never quietly routes your prompt to a hosted API.

## Verify it yourself

Don't trust — check:

- Run [Little Snitch](https://www.obdev.at/products/littlesnitch/) or `nettop -p LocalMind` and watch the connections: you'll see localhost traffic and nothing else during normal use.
- The entire source is public in this repository. Search it: `grep -ri "api.openai.com\|anthropic\|telemetry\|analytics" LocalMind/` returns nothing.
- Build it yourself from source and compare behavior.

## Microphone & speech

Voice input and voice mode use Apple's on-device speech recognition (`SFSpeechRecognizer`, required to run on-device). Recordings you attach are written down on your Mac too; macOS downloads the language for that from Apple the first time. Audio is processed locally: for a language macOS can't recognise on-device, LocalMind says so rather than sending your voice to Apple's servers; the app asks for microphone and speech permissions the first time you use a voice feature, and never records unless you start it. While it records a meeting or voice note, a bar at the top of the window says so. That sound stays on your Mac, and is deleted 30 days after it was written up.

## Calendar and Reminders

LocalMind asks for Reminders the first time you choose **Add to Reminders…** under an answer. It reads the names of your lists, to offer them, and adds what you ticked.

Your calendar and your reminders are read only once you choose **Connect** in the Today window, or switch on **Answer from my Calendar and Reminders** in Settings → Chat, and macOS has asked you. They are read on your Mac when they're needed and not copied anywhere. When you ask for a briefing or ask a chat about your days, the events and to-dos that answer it go to the model you chose, like the rest of your message. Switch it off in the same place, or in System Settings → Privacy & Security.

## Questions

Open an issue — privacy questions get answered in public so everyone benefits from the answer.
