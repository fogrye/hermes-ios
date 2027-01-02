#!/usr/bin/env python3
"""A no-credentials OpenAI-compatible provider for the isolated dashboard (screenshot audit and manual QA).

    mock_provider.py PORT [SCRATCH_DIR]

Hermes is configured with `provider: custom, base_url: http://127.0.0.1:PORT/v1`. The last user message picks a scripted
reply by keyword (see `scenario`): tool calls (terminal, write_file, patch, clarify), MEDIA files in SCRATCH_DIR (csv,
png, gif, pdf, python, diff), a `::preview` page, markdown of every kind, a long and a huge reply, and a slow stream.
The fixture files are written into SCRATCH_DIR at start. Pure standard library.
"""
import itertools
import json
import os
import random
import struct
import sys
import time
import zlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 18972
S = os.path.abspath(sys.argv[2] if len(sys.argv) > 2 else "/tmp/hermes-ios/audit/scratch")

SHORT = "Sure. Here is a short answer."
LONG = """# Landscape check

This paragraph is deliberately long so that it wraps over several lines on a narrow portrait screen and still takes more than one line in landscape, where the reading column is capped. It keeps going with plenty of words about nothing in particular, because the point is the wrapping, the column width and the way the heights change when the phone turns on its side.

- first item with some words that go on a little
- second item
- third item `inline code` and **bold** and *italic*

```swift
func rotate(_ phone: Phone) -> Orientation {
    let veryLongLineOfCode = phone.orientation.isLandscape ? "landscape orientation is on right now" : "portrait"
    return veryLongLineOfCode.count > 10 ? .landscape : .portrait
}
```

| Name | Portrait | Landscape | Notes |
|---|---|---|---|
| Width | 393 | 852 | wider |
| Height | 852 | 393 | shorter |

> A quote that is long enough to wrap in portrait: the quick brown fox jumps over the lazy dog, again and again.

Second paragraph follows here with another bunch of words so that the reply is clearly taller than the screen in landscape orientation, which is only about four hundred points high on most phones. Third sentence. Fourth sentence with more words.

## Section two

Final paragraph. 1. One 2. Two 3. Three.
"""
REASONING = ["The user wants the command run. ", "I should check what it prints first, ", "so I will call the terminal ",
             "tool with a plain echo, then report the output back to them."]
HUGE = "\n\n".join("Paragraph %d: " % i + "the quick brown fox jumps over the lazy dog. " * 6 for i in range(1, 40))
DIFF = """Here is the change.

```diff
--- a/rotate.py
+++ b/rotate.py
@@ -1,4 +1,5 @@
 def rotate(phone):
-    return phone.portrait
+    if phone.landscape:
+        return phone.wide
+    return phone.portrait
+    # a long line that runs past the edge of the block so the block scrolls sideways: wide, wider, widest, wide again
```
"""
PAGE = """<html><body style="font-family:-apple-system"><h2 style="color:var(--foreground)">Audit preview</h2>
<p style="color:var(--muted-foreground)">A small page drawn in place.</p>
<div style="border:1px solid var(--border);border-radius:12px;padding:12px;background:var(--card)">card</div></body></html>"""

COUNTER = itertools.count(1)


# MARK: Fixture files (pure Python: PNG via zlib, GIF with a literal-only LZW stream, a one-page PDF)

def _png(width, height, pixel):
    def chunk(kind, data):
        body = kind + data
        return struct.pack(">I", len(data)) + body + struct.pack(">I", zlib.crc32(body) & 0xFFFFFFFF)
    raw = b"".join(b"\x00" + b"".join(bytes(pixel(x, y)) for x in range(width)) for y in range(height))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))


def _gif(frames, size=48):
    palette = [(255, 255, 255), (230, 60, 60), (50, 120, 230), (30, 30, 30)]
    out = b"GIF89a" + struct.pack("<HHBBB", size, size, 0xF1, 0, 0) + b"".join(bytes(c) for c in palette)
    out += b"\x21\xFF\x0BNETSCAPE2.0\x03\x01\x00\x00\x00"
    for frame in frames:
        out += b"\x21\xF9\x04\x04" + struct.pack("<H", 20) + b"\x00\x00"
        out += b"\x2C" + struct.pack("<HHHHB", 0, 0, size, size, 0) + b"\x02"
        # min code size 2: clear = 4, end = 5; a clear after every two pixels keeps the code width at 3 bits.
        bits, count = [], 0
        def put(code):
            bits.extend((code >> i) & 1 for i in range(3))
        put(4)
        for index, pixel in enumerate(frame):
            put(pixel)
            if index % 2 == 1:
                put(4)
        put(5)
        while len(bits) % 8:
            bits.append(0)
        data = bytes(sum(bits[i + j] << j for j in range(8)) for i in range(0, len(bits), 8))
        for i in range(0, len(data), 255):
            block = data[i:i + 255]
            out += bytes([len(block)]) + block
        out += b"\x00"
    return out + b"\x3B"


