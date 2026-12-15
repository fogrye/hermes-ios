#!/usr/bin/env python3
"""Mock Gemini Live WebSocket (`BidiGenerateContentConstrained`) for the isolated lab. Needs `websockets` (the Hermes
payload's python has it); no key, no network.

    mock_gemini_live.py [--port 19164] [--log FILE]

The URL path picks the scenario: `/<user-line>/<variant>/<sys>` (all optional, defaults `approve/plain/speak`).

  user-line   what the "user" says once the approval is announced (or the wait ran out): `approve`, `deny`, ...
  variant     plain          Gemini only transcribes the user's words
              selfreply      Gemini also answers the words itself ("Okay.")
              asktool        Gemini hands the words to Hermes (`ask_hermes(request="approve")`) after transcribing them
              asktoolfirst   ... and the tool call arrives before the transcript (Gemini transcribes late)
  sys         speak          a "[System] ..." or "[Task result] ..." text makes Gemini voice it
              ignore         Gemini says nothing for a "[System] ..." text (a "[Task result] ..." is still read word for word)

The scenario: after setup it "hears" a request (`approve please gem1` unless `?request=` says otherwise), says an
acknowledgement and calls `ask_hermes`. Then it waits up to 25 s for the app to tell it about the pending approval (a text
mentioning "approve"), voices it as `speak` says, and 2.5 s later "hears" the user line. Every frame in either direction
goes to the log (audio as a byte count).
"""
import argparse
import asyncio
import base64
import json
import math
import struct
import sys
import time
import urllib.parse

import websockets

RATE = 24000


def tone(seconds: float) -> str:
    count = int(RATE * seconds)
    pcm = b"".join(struct.pack("<h", int(0.3 * 32767 * math.sin(2 * math.pi * 440 * i / RATE))) for i in range(count))
    return base64.b64encode(pcm).decode()


class Session:
    def __init__(self, ws, log, path):
        self.ws = ws
        self.log = log
        parsed = urllib.parse.urlparse(path)
        parts = [p for p in parsed.path.split("/") if p]
        self.user_line = parts[0] if len(parts) > 0 else "approve"
        self.variant = parts[1] if len(parts) > 1 else "plain"
        self.sys_mode = parts[2] if len(parts) > 2 else "speak"
        query = urllib.parse.parse_qs(parsed.query)
        self.request = query.get("request", ["approve please gem1"])[0]
        self.announced = asyncio.Event()
        self.announcement = ""
        self.started = False

    def note(self, kind, **fields):
        line = json.dumps({"t": round(time.time(), 3), "kind": kind, **fields})
        print(line, flush=True)
        if self.log:
            self.log.write(line + "\n")
            self.log.flush()

    async def send(self, object_):
        self.note("out", **{k: v for k, v in object_.items()})
        await self.ws.send(json.dumps(object_).encode())  # Gemini sends its JSON as binary frames

    async def user_says(self, text):
        await self.send({"serverContent": {"inputTranscription": {"text": text}}})

    async def model_says(self, text, seconds=1.0, complete=True, tool=None):
        content = {
            "modelTurn": {"parts": [{"inlineData": {"mimeType": f"audio/pcm;rate={RATE}", "data": tone(seconds)}}]},
            "outputTranscription": {"text": text},
        }
        await self.send({"serverContent": content})
        if tool:
            name, args = tool
            await self.send({"toolCall": {"functionCalls": [{"id": f"call-{name}-{int(time.time() * 1000)}", "name": name, "args": args}]}})
        if complete:
            await self.send({"serverContent": {"turnComplete": True}})

    async def tool_call(self, name, args):
        await self.send({"toolCall": {"functionCalls": [{"id": f"call-{name}-{int(time.time() * 1000)}", "name": name, "args": args}]}})

    async def scenario(self):
        await asyncio.sleep(2.0)
        await self.user_says(self.request)
        await asyncio.sleep(0.4)
        await self.model_says("Sure, I'll check.", 0.8, tool=("ask_hermes", {"request": self.request}))
        try:
            await asyncio.wait_for(self.announced.wait(), 25)
            self.note("scenario", announced=True, text=self.announcement)
        except asyncio.TimeoutError:
            self.note("scenario", announced=False)
        await asyncio.sleep(2.5)
        line = self.user_line
        if self.variant == "asktoolfirst":
            await self.tool_call("ask_hermes", {"request": line})
            await asyncio.sleep(0.5)
            await self.user_says(line)
        else:
            await self.user_says(line)
            if self.variant == "selfreply":
                await asyncio.sleep(0.3)
                await self.model_says("Okay.", 0.5)
            elif self.variant == "asktool":
                await asyncio.sleep(0.5)
                await self.tool_call("ask_hermes", {"request": line})
        self.note("scenario", said=line, variant=self.variant)

    async def on_message(self, raw):
        text = raw if isinstance(raw, str) else raw.decode()
        try:
            frame = json.loads(text)
        except ValueError:
            self.note("in", unparsed=text[:200])
            return
        if "setup" in frame:
            self.note("in", setup=True)
            await self.ws.send(json.dumps({"setupComplete": {}}).encode())
            if not self.started:
                self.started = True
                asyncio.create_task(self.scenario())
            return
        realtime = frame.get("realtimeInput")
        if realtime and "audio" in realtime:
            return  # microphone frames: not logged one by one
        self.note("in", **frame)
        text_in = (realtime or {}).get("text")
        if not text_in:
            return
        if text_in.startswith("[Task result]"):
            said = text_in[len("[Task result]"):].strip()
            if "approve" in said.lower():
                self.announcement = text_in
                self.announced.set()
            await self.model_says(said, 1.0)
        elif text_in.startswith("[System]"):
            if "approve" in text_in.lower():
                self.announcement = text_in
                self.announced.set()
            if self.sys_mode == "speak":
                await self.model_says("Hermes needs your approval. Say approve or deny.", 1.0)

    async def handle(self):
        try:
            async for raw in self.ws:
                await self.on_message(raw)
        except websockets.ConnectionClosed:
            pass
        self.note("closed")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=19164)
    parser.add_argument("--log")
    args = parser.parse_args()
    log = open(args.log, "a") if args.log else None

    async def run():
        async def handler(ws):
            session = Session(ws, log, ws.request.path)
            session.note("connected", path=ws.request.path, variant=session.variant, user_line=session.user_line,
                         sys=session.sys_mode)
            await session.handle()

        async with websockets.serve(handler, "127.0.0.1", args.port):
            print(f"mock gemini live on ws://127.0.0.1:{args.port}", flush=True)
            await asyncio.Future()

    try:
        asyncio.run(run())
    except KeyboardInterrupt:
        sys.exit(0)


if __name__ == "__main__":
    main()
