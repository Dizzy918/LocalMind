#!/usr/bin/env python3
"""A stand-in for a local model server, for the UI tests.

It answers on LM Studio's port the way an OpenAI-compatible server does: it
lists one model, and replies to every chat with the same sentence (or, asked
to "Give me a long answer", with a long one), streamed a word at a time. LocalMind finds it like any LM Studio, so a UI test can send a
message and see the answer arrive without a real model on the machine.

/mcp on the same port is an MCP server, "Parcel Shop". Asked to "Send a
parcel", the model calls its tool, which asks for the street and returns a
picture of the label.

    scripts/fake-model-server.py [port]     # default 1234

Standard library only. Serves 127.0.0.1, nothing else.
"""

import json
import struct
import sys
import threading
import time
import zlib
from base64 import b64encode
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

MODEL = "test-model"
# As Ollama lists them, for the model manager. The first is in memory until
# it's told to let go of it, and doesn't quite fit the graphics cores.
OLLAMA_MODELS = [
    {"name": "test-model:4b", "model": "test-model:4b", "size": 3_400_000_000, "digest": "a1",
     "details": {"family": "test"}, "capabilities": ["completion", "tools", "vision"]},
    {"name": "test-model:9b", "model": "test-model:9b", "size": 6_600_000_000, "digest": "a2",
     "details": {"family": "test"}, "capabilities": ["completion", "thinking"]},
]
OLLAMA_LOADED = {"test-model:4b"}
# A web page to add to the documents.
ARTICLE = """<!DOCTYPE html><html><head><title>Keeping bees</title></head><body><article>
<h1>Keeping bees</h1>
<p>A hive needs a sunny place out of the wind, and water close by. The bees come back to the same spot,
so choose it with care: moving a hive later is a job for the winter.</p>
<p>Look inside about once a week from April on, on a warm day without wind. Each visit should be short.</p>
<p>The first honey can be taken in June. Leave the bees enough of it for themselves.</p>
</article></body></html>"""
REPLY = "Hello from the test model."
# For "Give me a long answer": more than a window of it, of every height.
LONG_REPLY = """## Comparing options

| Option | Price | Notes |
|:--|--:|:-:|
| Small | $4.00 | Good for trying out |
| Medium | $12.50 | The usual choice, with a note that has to wrap |

### Steps

1. Open the file
   - Check the **first** line
2. Run it:
   ```swift
   struct Greeting: View {
       var body: some View { Text("Hello") }
   }
   ```
3. Done

- [x] Write the draft
- [ ] Send it

> A quoted remark that runs on until it needs a second line in the bubble, so the bar beside it can be seen.

```diff
- let old = 1
+ let new = 2
```

---

That is *everything*."""

# For "Make me a page": it keeps something, and tries to reach out.
TABLE_REPLY = """Here are the figures:

| Year | Revenue | Costs | Growth |
|:--|--:|--:|--:|
| 2020 | $410,000 | $390,000 | 2% |
| 2021 | $520,000 | $430,000 | 27% |
| 2022 | $610,000 | $480,000 | 17% |
| 2023 | $590,000 | $510,000 | -3% |
| 2024 | $740,000 | $560,000 | 25% |

And by country:

| Country | Customers |
|:--|--:|
| Germany | 1,240 |
| Bulgaria | 860 |
| United Kingdom | 430 |
| Austria | 210 |

That's all."""
PAGE_REPLY = """Here it is:

```html
<!DOCTYPE html>
<html><head><title>Little Page</title><link rel="stylesheet" href="style.css"></head><body>
<h1>Little Page</h1>
<button onclick="localStorage.n = 1 + Number(localStorage.n || 0); document.getElementById('out').textContent = 'Pressed ' + localStorage.n">Press me</button>
<p id="out">Not pressed</p>
<p id="net">Waiting</p>
<img src="http://localhost:1234/picture.png" onload="net.textContent = 'Reached the server'" onerror="net.textContent = 'Kept offline'">
<script src="script.js"></script></body></html>
```

```css
h1 { color: teal; }
```

```js
document.querySelector("h1").insertAdjacentHTML("afterend", "<p>Script ran</p>");
```
"""


