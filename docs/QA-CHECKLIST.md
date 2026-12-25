# Manual QA Checklist

The unit suite covers logic; this covers the things it structurally cannot —
anything that needs a live model, a real MCP server, the system's Shortcuts
database, or a human looking at the screen. Run it before tagging a release.

Times are rough. The whole pass is about 30–40 minutes.

**How to use this:** work top to bottom. Anything that fails is a release
blocker unless noted otherwise. Record failures as issues rather than fixing
them mid-pass, so the pass finishes and you learn everything that's broken
rather than the first thing.

---

## 0. Setup (5 min)

- [ ] Ollama running (`ollama serve`) with at least one chat model pulled
- [ ] A second backend available if you can — LM Studio, or Apple Intelligence
      on a supported Mac
- [ ] The filesystem MCP server installed from the in-app catalog
- [ ] A folder with a few PDFs or text files, for the knowledge base

---

## 1. Tool calling — the highest-risk path (10 min)

Tools were, for a long time, requested but never fed back to the model. The
whole loop only exists as of recent work, so it gets checked first and hardest.

- [ ] **Chat.** Ask something that requires the tool: *"what files are in my
      Downloads folder?"* Expect: approval prompt → tool runs → the model
      **answers using the result**, not just a dump of raw output.
- [ ] The answer carries a tool chip underneath. Expand it: arguments and
      result are both shown, with a duration.
- [ ] With a browser server connected (Playwright, from the catalog), ask for a
      screenshot of a page: the picture is shown with the answer, and a model
      that reads pictures can say what's in it.
- [ ] With a server that offers prompts, type "/" in the message box: they're
      listed after the saved ones, and one that needs something asks for it.
- [ ] **Restart the app.** Reopen that conversation — the tool chip and its
      contents are still there. (Tool runs used to vanish with the session.)
- [ ] **Deny** a tool call when prompted. The model should say it couldn't
      run the tool, not hang or produce a fake answer.
- [ ] **Quick panel** (menu bar / global hotkey). Ask the same question.
      Tools should work here too.
- [ ] When the answer is in, **Open in Chat** shows the same exchange in the
      main window — also with every main window closed first.
- [ ] **Pipeline.** Build a two-step pipeline where step one uses an agent with
      tools enabled. Run it. Step one should actually call the tool, and the
      step should show what it ran. Each step shows its time; "What this step
      was sent" for step two holds step one's output; the copy button copies.
- [ ] **Apple Intelligence**, if available: switch to it in Providers and repeat
      the chat test. The framework runs its own tool loop here, so this is a
      genuinely different code path.

## 2. Shortcuts / App Intents (5 min)

