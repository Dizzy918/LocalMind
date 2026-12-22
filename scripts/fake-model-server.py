#!/usr/bin/env python3
"""A stand-in for a local model server, for the UI tests.

It answers on LM Studio's port the way an OpenAI-compatible server does: it
lists one model, and replies to every chat with the same sentence (or, asked
to "Give me a long answer", with a long one), streamed a word at a time. LocalMind finds it like any LM Studio, so a UI test can send a
message and see the answer arrive without a real model on the machine.

    scripts/fake-model-server.py [port]     # default 1234

Standard library only. Serves 127.0.0.1, nothing else.
"""

import json
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

MODEL = "test-model"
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
        else:
            self._json(404, {"error": {"message": "Not found: " + self.path}})

    def do_POST(self):
        length = int(self.headers.get("Content-Length") or 0)
        try:
            body = json.loads(self.rfile.read(length) or b"{}")
        except ValueError:
            return self._json(400, {"error": {"message": "Body isn't JSON"}})
        if self.path.rstrip("/") != "/v1/chat/completions":
            return self._json(404, {"error": {"message": "Not found: " + self.path}})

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

        question = str((body.get("messages") or [{}])[-1].get("content"))
        if question == "Think first":
            time.sleep(4)
        words = (LONG_REPLY if question == "Give me a long answer" else REPLY).split(" ")
        for i, word in enumerate(words):
            piece = word if i == 0 else " " + word
            event(json.dumps({"object": "chat.completion.chunk", "model": MODEL,
                              "choices": [{"index": 0, "delta": {"content": piece}, "finish_reason": None}]}))
            time.sleep(2 if question == "Take your time" else 0.02)
        event(json.dumps({"object": "chat.completion.chunk", "model": MODEL,
                          "choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}]}))
        event("[DONE]")


def main():
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 1234
    server = ThreadingHTTPServer(("127.0.0.1", port), Handler)
    sys.stderr.write(f"fake-model-server: listening on 127.0.0.1:{port}\n")
    server.serve_forever()


if __name__ == "__main__":
    main()