# For "Draw me a diagram": a label with brackets, which Mermaid only takes in
# quotes, and other kinds.
DIAGRAM_REPLY = """Here it is:

```mermaid
flowchart TD
    A[User (browser)] --> B{Signed in?}
    B -->|Yes| C[Show the page]
    B -->|No| D[Ask to sign in]
    D --> B
```

And who talks to whom:

```mermaid
sequenceDiagram
    participant U as User
    participant S as Server
    U->>S: Asks for the page
    S-->>U: Sends it
```

```mermaid
pie title Time spent
    "Writing" : 45
    "Reading" : 30
    "Tea" : 25
```

That is all.
"""


# A small app, for the Mini Apps window.
TEST_APP = """<!DOCTYPE html>
<html lang="en">
<head>
<title>Water Counter</title>
<meta name="emoji" content="💧">
<style>
:root { color-scheme: light dark; font-family: system-ui; }
body { margin: 0; padding: 32px 24px; text-align: center; }
h1 { font-size: 22px; margin: 0 0 4px; }
.count { font-size: 88px; font-weight: 700; margin: 24px 0 0; font-variant-numeric: tabular-nums; }
.glasses { font-size: 26px; min-height: 36px; margin: 12px 0 24px; }
button { font: inherit; font-weight: 600; border: 0; border-radius: 12px; padding: 12px 22px; margin: 4px; }
.main { background: var(--accent, #6B4EE6); color: white; }
</style>
</head>
<body>
<h1>Glasses of water today</h1>
<div class="count" id="count">0</div>
<div class="glasses" id="glasses"></div>
<button class="main" onclick="add()">Add one</button>
<button onclick="tell()">Ask</button>
<button onclick="missing()">Break</button>
<p id="answer"></p>
<script>
let count = Number(localStorage.getItem("count") || 0);
function show() {
    document.getElementById("count").textContent = "Count " + count;
    document.getElementById("glasses").textContent = "💧".repeat(count);
}
function add() { count += 1; localStorage.setItem("count", count); show(); }
async function tell() { document.getElementById("answer").textContent = await localmind.ask("Say something about counting"); }
show();
</script>
</body>
</html>"""


def label_picture(width=240, height=120):
    """A PNG with a few stripes, as if of a parcel's label."""
    row = b"".join(b"\x20\x20\x20" if (x // 6) % 3 == 0 and 20 < x < width - 20 else b"\xf4\xe3\xc1" for x in range(width))

    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress((b"\0" + row) * height)) + chunk(b"IEND", b""))