def _pdf(lines):
    text = "BT /F1 20 Tf 72 720 Td 26 TL " + " ".join("(%s) Tj T*" % line for line in lines) + " ET"
    objects = [
        "<< /Type /Catalog /Pages 2 0 R >>",
        "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>",
        "<< /Length %d >>\nstream\n%s\nendstream" % (len(text), text),
        "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
    ]
    out, offsets = b"%PDF-1.4\n", []
    for number, body in enumerate(objects, 1):
        offsets.append(len(out))
        out += ("%d 0 obj\n%s\nendobj\n" % (number, body)).encode()
    xref = len(out)
    out += ("xref\n0 %d\n0000000000 65535 f \n" % (len(objects) + 1)).encode()
    out += b"".join(("%010d 00000 n \n" % offset).encode() for offset in offsets)
    return out + ("trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (len(objects) + 1, xref)).encode()


def write_fixtures():
    os.makedirs(S, exist_ok=True)
    def put(name, data):
        path = os.path.join(S, name)
        raw = data if isinstance(data, bytes) else data.encode()
        # A restart must not touch a file the app already delivered (it would show "Changed on the host").
        if os.path.exists(path) and open(path, "rb").read() == raw:
            return
        with open(path, "wb") as handle:
            handle.write(raw)
    put("data.csv", "name,city,amount,note\n" + "".join(
        "Person %d,City %d,%d.50,a longer note for row number %d\n" % (i, i % 7, i * 13, i) for i in range(1, 40)))
    put("pic.png", _png(320, 200, lambda x, y: ((x * 255) // 320, (y * 255) // 200, 140)))
    frames = [[(1 if (x // 8 + y // 8 + shift) % 2 == 0 else 2) for y in range(48) for x in range(48)] for shift in range(4)]
    put("anim.gif", _gif(frames))
    put("doc.pdf", _pdf(["Landscape audit document", "Page one of one.", "The quick brown fox jumps over the lazy dog."]))
    def card(name, phone):
        first, last = name.split()
        return ("BEGIN:VCARD\r\nVERSION:3.0\r\nN:%s;%s;;;\r\nFN:%s\r\nORG:Analytical Engines\r\nTITLE:Engineer\r\n"
                "TEL;TYPE=CELL:%s\r\nEMAIL;TYPE=WORK:%s@example.com\r\nADR;TYPE=HOME:;;12 Main St;London;;N1 1AA;UK\r\n"
                "END:VCARD\r\n" % (last, first, name, phone, first.lower()))
    put("contact.vcf", card("Ada Lovelace", "+44 20 7946 0123"))
    put("contacts.vcf", card("Ada Lovelace", "+44 20 7946 0123") + card("Grace Hopper", "+1 202 555 0142"))
    put("approval-marker.txt", "marker\n")
    put("code.py", "def rotate(phone):\n    return phone.landscape\n\n\nclass Phone:\n    landscape = True\n")


# MARK: Scenarios

def scenario(u):
    """keyword -> (tool steps, final text); a step is (tool name, arguments)."""
    n = next(COUNTER)
    if u == "compactsummary":
        return [], "Summary of the earlier conversation: the user asked for long and short replies about numbered topics and the assistant answered each in turn."
    if u == "titledelegated":
        return [], '{"title": "Delegated tasks"}'
    if u.startswith("[async delegation"):   # Hermes tells the parent a child ended (the message quotes goals and summaries): a plain answer
        return [], "Noted, thanks."
    # delegate_task: the parent spawns four children; each child's own model call is told apart by its goal (the child's
    # first user message), so the four end differently: fast, slow through a few tools, failed, and one that runs until stopped.
    if "spawnagents calm" in u:   # a second delegation whose two agents both complete: its card folds
        return [("delegate_task", {"tasks": [
            {"goal": "Summarise the README in desktop/", "context": "Two sentences."},
            {"goal": "Summarise the changelog in desktop/", "context": "Two sentences."},
        ]})], "Two agents are on it."
    if "spawnagents" in u:
        last = "until stopped" if "spawnagents held" in u else "for prompt.queue examples"
        return [("delegate_task", {"tasks": [
            {"goal": "Summarise the README in desktop/", "context": "Two sentences."},
            {"goal": "Find prompt.queue calls in hermes-ios/", "context": "Search the sources."},
            {"goal": "Check the published docs for prompt.queue examples", "context": "Look at the docs site."},
            {"goal": "Check the CLI and the TUI " + last, "context": "Both terminal front ends."},
        ]})], "Four agents are on it. I'll report back when they finish."
    if "summarise the readme in desktop" in u:
        return [], "The README covers setup and the audit flow."
    if "summarise the changelog in desktop" in u:
        return [], "The changelog lists three releases."
    if "find prompt.queue calls in hermes-ios" in u:
        return [("search_files", {"pattern": "prompt.queue", "path": S}), ("search_files", {"pattern": "queue", "path": S}),
                ("search_files", {"pattern": "landscape", "path": S})], "Found 4 calls in 2 files."
    if "check the cli and the tui" in u:
        return [], "Both front ends still call prompt.queue."
    if "mcpenable" in u:   # the connection card: Hermes asks before it enables a configured MCP server (audit-stack.sh seeds `audit-mcp`)
        return [("manage_connections", {"action": "enable", "connectors": [{"name": "audit-mcp", "mcp": True}]})], "The MCP server is on."
    if "sudoask" in u:   # the terminal tool asks for the sudo password (a masked input card)
        return [("terminal", {"command": "sudo -k true"})], "Done."
    if "secretask" in u:   # a skill that needs an API key: the gateway asks for it (a masked `secret` card); audit-stack.sh seeds the skill
        return [("skill_view", {"name": "audit-secret"})], "The skill is ready."
    if "futureask" in u:   # a request kind this app does not know (audit-stack.sh's test plugin registers it): the generic card
        return [("read_file", {"path": S + "/future-marker.txt"})], "Done."
    if "emojireply" in u:   # emoji, ZWJ sequences, flags and combining marks in prose and in a list
        return [], "Party 🎉🥳 family 👨‍👩‍👧‍👦 flags 🇺🇦🇯🇵 skin 👍🏽 combining e\u0301 n\u0303\n\n- 🍎 apple\n- 🍌 banana\n- 🧪 test tube"
    if "rtlreply" in u:   # right-to-left prose mixed with Latin and a number
        return [], "مرحبا بك في هيرميس، هذا اختبار للنص من اليمين إلى اليسار with some English 123 inside.\n\nשלום עולם, זו בדיקה.\n\n1. ראשון\n2. שני"
    if "codeonly" in u:   # a reply that is one fenced block and nothing else
        return [], "```python\ndef rotate(phone):\n    return phone.landscape\n```"
    if "blankreply" in u:   # whitespace only
        return [], " \n"
    if "wideline" in u:   # one unbreakable 400-character token (a hash, a URL) in prose and in a code span
        return [], "Token: " + "a1b2c3d4e5" * 40 + " end.\n\nSpan: `" + "x" * 160 + "`"
    if "drip" in u or "ragged" in u or "midreset" in u or "endless" in u:   # a steady stream of the long answer (drip), with irregular stalls (ragged), cut off by a dropped connection (midreset), or over and over until the app stops it (endless)
        return [], LONG
    if "hold" in u or "stall" in u:   # a turn that never ends on its own (`hold`: one chunk; `stall`: no text at all), until the app stops it
        return [], LONG
    if "endfence" in u:   # the reply ends in a fenced code block (no prose after it)
        return [], "Here is the helper you asked about, with a short intro that streams slowly so the cursor shows on the prose before the block arrives.\n\n```python\ndef rotate(phone):\n    return phone.landscape\n\n\nclass Phone:\n    landscape = True\n```"
    if "endtable" in u:   # the reply ends in a table
        return [], "Here is the comparison, introduced in prose first so the cursor has a paragraph to follow.\n\n| Name | Value |\n| --- | --- |\n| alpha | 1 |\n| beta | 2 |\n| gamma | 3 |"
    if "clarify" in u and "typed" in u:   # an open-ended question (no choices): the card has a text field
        return [("clarify", {"questions": [{"question": "What should the landscape page be called?"}]})], "Thanks, noted."
    if "clarify" in u:
        return [("clarify", {"questions": [{"question": "Which colour should the landscape be?", "choices": ["Red", "Green", "Blue"]}]})], "Thanks, noted."
    if "thinkcard" in u:   # reasoning_content deltas, then one tool call: the app joins both rows into one card
        return [("terminal", {"command": "echo reasoned-then-ran"})], "Done, I thought first and then ran it."
    if "failtool" in u:   # a terminal call that exits 1: the tool row is the failed one
        return [("terminal", {"command": "ls /nonexistent-audit-dir"})], "The listing failed."
    if "canvas" in u:   # a fenced html block: the artifacts list classes it as a canvas
        return [], "Here is a canvas.\n\n```html\n" + PAGE + "\n```"
    if "toolapprove" in u:   # a plugin asks for approval of read_file (a tool-named card, no command)
        return [("read_file", {"path": S + "/approval-marker.txt"})], "Done, the file was read."
    if "approve" in u and "docker" in u and "long" in u:   # a command far wider than the Lock Screen card (it must fade, not "…")
        return [("terminal", {"command": "docker run --rm --network host -v /srv/data:/data -e MODE=production registry.example.com/hermes/worker:latest --verbose"})], "Done."
    if "approve" in u and "docker" in u:   # a flagged command the Lock Screen may answer (container lifecycle)
        return [("terminal", {"command": "docker restart web"})], "Done."
    if "approve" in u:
        return [("terminal", {"command": "rm -rf %s/never" % S})], "Done."
    if "again" in u and "page" in u:   # writes over a file that already exists: write_file refuses it
        return [("write_file", {"path": S + "/sample.html", "content": PAGE})], "Here is the page again.\n\n::preview{file=\"%s/sample.html\"}" % S
    if "page" in u or "preview" in u:
        p = "%s/page-%d.html" % (S, n)
        return [("write_file", {"path": p, "content": PAGE})], "Here is the page.\n\n::preview{file=\"%s\"}" % p
    if "tool" in u:
        return [("terminal", {"command": "echo hello-from-landscape"})], "Done, the command ran."
    if "vcards" in u:
        return [], "Here are the contacts: MEDIA:%s/contacts.vcf" % S
    if "vcard" in u:
        return [], "Here is the contact: MEDIA:%s/contact.vcf" % S
    if "csv" in u:
        return [], "Here is the table: MEDIA:%s/data.csv" % S
    if "image" in u:
        return [], "Here is the picture.\n\nMEDIA:%s/pic.png" % S
    if "gif" in u:
        return [], "Here is the animation.\n\nMEDIA:%s/anim.gif" % S
    if "pdf" in u:
        return [], "Here is the document.\n\nMEDIA:%s/doc.pdf" % S
    if "code" in u:
        return [], "Here is the file.\n\nMEDIA:%s/code.py" % S
    if "patch" in u:
        p = "%s/patch-%d.py" % (S, n)
        return [("write_file", {"path": p, "content": "def f():\n    return 1\n"}),
                ("patch", {"path": p, "old_string": "return 1", "new_string": "return 2"})], "Patched it."
    if "diff" in u:
        return [], DIFF
    if "link" in u:
        return [], "See [the docs](https://example.com/docs) and https://example.org/page for more."
    if "huge" in u:
        return [], HUGE
    if "long" in u or "slow" in u:
        return [], LONG
    return [], SHORT


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def _json(self, obj, code=200):
        body = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path.endswith("/models"):
            self._json({"object": "list", "data": [{"id": "mock-model", "object": "model"}]})
        else:
            self._json({"ok": True})

    def do_POST(self):
        length = int(self.headers.get("Content-Length", 0))
        req = json.loads(self.rfile.read(length) or b"{}")
        user, tools_done = "", 0
        for message in reversed(req.get("messages", [])):
            if message.get("role") == "user":
                content = message.get("content")
                user = content if isinstance(content, str) else json.dumps(content)
                break
            if message.get("role") == "tool":
                tools_done += 1
        u = user.lower()
        system = next((str(m.get("content")) for m in req.get("messages", []) if m.get("role") == "system"), "")
        if "you name chat sessions" in system.lower() and ("spawnagents" in u or u.startswith("[async delegation")):
            u = "titledelegated"   # Hermes' title request for the delegation chat (its opener, or the wake-up message): a title, not "Noted, thanks."
        elif "turns to summarize" in u:   # the context compressor's own request (`/compress`, auto-compaction): a plain summary, whatever words the history holds ("hold" in "threshold" would stall it)
            u = "compactsummary"
        print("request: model=%s tools_done=%d stream=%s user=%r roles=%s last=%r" % (
            req.get("model"), tools_done, bool(req.get("stream")), u[:90], [m.get("role") for m in req.get("messages", [])],
            json.dumps(req.get("messages", [])[-1])[:300] if req.get("messages") else ""), flush=True)
        if "boom" in u and tools_done == 0:   # the provider fails: the turn stops with an error card
            self._json({"error": {"message": "The provider timed out after 120 s.", "type": "invalid_request_error"}}, 400)
            return
        if u.startswith("context:") and "published docs for prompt.queue" in u and tools_done == 0:   # a child whose provider fails: the agent ends as failed
            self._json({"error": {"message": "The docs provider rejected the request (HTTP 400).", "type": "invalid_request_error"}}, 400)
            return
        if "summarise the readme in desktop" in u or "summarise the changelog in desktop" in u:
            time.sleep(6)
        if "find prompt.queue calls in hermes-ios" in u:   # every model call of the slow child takes a few seconds
            time.sleep(4)
        if "check the cli and the tui" in u and tools_done == 0:   # the child that stays running for a good while (stoppable meanwhile)
            time.sleep(900 if "until stopped" in u else 40)
        # Keyed by the prompt: a concurrent request of another chat (the title generator, a second client's turn) must not swap
        # the script of a turn that is between its tool calls.
        if tools_done == 0 or u not in self.server.cache:
            self.server.cache[u] = scenario(u)
        steps, final = self.server.cache[u]
        delay = 900 if "hold" in u else 0.6 if "slow" in u else 0.22 if "drip" in u or "endless" in u else 0.05
        ragged = "ragged" in u   # irregular stalls (0 to 2.5 s) between chunks
        reset_after = 3 if "midreset" in u and tools_done == 0 else 0   # the provider connection dies after three chunks
        step = steps[tools_done] if tools_done < len(steps) else None
        text = "" if step else final
        if not req.get("stream"):
            self._json({"id": "c1", "object": "chat.completion", "created": 0, "model": "mock-model",
                        "choices": [{"index": 0, "message": {"role": "assistant", "content": text}, "finish_reason": "stop"}],
                        "usage": {"prompt_tokens": 5, "completion_tokens": 20, "total_tokens": 25}})
            return
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()

        def send(delta, finish=None):
            chunk = {"id": "c1", "object": "chat.completion.chunk", "created": 0, "model": "mock-model",
                     "choices": [{"index": 0, "delta": delta, "finish_reason": finish}]}
            self.wfile.write(("data: " + json.dumps(chunk) + "\n\n").encode())
            self.wfile.flush()

        send({"role": "assistant", "content": ""})
        if "stall" in u and tools_done == 0:   # the status line's "Thinking" stays: nothing streams until the turn is stopped
            time.sleep(900)
        if "thinkcard" in u and tools_done == 0:   # a thinking model's stream: `reasoning_content` before the call
            for piece in REASONING:
                send({"reasoning_content": piece})
                time.sleep(0.15)
        if step:
            send({"tool_calls": [{"index": 0, "id": "call_%d" % tools_done, "type": "function",
                                  "function": {"name": step[0], "arguments": json.dumps(step[1])}}]})
            send({}, "tool_calls")
        else:
            pieces = range(0, len(text), 12)
            for count, i in enumerate(itertools.cycle(pieces) if "endless" in u else pieces):
                send({"content": text[i:i + 12]})
                if reset_after and count + 1 >= reset_after:
                    self.wfile.flush()
                    self.connection.close()   # no [DONE], no finish: the agent sees a dropped stream
                    return
                time.sleep(random.choice([0, 0, 0.1, 2.5]) if ragged else delay)
            send({}, "stop")
        self.wfile.write(b"data: [DONE]\n\n")
        self.wfile.flush()


if __name__ == "__main__":
    write_fixtures()
    server = ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
    server.cache = {}
    server.serve_forever()
