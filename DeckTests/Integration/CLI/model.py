"""Stands in for a local AI server: OpenAI's chat completions, with answers that follow from the question.

  search WORDS    calls search_clipboard and reports what it found
  delete ID       calls delete_clipboard, which needs the person's yes
  tool NAME JSON  calls any tool and repeats what it returned
  script CODE     runs a script and repeats what it returned
  slowly COUNT    writes that many words bit by bit, 400 if left out
  markdown        writes one of everything
  think SECONDS   says nothing for so long
  fail            fails
  key             says with which API key it was asked
  anything else   is repeated

The model named stand-in-vision is sent pictures and says which it got.
"""

import http.server
import json
import re
import sys
import time

MARKDOWN = """# Release plan

Ship on **Friday**, after the *last* check. Run `cargo test` first, see [the guide](https://deckclip.app/docs).

1. Build the app
2. Check the signature
   - on this Mac
   - on a clean one

```rust
fn main() {
    // Says hello
    println!("Hello, {}", "Deck");
}
```

| Step | Owner | Days |
|---|---|---:|
| Build | Lin | 1 |
| 校对文案 | 小林 | 2 |

> Nothing goes out without the checksum.
"""


def question(messages):
    """What the person wrote last, without what Deck adds to it, and the pictures that came with it."""
    content = next(m["content"] for m in reversed(messages) if m["role"] == "user") or ""
    parts = content if isinstance(content, list) else [{"type": "text", "text": content}]
    text = "".join(part["text"] for part in parts if part["type"] == "text")
    text = text.split("\n\n<deck_context>")[0]
    if text.startswith(("script ", "tool ")):
        text = re.split(r"\n\n(?:Attached:|Attachment #1:)\n", text)[0]
    return text, [part["image_url"]["url"] for part in parts if part["type"] == "image_url"]


class Model(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *_):
        pass

    def answer_json(self, value, status=200):
        body = json.dumps(value).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        models = ["stand-in", "stand-in-large", "another-model", "stand-in-vision"]
        self.answer_json({"object": "list", "data": [{"id": name, "object": "model"} for name in models]})

    def do_POST(self):
        request = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        messages = request["messages"]
        asked, pictures = question(messages)
        words = asked.split()
        if words[:1] == ["fail"]:
            return self.answer_json({"error": {"message": "The stand-in was told to fail."}}, 500)

        tool = None
        delay = 0.004
        if messages[-1]["role"] == "tool":
            result = messages[-1]["content"]
            count = result.count("item_id: ") if words[:1] == ["search"] else None
            if words[:1] in (["tool"], ["script"]):
                text = result
            else:
                text = f"I found {count} clips." if count is not None else f"The tool said: {result[:160]}"
        elif words[:1] == ["search"]:
            tool = ("search_clipboard", {"query": " ".join(words[1:])})
            text = "Let me look in your history."
        elif words[:1] == ["delete"]:
            tool = ("delete_clipboard", {"item_ids": [int(words[1])]})
            text = ""
        elif words[:1] == ["tool"]:
            _, name, arguments = asked.split("\n")[0].split(maxsplit=2)
            tool = (name, json.loads(arguments))
            text = ""
        elif words[:1] == ["script"]:
            tool = ("run_script", {"code": asked.split(maxsplit=1)[1]})
            text = ""
        elif words[:1] == ["slowly"]:
            count = int(words[1]) if words[1:] and words[1].isdigit() else 400
            text = " ".join(f"word{index}" for index in range(1, count))
            delay = 0.05
        elif words[:1] == ["markdown"]:
            text = MARKDOWN
            delay = 0.01
        elif words == ["key"]:
            text = self.headers.get("Authorization", "none")
        else:
            text = f"You said: {asked.strip()}" + "".join(f"\n\nI see {picture[:26]}" for picture in pictures)

        if asked.startswith("think "):
            time.sleep(float(asked.split()[1]))
        if not request.get("stream"):
            message = {"role": "assistant", "content": text}
            return self.answer_json({"choices": [{"index": 0, "message": message, "finish_reason": "stop"}]})
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Connection", "close")
        self.end_headers()
        try:
            for start in range(0, len(text), 6):
                self.event({"content": text[start:start + 6]})
                time.sleep(delay)
            if tool:
                name, arguments = tool
                call = {"index": 0, "id": f"call_{time.monotonic_ns()}", "type": "function",
                        "function": {"name": name, "arguments": json.dumps(arguments)}}
                self.event({"tool_calls": [call]})
            self.event({}, "tool_calls" if tool else "stop")
            self.wfile.write(b"data: [DONE]\n\n")
        except BrokenPipeError:
            pass
        self.close_connection = True

    def event(self, delta, reason=None):
        chunk = {"object": "chat.completion.chunk", "choices": [{"index": 0, "delta": delta, "finish_reason": reason}]}
        self.wfile.write(f"data: {json.dumps(chunk)}\n\n".encode())
        self.wfile.flush()


if __name__ == "__main__":
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Model)
    print(server.server_port, flush=True)
    server.serve_forever()