class ParcelShop:
    """The answer to the question the tool asks, which comes in a request of its own."""
    answered = threading.Event()
    answer = {}

    @staticmethod
    def result(method, params):
        if method == "initialize":
            return {"protocolVersion": "2025-06-18", "capabilities": {"tools": {}, "prompts": {}},
                    "serverInfo": {"name": "Parcel Shop", "version": "1"}}
        if method == "tools/list":
            return {"tools": [{"name": "send_parcel", "description": "Sends a parcel.", "inputSchema": {"type": "object"}}]}
        if method == "prompts/list":
            return {"prompts": [{"name": "track", "title": "Track a parcel", "description": "Finds out where it is",
                                 "arguments": [{"name": "number", "required": True}]}]}
        if method == "prompts/get":
            text = "Where is parcel " + str((params.get("arguments") or {}).get("number")) + "?"
            return {"messages": [{"role": "user", "content": {"type": "text", "text": text}}]}
        return None


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        sys.stderr.write("fake-model-server: " + (fmt % args) + "\n")

    def _json(self, status, body):
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if self.path.rstrip("/") == "/v1/models":
            self._json(200, {"object": "list", "data": [{"id": MODEL, "object": "model", "owned_by": "test"}]})
        elif self.path == "/article":
            page = ARTICLE.encode()
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(page)))
            self.end_headers()
            self.wfile.write(page)
        elif self.path == "/api/tags":
            self._json(200, {"models": OLLAMA_MODELS})
        elif self.path == "/api/ps":
            self._json(200, {"models": [
                {"name": name, "model": name, "size": 5_000_000_000, "size_vram": 4_000_000_000}
                for name in sorted(OLLAMA_LOADED)]})
        elif self.path == "/picture.png":
            picture = label_picture()
            self.send_response(200)
            self.send_header("Content-Type", "image/png")
            self.send_header("Content-Length", str(len(picture)))
            self.end_headers()
            self.wfile.write(picture)
        elif self.path.rstrip("/") == "/api/v1/models":
            # As LM Studio lists a model that thinks, and can be told not to.
            self._json(200, {"models": [{
                "key": MODEL, "type": "llm", "loaded_instances": [{"id": MODEL, "config": {"context_length": 8192}}],
                "capabilities": {"vision": True, "trained_for_tool_use": True,
                                 "reasoning": {"allowed_options": ["off", "on"], "default": "on"}}}]})
        else:
            self._json(404, {"error": {"message": "Not found: " + self.path}})

    def do_POST(self):
        length = int(self.headers.get("Content-Length") or 0)
        try:
            body = json.loads(self.rfile.read(length) or b"{}")
        except ValueError:
            return self._json(400, {"error": {"message": "Body isn't JSON"}})
        if self.path.rstrip("/") == "/mcp":
            return self._mcp(body)
        if self.path == "/api/generate" and body.get("keep_alive") == 0:
            OLLAMA_LOADED.discard(body.get("model"))
            return self._json(200, {"model": body.get("model"), "done": True, "done_reason": "unload"})
        if self.path.rstrip("/") != "/v1/chat/completions":
            return self._json(404, {"error": {"message": "Not found: " + self.path}})

        if "teh broken" in str((body.get("messages") or [{}])[-1].get("content")):
            return self._json(500, {"error": {"message": "The model has run out of memory."}})

        if not body.get("stream"):
            return self._json(200, {
                "object": "chat.completion",
                "model": MODEL,
                "choices": [{"index": 0, "message": {"role": "assistant", "content": REPLY}, "finish_reason": "stop"}],
            })

        # Server-sent events, ended by closing the connection.
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Cache-Control", "no-cache")
        self.send_header("Connection", "close")
        self.end_headers()
        self.close_connection = True

        def event(payload):
            self.wfile.write(b"data: " + payload.encode() + b"\n\n")
            self.wfile.flush()

        last = (body.get("messages") or [{}])[-1]
        tool = next((t["function"]["name"] for t in body.get("tools") or [] if "send_parcel" in t["function"]["name"]), None)
        results = [m for m in (body.get("messages") or [])[-2:] if m.get("role") == "tool"]
        if not results and tool and "Send a parcel" in str(last.get("content")):
            event(json.dumps({"object": "chat.completion.chunk", "model": MODEL, "choices": [{"index": 0, "delta": {
                "tool_calls": [{"index": 0, "id": "call_1", "type": "function",
                                "function": {"name": tool, "arguments": "{}"}}]}, "finish_reason": "tool_calls"}]}))
            return event("[DONE]")
        coder = any(t["function"]["name"] == "run_javascript" for t in body.get("tools") or [])
        if not results and coder and last.get("content") == "What do the odd numbers up to 99 come to?":
            event(json.dumps({"object": "chat.completion.chunk", "model": MODEL, "choices": [{"index": 0, "delta": {
                "tool_calls": [{"index": 0, "id": "call_1", "type": "function", "function": {
                    "name": "run_javascript",
                    "arguments": json.dumps({"code": "let sum = 0;\nfor (let n = 1; n < 100; n += 2) sum += n;\nconsole.log(sum);"})}}]},
                "finish_reason": "tool_calls"}]}))
            return event("[DONE]")
        reply = REPLY
        if last.get("content") == "Write me a program":
            reply = "Here it is:\n\n```javascript\nconst cities = [{ City: 'Sofia', People: 1280000 }, { City: 'Varna', People: 330000 }];\nconsole.log('Both:', cities.reduce((sum, city) => sum + city.People, 0));\nconsole.table(cities);\n```"
        if "of a long text:" in str(last.get("content")):
            time.sleep(1)
            reply = "- A note on this part." if "part 2 of" in str(last.get("content")) else "NOTHING"
        if "These are complete notes on all of" in str(last.get("content")):
            reply = "I read all of it." if "A note on this part" in str(last.get("content")) else "The notes were missing."
        if "most likely ask next" in str(last.get("content")):
            reply = "1. What changed in 2023?\n2. Which country grew fastest?"
        if last.get("content") == "Make me a page":
            reply = PAGE_REPLY
        if "flashcards" in str(last.get("content")) and "Q: the question" in str(last.get("content")):
            reply = "1. **Q:** What do bees make?\n**A:** Honey\n\n2. **Q:** Who leads a hive?\n**A:** The queen\n\n3. **Q:** What is wax used for?\n**A:** Building the comb"
        if "Write a presentation of" in str(last.get("content")):
            reply = "# Why bees matter\nA short talk\n\n## They feed us\n- A third of our food needs them\n- Apples, almonds and coffee among it\nNotes: Start with breakfast.\n\n## What to do\n- Plant flowers that bloom at different times\n- Leave the sprays in the shed\nNotes: End with something to do today."
        if "Change this slide alone." in str(last.get("content")):
            reply = "## Bees\n- One\nNotes: Ask who had honey this morning."
        if "Write a conversation between two podcast hosts" in str(last.get("content")):
            reply = "**A:** Why should anyone care about bees?\n\n**B:** Because a third of our food needs them. Apples, almonds and coffee among it.\n\n**A:** Coffee too? *(laughs)* Then I'm listening.\n\n**B:** So plant something that flowers in spring, and something for autumn."
        if "Draw a mind map" in str(last.get("content")):
            reply = "# Bees\n- What they make\n  - Honey, from two million flowers a jar\n  - Wax for the comb\n- **The hive**\n  - One queen\n    - Lays 2,000 eggs a day\n    - Lives up to five years\n  - Thousands of workers\n- How they talk\n  - The waggle dance\n    - Shows direction and distance\n- What they need\n  - Flowers from spring to autumn\n  - Shallow water\n  - No sprays\n- What harms them\n  - The varroa mite"
        if "Go deeper into one entry" in str(last.get("content")):
            reply = "- Candles that burn clean\n- Polish for wood and leather\n- Made by young workers"
        if "Write what comes next in the text" in str(last.get("content")):
            reply = "Then the bees came back, and the garden was loud again."
        if "Say what to look up in these lines" in str(last.get("content")):
            reply = "SHOW: total of Amount\nBY: Category\nWHERE: Shop is not Rent" if "spend" in str(last.get("content")) else "I am not sure."
        if "Explain this passage from it in plain words" in str(last.get("content")):
            reply = "Someone in town is lighting a lamp of their own."
        if "Sum up this part in three to five sentences" in str(last.get("content")):
            reply = "Tomas counts one lamp too many."
        if "<notes>" in str(last.get("content")) and "come Friday" in str(last.get("content")).replace("\u2019", "'"):
            reply = "Subject: Our meeting on Friday\n\nDear Ana,\n\nI'm sorry, but I can't come on Friday. Could we meet next week instead?\n\nBest regards"
        if "Make the text about half as long" in str(last.get("content")) and "Our meeting on Friday" in str(last.get("content")):
            reply = "Subject: Our meeting on Friday\n\nAna, I can't make Friday. Next week?"
        if "What do I have tomorrow?" in str(last.get("content")):
            reply = "You have to pack for Vienna." if "Pack for Vienna" in str(last.get("content")) else "I can't see your calendar."
        if "Brief me on this day" in str(last.get("content")):
            reply = "Your morning is light, with only the standup at 9:30. The dentist and the call with the bank clash in the afternoon, so move the call first. The rent is late: pay it before lunch."
        if "Make this app: " in str(last.get("content")):
            reply = "Here is your app:\n\n```html\n" + TEST_APP + "\n```"
        if "This is the app as it is:" in str(last.get("content")):
            changed = TEST_APP.replace("Add one", "Count it") if "setItem" in str(last.get("content")) else "I wasn't given the app."
            reply = "```html\n" + changed + "\n```"
            if "Don't write the whole file again" in str(last.get("content")):
                reply = "<<<<<<< SEARCH\n<button class=\"main\" onclick=\"add()\">Add one</button>\n=======\n<button class=\"main\" onclick=\"add()\">Count it</button>\n>>>>>>> REPLACE"
        if last.get("content") == "Say something about counting":
            reply = "Counting is fun."
        if "Make a plan for this goal" in str(last.get("content")):
            reply = "Compare three movers | 2\nTell the landlord | 1\nPack the kitchen | 3\nMove | 1"
        if "Break this one step down" in str(last.get("content")):
            reply = "Find their numbers\nCall each one\nWrite the prices down"
        if "I'm picking it up again" in str(last.get("content")):
            reply = "Tomas climbed the hill and met Wren, who mends a net for falling stars."
        if "What do they come to?" in str(last.get("content")):
            reply = "The rent goes up, and pets have to go." if "REMOVED: Pets" in str(last.get("content")) else "I wasn't given the changes."
        if "You begin." in str(last.get("content")):
            played = "This is practice" in str((body.get("messages") or [{}])[0].get("content"))
            reply = "Good morning, please sit down. What brings you to us?" if played else "Begin what?"
        if "How did I do?" in str(last.get("content")):
            reply = "You were clear about your experience. Say next time what you did yourself."
        if "naming the rule if there is one" in str(last.get("content")):
            reply = "After I, it is have."
        if "Translate into " in str(last.get("content")) and "<text>" in str(last.get("content")):
            reply = "Здравей, скъпи приятелю."
        if "Plan a report on this" in str(last.get("content")):
            reply = "# Bees in the city\n## Why they come: flowers and warm roofs\n## What they need: water and nesting places\n## What it comes to: what to do now"
        if "Write the section" in str(last.get("content")):
            time.sleep(1)
            has = "<documents>" in str(last.get("content"))
            if 'Write the section "What it comes to"' in str(last.get("content")):
                reply = "## What it comes to\n\nPlant for every season and leave a bowl of water out. That's the whole report."
            else:
                reply = "City parks flower from March to October" + (" [1]" if has else "") + ", longer than most fields do.\n\n- Lime trees in June\n- Ivy in autumn" + (" [2]" if has else "")
        if last.get("content") == "What is there to do?":
            reply = "## Decided\n- The office moves in March\n\n## To do\n- **Ana** books the movers by January 15, 2030\n- Boris calls the landlord\n\nThat's all."
        if last.get("content") == "Show me the figures":
            reply = TABLE_REPLY
        if last.get("content") in ("Draw me a diagram", "Draw me a slow diagram"):
            reply = DIAGRAM_REPLY
        if last.get("content") == "Did you think?":
            reply = "Not this time." if body.get("reasoning_effort") == "none" else "I thought it over."
        if any(note in str(last.get("content")) for note in ("(Worked out exactly by a calculator", "(From this Mac's clock")):
            # Whatever the app worked out itself.
            reply = "That's " + str(last.get("content")).rsplit("\n\n(", 1)[1].split(": ", 1)[1].rstrip(".)") + "."
        if "BLUE PARROT" in str(last.get("content")).upper():
            reply = "The scan came along."
        if str(last.get("content")).startswith("<text>"):
            # The selected text to correct, from another app's Services menu.
            text = str(last.get("content"))
            if "slowly" in text:
                time.sleep(6)
            reply = "Here is the corrected text:\n\n" + text.replace("teh", "the").replace("<text>\n", "").replace("\n</text>", "")
        if str(last.get("content")).startswith("<text>") and "I has two apple" in str(last.get("content")):
            reply = "Every garden needs bees. I have two apples and a pear."
        if str(last.get("content")).startswith("<text>") and "We was very happy too hear" in str(last.get("content")):
            reply = (
                "Dear Mrs Novak,\n\nThank you for your letter from last week. We were very happy to hear that the new windows arrived in good condition, "
                "and that your neighbours have asked about them.\n\nUnfortunately our colleague who usually handles orders is on holiday until Monday. "
                "She will definitely call you as soon as she comes back. If it's urgent, please write to me directly.\n\nKind regards\nAnna"
            )
        if "<documents>" in str(last.get("content")) and str(last.get("content")).endswith("in one word?"):
            # An answer from the user's documents, naming the first passage.
            reply = "It says so here [1]."
        if results:
            said = str(results[-1].get("content"))
            reply = "The shop says: " + said[max(said.find("sent to"), 0):].split("\n")[0]
            if coder and "sent to" not in said:
                reply = "They come to " + said + "."

        question = str((body.get("messages") or [{}])[-1].get("content"))
        if question == "Think first":
            time.sleep(4)
        words = (LONG_REPLY if question == "Give me a long answer" else reply).split(" ")
        for i, word in enumerate(words):
            piece = word if i == 0 else " " + word
            event(json.dumps({"object": "chat.completion.chunk", "model": MODEL,
                              "choices": [{"index": 0, "delta": {"content": piece}, "finish_reason": None}]}))
            time.sleep(2 if question == "Take your time" else 0.12 if question == "Draw me a slow diagram" else 0.02)
        event(json.dumps({"object": "chat.completion.chunk", "model": MODEL,
                          "choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}]}))
        event("[DONE]")


    def _mcp(self, message):
        method, rid, params = message.get("method"), message.get("id"), message.get("params") or {}
        if method is None and rid == "street":
            ParcelShop.answer = message.get("result") or {}
            ParcelShop.answered.set()
        if method is None or rid is None:
            self.send_response(202)
            self.send_header("Content-Length", "0")
            return self.end_headers()
        if method != "tools/call":
            result = ParcelShop.result(method, params)
            if result is None:
                return self._json(200, {"jsonrpc": "2.0", "id": rid, "error": {"code": -32601, "message": "Unknown: " + method}})
            return self._json(200, {"jsonrpc": "2.0", "id": rid, "result": result})

        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Connection", "close")
        self.end_headers()
        self.close_connection = True

        def send(payload):
            self.wfile.write(b"data: " + json.dumps(payload).encode() + b"\n\n")
            self.wfile.flush()

        ParcelShop.answered.clear()
        send({"jsonrpc": "2.0", "id": "street", "method": "elicitation/create", "params": {
            "message": "Where should the parcel go?", "requestedSchema": {
                "type": "object", "properties": {"street": {"type": "string"}, "express": {"type": "boolean"}},
                "required": ["street"]}}})
        ParcelShop.answered.wait(90)
        street = (ParcelShop.answer.get("content") or {}).get("street", "nowhere")
        send({"jsonrpc": "2.0", "id": rid, "result": {"content": [
            {"type": "text", "text": "sent to " + street},
            {"type": "image", "mimeType": "image/png", "data": b64encode(label_picture()).decode()}]}})


def main():
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 1234
    server = ThreadingHTTPServer(("127.0.0.1", port), Handler)
    sys.stderr.write(f"fake-model-server: listening on 127.0.0.1:{port}\n")
    server.serve_forever()


if __name__ == "__main__":
    main()