Use a build signed with a team: in an ad-hoc one (CI's) the actions are listed,
but running any says Shortcuts couldn't communicate with the app.

- [ ] Open **Shortcuts.app** → search "LocalMind". Seven actions appear: Ask
      LocalMind, Search LocalMind Documents, Add Web Page to LocalMind, Add
      Files to LocalMind, New LocalMind Chat, Open LocalMind Chat, Start
      Focus Session in LocalMind.
- [ ] Make a shortcut that gets files from Quick Actions and passes them to
      **Ask LocalMind**'s Files with "Summarize this". Right-click a PDF in the
      Finder → Quick Actions → the shortcut: the summary comes back.
- [ ] Run **Ask LocalMind** with a prompt. It returns text you can pipe into
      another action — not just opening the app.
- [ ] Set **Save to History** off, run it again: no new conversation appears in
      the sidebar.
- [ ] Pick a **Project** in Ask, Search and Add Files: the chat is made there,
      only its files are searched, and the added file shows in Your Documents
      with the project's name.
- [ ] Pick a custom **Tool** in Ask LocalMind: the answer follows the tool's
      instructions, and the chat is listed under it in the sidebar.
- [ ] Run **Start Focus Session in LocalMind** with 5 minutes: the menu bar
      counts down, and LocalMind stays in the background.
- [ ] Run **Ask LocalMind** with an agent name that exists. The answer should
      carry that agent's persona.
- [ ] Settings → Providers → Ollama → Keep in memory: **5 minutes**. Ask
      something, then run `ollama ps`: the model's UNTIL column says about 5
      minutes from now. Set it back to 1 hour.
- [ ] With a chat answered, run `sudo memory_pressure -S -l critical` in Terminal
      to simulate it. A "High Memory Usage" notification says Ollama was asked
      to free the model, and `ollama ps` no longer lists it. The next message
      loads it again.
- [ ] Stop Ollama and run it again: you get a readable error, not a hang and
      not `⚠️ …` returned as if it were the answer.
- [ ] **Spotlight**: type "Ask LocalMind" — the action is offered.

- [ ] ⌥⌘N, ask something, quit and open LocalMind again: the chat is gone.
      Do it again and choose Temporary → Keep This Chat first: it's there.
- [ ] File → Import Chats… with a zip from ChatGPT, then one from Claude: the
      chats are listed by when they were last used, and importing the same zip
      again adds nothing.

## 3. Knowledge base (5 min)

- [ ] On macOS 26, attach a voice memo of a minute or more to a chat: its chip
      holds what was said, in paragraphs with times. Do the same with a video.
      CI can't check this: its Macs have no speech recognition.

- [ ] Import a folder. Documents appear with chunk counts.
- [ ] Ask a question whose answer is in one document. The answer cites it.
- [ ] Ask about an **exact string** — an error code, a filename, an unusual
      proper noun. This is what the keyword half of hybrid search is for; pure
      embeddings tend to miss it.
- [ ] **Rebuild index.** It reports how many documents were rebuilt. Search
      still works afterwards.
- [ ] **Switch embedding model** (Apple ↔ Ollama, needs `nomic-embed-text`
      pulled) and rebuild. Your documents survive the switch — this used to
      require deleting them all.
- [ ] Switch again and quit Ollama partway: it says the model stopped
      answering, and every document is still there.
- [ ] Ask something about a document, then a short follow-up ("and how much is
      it?"): the second answer cites the same document.
- [ ] Add a big folder: the window stays responsive, and **Stop** ends the
      import after the file it's on.
- [ ] **Collections menu.** Rename a collection an agent uses; the agent's
      editor shows the new name ticked. Rename it to another collection's name:
      the two merge. Ungroup one, then delete one with its documents.
- [ ] **Watch a folder**, then delete one of its documents and press Sync now:
      it stays gone, and the folder's row says "1 left out". Click that: the
      document comes back. Right-click a watched document → Show in Finder.
- [ ] Click **Add Documents** → Web Page…, and give it
      a news article or blog post. It appears under the page's title; ask about
      it and the answer cites it. Menus, ads and the site's footer aren't in
      the cited passage. A page that needs a sign-in says so instead.
- [ ] Drag a message from Mail to the Desktop and add the .eml file. Ask
      who sent it and what it says: the answer knows, and what an attached
      document says too.
- [ ] Export a notebook from Evernote (.enex) with a checklist and a PDF in
      it, add it, and ask about a note and about the PDF.
- [ ] In Mail, Mailbox → Export Mailbox…, and add the .mbox: "What did …
      write about …?" is answered from the right person's email.
- [ ] Export a WhatsApp chat on your phone (without media), AirDrop the zip
      and add it: "What did we talk about last week?" gives the right days
      and people.
- [ ] Download a month from your bank as PDF, and as OFX, QIF or XML if it
      offers one. "How much did I spend at … in …?" matches the bank's own
      figures.
- [ ] Attach a Pages document, a Numbers spreadsheet and a Keynote deck of
      your own, and ask about each: text, tables and speaker notes are read,
      and a question about a slide says which one.
- [ ] Attach an old .xls (an export from a bank, say), an old .ppt and an
      email saved from Outlook as .msg: dates, amounts and names are right.
- [ ] In Calendar, File → Export → Export…, and drag a few people out of
      Contacts. Add both files: "When is …?" and "What's …'s address?" are
      answered, with the times Calendar shows. "What do I have next week?"
      lists what Calendar has for it, weekly events too.
- [ ] Add a PDF of several pages and ask about something in the middle: the
      source under the answer names the page. Click it: the passage is there
      to read, and Show in PDF opens that page with the passage marked.
- [ ] Export a chat whose answer cited documents as Markdown: the sources are
      listed under the answer, and a web page source is a link.
- [ ] Import a PowerPoint deck of more than ten slides and an .odt file. Ask
      about something on slide 10 and in the document: both are cited.
- [ ] Import an Excel workbook with two sheets and a date column. Ask about
      a row on the second sheet and about a date: the answer cites the right
      sheet and gives the date, not a number like 45292.

## 4. Conversations & data (5 min)

- [ ] Set Settings → Chat → Context window to 2K and open a long chat: its
      token count above the conversation is orange, and hovering it explains
      that the oldest messages are summarized. Set the window back.
- [ ] Settings → Data → Storage shows the data folder's size within a moment
      of opening; **Show in Finder** opens Application Support with LocalMind
      selected.
- [ ] Settings → Data → **Back Up Everything…**, then delete a chat and change
      the appearance. **Restore from Backup…** with that file: LocalMind
      reopens with the chat and the old appearance, and the Trash holds
      "LocalMind before restoring".
- [ ] Settings → Data → **Back up automatically**: pick a folder, and a
      "LocalMind Automatic Backup" with today's date is in it a moment later.
- [ ] Right-click a chat in the sidebar → **Open in New Window**: a second
      window opens showing that chat, and the first keeps its own. The Window
      menu lists both windows by their chats' titles.
- [ ] Right-click a chat → **Copy Link**, paste it into Notes and click it
      with another chat showing: LocalMind comes forward showing the linked
      chat. Close every window and click it again: note whether a window
      opens with the chat.
- [ ] Right-click a chat in the sidebar → **Duplicate**: "<title> copy" opens
      with every message. Right-click the first answer of a longer chat →
      **New Chat from Here**: a copy ending at that answer opens; the original
      keeps all its messages. In a project, the copy stays in the project.
- [ ] Right-click an answer with a heading, a list, a link and a table →
      **Copy as Plain Text**, then paste in TextEdit (plain text): no #, * or
      backticks; bullets show as •; the link reads "words (address)". Paste
      the table rows into Numbers: one cell per column.
- [ ] Type a few words, then right-click an answer → **Quote in Reply**: the
      answer appears above your words, each line starting with ">", and the
      message box has focus.
- [ ] Save two prompts in the Prompt Library (book button). Type "/" in the
      message box: both are listed above it. Type "/" and part of one's name:
      only it is left; Return replaces "/…" with its text instead of sending.
      "/usr/bin" lists nothing and sends as typed.
- [ ] Hover an answer → **Edit answer**, change a word, **Save**: the answer
      shows the change and ‹ 2/2 ›; ‹ brings back the model's own. Ask a
      follow-up that depends on the word: the model goes by the edited one.
- [ ] Send a message in a new chat; it gets a title and emoji shortly after.
- [ ] Archive a chat: it leaves the list and ARCHIVED (1) appears at the
      end. Click it to show the chat; right-click → Unarchive puts it back.
- [ ] The sidebar heads chats PINNED, TODAY, YESTERDAY, PREVIOUS 7 DAYS… with
      each chat under the day it was last active. Pin one: it moves under
      PINNED. The headings hide when the sidebar is collapsed to icons.
- [ ] Search the sidebar. Results appear as you type, with no lag.
- [ ] Click into the find field (⌘F), then press **⌘L**: the cursor is in the
      message box and typing goes there.
- [ ] In a chat, **⌘F** and type a word that's in several answers: the
      current match's message is tinted and the word in it is marked yellow;
      ↓ moves the marking to the next one. ⌘G does the same, ⇧⌘G goes back,
      even with the cursor in the message box.
- [ ] Press **⌥⌘F** with the sidebar collapsed to icons (or, in the tabbed
      layout, hidden): it opens with the search field focused.
- [ ] In that search, **↓** and **↑** move a line round the results and **Return**
      opens the one it's on, also with a chat open that has messages in it.
- [ ] Click a search result whose match is deep in a long chat: it opens with
      Find showing the same words, scrolled to the first match. Click the
      same result again while it's open: Find comes back on it.
- [ ] Edit an old message and regenerate. The variant navigator (‹ 1/2 › ) works.
- [ ] Right-click an answer → **Compare with another model…**, pick another
      model, then **Use alternative**: the new answer shows as ‹ 2/2 ›, and ‹
      goes back to the original.
- [ ] Add a **tag** via right-click → Tags → New Tag. The filter bar appears;
      clicking the tag filters the list; clicking again clears it.
- [ ] Tag survives a restart.
- [ ] Right-click a tag in the filter bar → delete it everywhere.
- [ ] **Archive**, **pin**, **rename** and **merge** each behave. Rename a new chat while its first answer is still coming: the name stays once the answer is in.
- [ ] Delete a conversation. It disappears and doesn't come back on relaunch.
- [ ] Ask for a table, a nested list, a quote and an indented code snippet.
      Each renders formatted in the chat, the quick panel and an HTML/PDF export,
      and the code's keywords, strings and comments are coloured.
- [ ] Export a chat answered by an agent, with a picture and a file attached,
      as Markdown and PDF: answers carry the agent's name, the file is noted
      and the PDF shows the picture.
- [ ] Export menu → **Share** → Notes: a note with the chat as Markdown,
      headed by its title. Mail starts a message with the same text.
- [ ] Export a long chat as PDF. It has several pages of your paper size, no
      line is cut in half at a page break, and links in it open.
- [ ] Press ⌘P in a chat. The print panel previews the conversation on the
      same pages as the PDF export, not the message field.
- [ ] Set the response length to 512 tokens (Settings → Chat → Generation
      Parameters) and ask for a 2,000-word essay. The answer says it was cut off and
      has a **Continue** button; pressing it gets the rest. Set the length back.
- [ ] Ask for a long essay and press **Esc** while it's coming in: it stops
      and keeps what arrived, with a **Continue** button that carries on from
      there. Do it again with **⌘.**.
- [ ] Ask for a long essay and scroll up while it comes in: the chat stays
      where you put it and an ↓ button appears; clicking it goes back to the
      end and follows the answer again. Open a long older chat: it shows the
      last message.
- [ ] Stop Ollama and send a message: a ⚠️ notice with a **Try Again**
      button. Start Ollama and press it: the answer replaces the notice,
      with no ‹ 1/2 › holding the error.
- [ ] Press **⌘R**: the last answer is asked for again and the old one is
      kept as ‹ 1/2 ›. Press **⇧⌘C** and paste into TextEdit: the answer's
      text, without its thinking.
- [ ] Continue a chat from an earlier day: a "Today" heading separates the
      new messages from the old, which are headed by their day. A chat from
      today alone has no headings.
- [ ] Hover over a message: the time it was sent shows beside its name;
      hovering the time shows the full date.
- [ ] Drop a long PDF on a chat. It waits as a chip above the message box
      with its name and length; the box stays empty. Type a question, switch
      to another chat and back: the chip and the question are still there.
      Send. Your message shows a folded row with the file's name and line
      count, then the question; clicking the row shows the text. The answer
      still uses the document. Drop a file again and click its ✕: it's gone.
- [ ] Copy a long log (more than 10,000 characters) and paste it into the
      message box: it becomes a "Pasted text" chip. Right-click it → Put in
      Message Box: the text is back in the box, editable. A short paste
      goes straight into the box as before.
- [ ] On Ollama with the context window at 4K tokens, drop a PDF of 20–30
      pages on a chat: a note under the chip says it's longer than the model
      reads at once. Click **Add to Your Documents Instead**: the chip goes,
      the PDF appears in the knowledge base, and the books button is on.
      Ask about a late page: the answer cites it. Drop the PDF again and set
      the window to 32K: the note goes away.
- [ ] Drop a small project folder on a chat: one chip, "name (N files)".
      Ask what the project does: the answer knows its files by path.
- [ ] Drag a link from Safari onto a chat. "Reading …" shows, then the page
      waits as a chip under the page's title.

## 5. Usage insights (2 min)

- [ ] Settings → Usage. Numbers are populated and plausible.
- [ ] With Ollama, the token count says it was counted by the model server.
      With a backend that doesn't report usage, the tooltip admits the figure
      is estimated.

## 6. Multi-backend behaviour (5 min)

- [ ] Stop Ollama mid-conversation. The app notices and says so; it doesn't
      spin forever.
- [ ] Restart it. The app reconnects on its own within a few seconds.
- [ ] Pin an agent to a backend that isn't the active one and ask it something.
      It should answer via that backend.

- [ ] A model server on another machine: enter `http://` and its address in
      Settings → Providers. macOS asks to use the local network; once allowed,
      its models are listed.
- [ ] While a long answer is written, `pmset -g assertions` lists LocalMind;
      a minute after it's done, it doesn't.

## 7. Windows, menu bar, restore (3 min)

- [ ] Close the last window, then **File → New Window**. A window comes back.
      (Without this the menu-bar app can end up running with no way in.)
- [ ] Quit and relaunch with the tabbed layout on: tabs restore.
- [ ] Open four tabs, right-click the second → **Close Tabs to the Right**:
      two remain, the second selected. Right-click it → **Close Other Tabs**:
      only it remains. ⇧⌘T brings the closed ones back one at a time.
- [ ] Drag the first of three tabs onto the third: it lands after it and is
      selected. Drag a chat from the sidebar drawer onto a tab: it opens as a
      tab in that place. Clicking a tab still selects it.
- [ ] With three tabs, ⌃Tab steps right and wraps from the last to the
      first; ⇧⌃Tab steps left. Both work while typing in the message box.
- [ ] With four tabs, ⌘2 shows the second, ⌘9 the fourth, and ⌘5 does
      nothing. The Classic layout has no Show Tab menu.
- [ ] ⌃⌘S (View → Toggle Sidebar) narrows the Classic sidebar to icons and
      widens it again; in the tabbed layout it opens and closes the drawer.
- [ ] In the Classic layout, ⌃Tab opens the chat below the current one in the
      sidebar and ⇧⌃Tab the one above, scrolling the list to keep it in view.
      With a search or a tag filter on, they step through what's listed.
- [ ] Switch profiles: the sidebar and tab strip show only that profile's chats.
- [ ] First launch on a new macOS user: no notification permission prompt over the welcome wizard. Send the first message: the prompt appears then.
- [ ] Make a project in one profile and select it, switch profiles: the sidebar doesn't list it, Chat is selected, and the new chat isn't in that project. Delete the first profile: the project goes with it.
- [ ] Start a focus session, sign out: it stops. Sign in as another profile: the Focus Timer's history doesn't list the first profile's sessions.
- [ ] Make the data folder read-only (`chmod a-w`), send a message: one "couldn't save" alert appears, not one per save. Restore with `chmod u+w`.
- [ ] Quit, damage `scheduled_runs.json` (e.g. delete its last character), relaunch: automations start empty and the old file sits beside it as `scheduled_runs.json.unreadable-<time>`.
- [ ] Start a long answer, then sign out (or switch profile) before it ends: it stops, and signing back in shows what it had written, marked stopped.
- [ ] Make an automation in one profile, switch profiles: Settings → Automations doesn't list it, and it doesn't fire until the first profile signs in again.
- [ ] Chat → Copy Chat → As Plain Text, paste into TextEdit: the title, each speaker and their words, with no Markdown symbols in the answers.
- [ ] Quit (⌘Q) mid-answer and relaunch: the chat has the answer as far as it got, marked stopped.
- [ ] Chat → Delete… with the sidebar hidden: it asks, deletes, and ⌘Z brings the chat back. In the message box ⌘⌫ still deletes to the start of the line.
- [ ] Control-click ARCHIVED (n) → Delete All Archived…: the count matches, they go, and unarchived chats stay.
- [ ] Settings → Profile → Delete Profile…: the dialog gives the chat count; deleting signs out, the profile is gone from the sign-in list, and another profile still has all its chats.
- [ ] Signed out, Control-click a profile on the sign-in screen → Delete Profile…: it asks first, then the profile leaves the list.
- [ ] Sign-in screen in a build without the Sign in with Apple entitlement (every build until it's set up, see DISTRIBUTION.md): no Apple button; Create a Profile and Continue as Guest both sign in.
- [ ] With two profiles, Settings → Data → Delete This Profile's Chats…: the count matches; afterwards the other profile still has its chats.
- [ ] With Settings in front of the chat window, press ⌘N: the chat window
      comes forward with a new chat. Minimize the chat window and use the
      menu bar panel's Open in Chat: the window comes back showing that chat.
- [ ] Copy Link on a chat, then in Terminal: open "localmind://ask?prompt=Thanks&id=" followed
      by the id from that link. The chat opens with "Thanks" added and answered.
- [ ] In Shortcuts, add Open LocalMind Chat: tapping Chat lists recent chats
      with when each was last active, and typing words of a title narrows
      them. Run it with LocalMind in the background: it comes forward showing
      that chat.
- [ ] In the tabbed layout with two tabs, open Settings (⌘,) and press ⌘W:
      Settings closes and both tabs are still open. ⌘W in the chat window
      then closes a tab.
- [ ] With two profiles, each with chats, Export All Conversations from one:
      the JSON has only that profile's chats (archived ones included).
- [ ] Settings → Data → Export as Markdown Files…, pick the Desktop: a
      "LocalMind Chats" folder opens in the Finder with a .md file per chat,
      two chats with the same title as "Title.md" and "Title 2.md". Doing it
      again makes "LocalMind Chats 2" and leaves the first folder alone.
- [ ] In the Classic layout, ⌘T opens the conversation picker; type part of
      a chat's name, pick it, and it shows, with the sidebar scrolled to it.
- [ ] With VoiceOver on (⌘F5), move to a pinned chat in the sidebar: it reads
      the title, then "pinned" and when it was last active, and "selected"
      on the chat that's showing.
- [ ] Right-click a chat → Merge into… another, then Edit → Undo Merge Chats:
      both chats are back with their own messages.
- [ ] Right-click the middle message of a chat → Delete, confirm, then Edit →
      Undo Delete Message: it's back in the same place.
- [ ] In the Prompt Library popover, click a saved prompt's trash button: a
      dialog names it. Cancel keeps it; Delete removes it from the list.
- [ ] Settings → Automations → New, pick a **Project**, save and **Run now**:
      the project gets a dot in the sidebar, and the answer is in it.
- [ ] New Project → **Add Files…**, pick two files and save: the project's row
      counts them in, and a chat there answers from them, with "Use my
      documents" off too. Your Documents has them in a collection with its name.
- [ ] Right-click a project with two chats → Delete Project…: the dialog says
      the 2 chats move to Chats. Cancel keeps the project; Delete removes it
      and the chats show under Chats.
- [ ] Add a big folder there, click **Done** and open Your Documents again: it
      still counts the files and has **Stop**. Then type in the filter: **All N
      found** moves those documents to a collection, or removes them, together.
- [ ] Add a text file there, change it in TextEdit and come back to LocalMind:
      its row says "updated" with today's date, and an answer has the new text.
- [ ] In the knowledge base, click a document's trash button: a dialog asks
      first. Cancel keeps it; Remove takes it out of the list.
- [ ] Settings → General → **Find chats with Spotlight**: a few seconds later
      ⌘Space and a word from a chat finds it, and Return opens it, also with
      LocalMind quit. Turned off, or signed out, Spotlight no longer has it.
- [ ] In Shortcuts, Ask LocalMind "List three fruits in bold" with Without
      Markdown on, then Show Result: no asterisks. With it off, the result
      keeps them; the dialog shown when the action runs has none either way.
- [ ] Ask for a bulleted answer and switch to another app: the notification
      reads "Plan • …" without # or *. Open the chat from the sidebar instead
      of the notification: the notification leaves Notification Center.
- [ ] File → Export As → Markdown (.md)… on a chat with messages opens a
      save panel named after the chat, and the file matches the export menu's.
      With two windows open, only the front one's chat is saved. On a new
      empty chat, Export As is dimmed.
- [ ] With a chat showing, the menu bar's Chat menu: Rename… asks for a name;
      Pin moves it under Pinned and the item then reads Unpin; Archive hides
      it from the list; Move to lists Chats, the projects and the custom
      tools, the one it's in dimmed;
      Duplicate opens the copy; Copy Link puts a
      localmind://open link on the clipboard. On a new chat not yet sent, and
      with only Settings open, every item is dimmed.
- [ ] Turn on Reduce Motion in System Settings → Accessibility → Display and
      send a message: the typing dots brighten in turn without moving, and
      the sidebar's generating dot fades without changing size.
- [ ] In the Classic layout, with enough chats to scroll the sidebar, open
      one far down the list from a Copy Link link: the list scrolls to show it. Clicking a
      row that's already showing doesn't move the list.
- [ ] Type a draft in a chat, then delete the chat from the sidebar: "Deleted
      …" with Undo shows under the list. Undo brings the chat back, selected,
      with its draft. Left alone, the bar goes after ten seconds; Edit then
      reads Undo Delete Chat, and ⌘Z with the sidebar focused brings it back.
- [ ] Settings → General → Theme → **Match System**, then switch macOS between
      Light and Dark: every window, the quick panel and the bubble follow. The
      sidebar's sun/moon button then holds the other look.
- [ ] Press ⌘= a few times in a chat with a heading, a list, a table and a
      code block: all of them grow together, and View → Bigger Text greys out
      at 24 pt. ⌘− shrinks them, ⌘0 puts them back, and Settings → General →
      Text size shows the size each time. It holds after relaunch.
- [ ] Settings → Automations: add a weekday run for a minute or two from now.
      Its row says "next today HH:MM"; when the time passes an unread chat
      arrives and the row moves on to the next weekday. Make another for a time
      already past today as a daily run: it says "next tomorrow", not "due now".
- [ ] Leave an automation's unread chat unopened and quit LocalMind: after
      relaunch it still has its unread dot, until you open it.
- [ ] Settings → General → Hotkeys: enable the global shortcut. macOS does not
      ask for Accessibility access. Record ⌥A; the button reads "⌥ A" and stays
      that way after relaunch. ⇧A alone beeps and isn't taken.
- [ ] Press the shortcut with the pointer on a second display: the bubble
      opens there. Its screenshot button captures the screen without the
      bubble in it, and the model can read text in the screenshot.
- [ ] Copy a picture, start a mail, summon the bubble, ask for a line of text
      and press ⌘↩: macOS asks for Accessibility access once, and the bubble
      says the answer is copied. With access given, ⌘↩ puts it in the mail,
      and ⌘V then pastes the picture.
- [ ] Turn LocalMind off in Privacy & Security → Screen Recording and press the
      bubble's screenshot button: a notice explains why, and **Open Settings**
      goes to that pane.
- [ ] Select a paragraph in Safari or Notes → right-click → Services →
      **Summarize with LocalMind**. A chat opens titled "Summary: …", the text
      folded as "Selected text", and a summary streams in. **Ask LocalMind**
      in the same menu sends the selection as a plain question.
- [ ] Select a sentence with mistakes in Mail or TextEdit → right-click →
      Services → **Correct Spelling and Grammar with LocalMind**. A small
      window by the pointer says "Correcting…", then the sentence is replaced;
      ⌘Z brings it back. Stop leaves it as it was, and with no model running
      the window says so.
- [ ] Select a PDF in the Finder → right-click → Services → **Summarize with
      LocalMind**. A new chat opens with the file and "Summarize this.", and
      sends itself once the file is read. The same with LocalMind closed.
- [ ] Settings → Providers: start pulling a model, switch to another Settings
      tab and back, then close Settings and reopen it. The download is still
      running and finishes; the model appears in the list.
- [ ] Ask for a long answer and switch to another app. When it's done, a
      notification names the chat and the Dock icon shows 1. Click the
      notification: the chat opens and the badge clears. Turn the setting off
      in Settings → General → Notifications: only the badge comes.

## 8. Updates (2 min)

- [ ] **LocalMind → Check for Updates…** completes without error.
- [ ] Settings → About: turn **Check for updates automatically** off, relaunch:
      it's still off, and `defaults read RS.LocalAIHelper SUEnableAutomaticChecks`
      prints 0. **Check for Updates Now** runs a check.
- [ ] `SUPublicEDKey` is set in `Config/Info.plist`. **If it is not, updates are
      only protected by the Developer ID signature and this is a release
      blocker** — generate the key with Sparkle's `generate_keys` and add it.

---

## Remote MCP servers (only when you have one)

Untested against a live authorization server — treat the first real sign-in as
a trial rather than a regression check.

- [ ] Add an HTTP MCP server that requires OAuth. Menu → **Sign In…** opens the
      browser; approving returns to the app and the server connects.
- [ ] Its tools appear and can be called.
- [ ] Quit and relaunch: still signed in (the token is in the Keychain).
- [ ] **Sign Out** and confirm the server stops authenticating.
- [ ] Delete a signed-in server and add it again under the same name: it asks you to sign in again.
- [ ] Give a server an environment variable or header, quit and relaunch: it still connects, `defaults read RS.LocalAIHelper mcpServerConfigs` shows the value blank, and Keychain Access has a "com.localmind.app.mcp-secrets" item.

---

## Recording results

Note the build (`git rev-parse --short HEAD`), the macOS version, and which
backends you exercised. A pass on Ollama says nothing about the Apple
Intelligence path — they share almost no code below the service protocol.
