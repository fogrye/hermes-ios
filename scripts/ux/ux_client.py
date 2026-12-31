#!/usr/bin/env python3
"""The UX lab's second client: a Hermes gateway client (`/api/ws`, JSON-RPC, newline-delimited frames) on the standard
library only, so a scenario can act as "another device" on the same dashboard the phone is signed in to, and read the
server's stored history over REST to compare it with what the app shows.

    ux_client.py --server http://127.0.0.1:19251 --token T <command> [args]

Commands (each prints one JSON document on stdout):
    create [--profile P] [--title T] [--send TEXT] [--hidden]   a new chat (optionally with a first message); prints the stored id; --hidden --title "Bot Chat" makes the agent's Bot Chat
    send ID TEXT [--wait]                            prompt.submit (the id is the stored id); --wait blocks until the turn ends
    steer ID TEXT | stop ID                          session.steer / session.interrupt
    edit ID ROW_ID TEXT [--wait]                     edit & resend of a user row: the `rewind` mutation of that row, then a plain submit
                                                     (a server without session authority: one prompt.submit with truncate_before_row_id)
    answer ID CHOICE|TEXT [--kind approval|clarify]  waits for a server request of the chat and answers it
    rename ID TITLE | pin ID [--off] | archive ID | delete ID     REST mutations (fenced: mutation-snapshot first)
    history ID                                       the stored messages (REST), compact: [{id, role, text, tool_calls}]
    sessions [--query Q]                             the chat list (REST)
    wait-idle ID [--timeout S]                       polls session.active_list until the chat has no running turn
    watch ID [--seconds S]                           prints every event of the chat for S seconds
    spam-events ID --seconds S                       attaches and leaves the chat repeatedly (churn)

As a library (`from ux_client import Gateway, Rest`), scenarios drive the same operations. Nothing here touches ~/.hermes: the
server is whatever --server says (the isolated stack).
"""
import argparse
import base64
import hashlib
import json
import os
import queue
import socket
import struct
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid


class RPCError(RuntimeError):
    """A JSON-RPC error answer: `error` is its `{code, message, data}` object, `reason` the typed refusal in `data.reason`."""

    def __init__(self, method, error):
        super().__init__("%s: %s" % (method, error))
        self.error = error

    @property
    def data(self):
        return (self.error.get("data") if isinstance(self.error, dict) else None) or {}

    @property
    def reason(self):
        return self.data.get("reason")


class Rest:
    def __init__(self, server, token):
        self.server = server.rstrip("/")
        self.token = token

    def call(self, method, path, body=None, query=None, timeout=20):
        url = self.server + path
        if query:
            url += "?" + urllib.parse.urlencode(query)
        data = json.dumps(body).encode() if body is not None else None
        request = urllib.request.Request(url, data=data, method=method)
        request.add_header("Authorization", "Bearer " + self.token)
        if data is not None:
            request.add_header("Content-Type", "application/json")
        try:
            with urllib.request.urlopen(request, timeout=timeout) as reply:
                raw = reply.read()
                return json.loads(raw) if raw else {}
        except urllib.error.HTTPError as error:
            raw = error.read()
            try:
                detail = json.loads(raw)
            except ValueError:
                detail = raw.decode("utf-8", "replace")
            raise RuntimeError("%s %s -> %d %s" % (method, path, error.code, detail))

    def ticket(self):
        return self.call("POST", "/api/auth/ws-ticket")["ticket"]

    def messages(self, stored_id, profile=None):
        out, offset = [], 0
        while True:
            query = {"limit": 200, "order": "oldest"}
            if profile:
                query["profile"] = profile
            if offset:
                query["offset"] = offset
            page = self.call("GET", "/api/sessions/%s/messages" % stored_id, query=query)
            rows = page.get("messages", [])
            out += rows
            if len(rows) < (page.get("pagination") or {}).get("limit", 200):
                return out
            offset += len(rows)

    def sessions(self, query=None):
        if query:
            return self.call("GET", "/api/sessions/search", query={"q": query, "limit": 50, "exclude_cron": "true"}).get("results", [])
        return self.call("GET", "/api/sessions", query={"limit": 100, "order": "recent", "archived": "exclude"}).get("sessions", [])

    def mutate(self, stored_id, method, fields=None, profile=None):
        """snapshot, then the write carrying its fence (the same protocol as the app's `DashboardClient.fenced`)."""
        query = {"profile": profile} if profile else {}
        snap = self.call("GET", "/api/sessions/%s/mutation-snapshot" % stored_id, query=query or None)
        fence = {
            "request_id": "ux-%d" % int(time.time() * 1000),
            "expected_revision": snap.get("runtime_revision", 0),
            "expected_generation": snap.get("runtime_generation", 0),
        }
        if method == "DELETE":
            return self.call("DELETE", "/api/sessions/%s" % stored_id, query=dict(query, **fence))
        body = dict(fields or {}, **fence)
        if profile:
            body["profile"] = profile
        return self.call(method, "/api/sessions/%s" % stored_id, body=body, query=query or None)


class Gateway:
    """One websocket to `/api/ws`. `events` collects every frame; `call` is a blocking JSON-RPC request."""

    def __init__(self, rest):
        self.rest = rest
        self.events = []
        self.requests = queue.Queue()  # server requests (approval, clarify, …) not answered yet
        self.lock = threading.Lock()
        self.pending = {}
        self.next_id = 1
        self.sock = None
        self.closed = False

    # MARK: websocket framing
    def connect(self):
        parsed = urllib.parse.urlparse(self.rest.server)
        host, port = parsed.hostname, parsed.port or 80
        sock = socket.create_connection((host, port), timeout=20)
        key = base64.b64encode(os.urandom(16)).decode()
        path = "/api/ws?ticket=" + self.rest.ticket()
        sock.sendall(("GET %s HTTP/1.1\r\nHost: %s:%d\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                      "Sec-WebSocket-Key: %s\r\nSec-WebSocket-Version: 13\r\n\r\n" % (path, host, port, key)).encode())
        head = b""
        while b"\r\n\r\n" not in head:
            chunk = sock.recv(4096)
            if not chunk:
                raise RuntimeError("websocket upgrade refused")
            head += chunk
        head, _, rest = head.partition(b"\r\n\r\n")
        if b" 101 " not in head.split(b"\r\n")[0]:
            raise RuntimeError("websocket upgrade refused: " + head.split(b"\r\n")[0].decode())
        sock.settimeout(None)
        self.sock = sock
        self.buffer = rest
        threading.Thread(target=self._reader, daemon=True).start()
        threading.Thread(target=self._pinger, daemon=True).start()
        return self

    def _read_exact(self, count):
        while len(self.buffer) < count:
            chunk = self.sock.recv(65536)
            if not chunk:
                raise EOFError
            self.buffer += chunk
        data, self.buffer = self.buffer[:count], self.buffer[count:]
        return data

    def _send_frame(self, opcode, payload):
        header = bytes([0x80 | opcode])
        length = len(payload)
        if length < 126:
            header += bytes([0x80 | length])
        elif length < 65536:
            header += bytes([0x80 | 126]) + struct.pack(">H", length)
        else:
            header += bytes([0x80 | 127]) + struct.pack(">Q", length)
        mask = os.urandom(4)
        masked = bytes(b ^ mask[i % 4] for i, b in enumerate(payload))
        with self.lock:
            self.sock.sendall(header + mask + masked)

    def _reader(self):
        message, opcode0 = b"", 1
        try:
            while True:
                first, second = self._read_exact(2)
                fin, opcode, length = first & 0x80, first & 0x0F, second & 0x7F
                if length == 126:
                    length = struct.unpack(">H", self._read_exact(2))[0]
                elif length == 127:
                    length = struct.unpack(">Q", self._read_exact(8))[0]
                payload = self._read_exact(length)
                if opcode == 9:
                    self._send_frame(10, payload)
                elif opcode == 8:
                    break
                elif opcode in (1, 2, 0):
                    if opcode:
                        message, opcode0 = payload, opcode
                    else:
                        message += payload
                    if fin:
                        self._on_message(message.decode("utf-8", "replace"))
                        message = b""
        except (EOFError, OSError):
            pass
        self.closed = True
        for waiter in list(self.pending.values()):
            waiter.put({"error": {"code": -1, "message": "socket closed"}})

    def _pinger(self):
        while not self.closed:
            time.sleep(20)
            try:
                self._send_frame(1, (json.dumps({"jsonrpc": "2.0", "id": "ux-ping-%d" % time.time(), "method": "gateway.ping", "params": {}}) + "\n").encode())
            except OSError:
                return

    def _on_message(self, text):
        for line in text.split("\n"):
            if not line.strip():
                continue
            try:
                frame = json.loads(line)
            except ValueError:
                continue
            frame["_at"] = time.time()
            if "method" in frame and isinstance(frame.get("id"), str) and frame["id"].startswith("srq-"):
                self.requests.put(frame)
            if "id" in frame and "method" not in frame and frame["id"] in self.pending:
                self.pending[frame["id"]].put(frame)
                continue
            self.events.append(frame)

    # MARK: RPC
    def call(self, method, params=None, timeout=30):
        with self.lock:
            rid = self.next_id
            self.next_id += 1
        waiter = queue.Queue()
        self.pending[rid] = waiter
        line = json.dumps({"jsonrpc": "2.0", "id": rid, "method": method, "params": params or {}}) + "\n"
        self._send_frame(1, line.encode())
        try:
            reply = waiter.get(timeout=timeout)
        except queue.Empty:
            raise RuntimeError("%s timed out" % method)
        finally:
            self.pending.pop(rid, None)
        if "error" in reply:
            raise RPCError(method, reply["error"])
        return reply.get("result", {})

    def mutate(self, runtime_id, operation, payload, revision, generation, profile=None):
        """`session.mutate`: the revision-fenced, retry-idempotent edit of a session, as the app and Desktop send it. The
        fences are what the session's resume snapshot named (`revision`, `execution_generation`); a refusal that names the
        current ones (`revision_conflict`, `stale_generation`: a turn or another viewer wrote meanwhile) is applied once
        more at those, as a new request."""
        for refences_left in (1, 0):
            params = {
                "session_id": runtime_id, "request_id": str(uuid.uuid4()), "expected_revision": revision,
                "expected_generation": generation, "operation": operation, "payload": payload,
            }
            if profile:
                params["profile"] = profile
            try:
                return self.call("session.mutate", params)
            except RPCError as refusal:
                if not refences_left or refusal.reason not in ("revision_conflict", "stale_generation") or refusal.data.get("revision") is None:
                    raise
                revision = refusal.data["revision"]
                generation = refusal.data.get("execution_generation", generation)

    def edit(self, runtime_id, resumed, row_id, text, profile=None):
        """Edit & resend of the user row `row_id`: drops that turn and everything after it, then sends `text`. A server with
        session authority (its resume answer `resumed` names the fences) refuses the truncation keys of `prompt.submit` as
        `invalid_params`; its cut is the `rewind` mutation of the row, then a plain submit (Desktop's `splitRewindSubmit`, the
        app's `GatewayClient.submit(truncating:)`). One that predates it takes both in one `prompt.submit`."""
        revision, generation = resumed.get("revision"), resumed.get("execution_generation")
        if revision is None or generation is None:
            return self.call("prompt.submit", {
                "session_id": runtime_id, "text": text, "truncate_before_row_id": row_id,
                "confirm_truncate": True, "confirm_empty_truncate": True})
        self.mutate(runtime_id, "rewind", {"target_message_id": row_id}, revision, generation, profile)
        plain = {"session_id": runtime_id, "text": text}
        if profile:
            plain["profile"] = profile
        return self.call("prompt.submit", plain)

    def reply(self, request_id, result):
        self._send_frame(1, (json.dumps({"jsonrpc": "2.0", "id": request_id, "result": result}) + "\n").encode())

    # MARK: chats
    def create(self, profile=None, title=None, hidden=False):
        params = {"source": "gui"}
        if profile:
            params["profile"] = profile
        if title:
            params["title"] = title
        if hidden:  # an agent's Bot Chat: hidden from the chat list, the profile's canonical session when titled "Bot Chat"
            params["hidden"] = True
            params["follow_profile_config"] = True
        result = self.call("session.create", params)
        return result["session_id"], result.get("stored_session_id", result["session_id"])

    def resume(self, stored_id, profile=None):
        params = {"session_id": stored_id}
        if profile:
            params["profile"] = profile
        result = self.call("session.resume", params)
        return result["session_id"], result

    def events_of(self, runtime_id, kind=None, since=0):
        out = []
        for frame in self.events:
            params = frame.get("params") or {}
            if frame.get("_at", 0) < since:
                continue
            if runtime_id and params.get("session_id") not in (runtime_id, None, ""):
                continue
            if kind and params.get("type") != kind:
                continue
            out.append(frame)
        return out

    def wait_event(self, runtime_id, kind, timeout=60, since=0):
        end = time.time() + timeout
        while time.time() < end:
            hit = self.events_of(runtime_id, kind, since)
            if hit:
                return hit[-1]
            time.sleep(0.1)
        return None

    def close(self):
        try:
            self._send_frame(8, b"")
            self.sock.close()
        except OSError:
            pass


def compact(rows):
    out = []
    for row in rows:
        out.append({
            "id": row.get("id"), "role": row.get("role"),
            "text": row.get("content") if isinstance(row.get("content"), str) else json.dumps(row.get("content")),
            "tool_calls": len(row.get("tool_calls") or []),
            "kind": row.get("display_kind"),
        })
    return out


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--server", default=os.environ.get("UX_SERVER"))
    parser.add_argument("--token", default=os.environ.get("UX_TOKEN"))
    parser.add_argument("--profile", default=None)
    sub = parser.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("create"); s.add_argument("--title"); s.add_argument("--send"); s.add_argument("--hidden", action="store_true")
    for name in ("send", "steer", "edit", "answer", "rename"):
        s = sub.add_parser(name); s.add_argument("id")
        if name == "edit":
            s.add_argument("row_id", type=int)
        s.add_argument("text")
        s.add_argument("--wait", action="store_true")
        s.add_argument("--kind", default="approval")
    for name in ("stop", "archive", "delete", "history", "pin"):
        s = sub.add_parser(name); s.add_argument("id"); s.add_argument("--off", action="store_true")
    s = sub.add_parser("sessions"); s.add_argument("--query")
    sub.add_parser("version")
    s = sub.add_parser("wait-idle"); s.add_argument("id"); s.add_argument("--timeout", type=float, default=90)
    s = sub.add_parser("watch"); s.add_argument("id"); s.add_argument("--seconds", type=float, default=10)
    s = sub.add_parser("spam-events"); s.add_argument("id"); s.add_argument("--seconds", type=float, default=10)
    args = parser.parse_args()
    if not args.server or not args.token:
        parser.error("--server and --token (or UX_SERVER / UX_TOKEN) are required")
    rest = Rest(args.server, args.token)

    def emit(value):
        print(json.dumps(value, ensure_ascii=False))

    if args.cmd == "version":
        return emit({"version": rest.call("GET", "/api/status").get("version")})
    if args.cmd == "history":
        return emit(compact(rest.messages(args.id, args.profile)))
    if args.cmd == "sessions":
        return emit([{"id": r.get("id"), "title": r.get("title"), "pinned": r.get("pinned"), "profile": r.get("profile")} for r in rest.sessions(args.query)])
    if args.cmd == "rename":
        return emit(rest.mutate(args.id, "PATCH", {"title": args.text}, args.profile))
    if args.cmd == "pin":
        return emit(rest.mutate(args.id, "PATCH", {"pinned": not args.off}, args.profile))
    if args.cmd == "archive":
        return emit(rest.mutate(args.id, "PATCH", {"archived": True}, args.profile))
    if args.cmd == "delete":
        return emit(rest.mutate(args.id, "DELETE", None, args.profile))

    gateway = Gateway(rest).connect()
    try:
        if args.cmd == "create":
            runtime, stored = gateway.create(args.profile, args.title, args.hidden)
            if args.send:
                gateway.call("prompt.submit", {"session_id": runtime, "text": args.send})
            return emit({"stored_id": stored, "runtime_id": runtime})
        if args.cmd in ("send", "steer", "edit", "stop", "answer", "wait-idle", "watch", "spam-events"):
            runtime, info = gateway.resume(args.id, args.profile)
            if args.cmd in ("send", "edit"):
                started = time.time()
                if args.cmd == "send":
                    result = gateway.call("prompt.submit", {"session_id": runtime, "text": args.text})
                else:
                    result = gateway.edit(runtime, info, args.row_id, args.text, args.profile)
                if args.wait:
                    gateway.wait_event(runtime, "message.complete", 120, started)
                return emit(result)
            if args.cmd == "steer":
                return emit(gateway.call("session.steer", {"session_id": runtime, "text": args.text}))
            if args.cmd == "stop":
                return emit(gateway.call("session.interrupt", {"session_id": runtime}))
            if args.cmd == "answer":
                # An open request is in the resume answer; a later one arrives as a server request frame.
                request = None
                for entry in info.get("open_requests") or []:
                    if entry.get("method") == args.kind:
                        request = {"id": entry["id"], "params": entry.get("params") or {}}
                if request is None:
                    try:
                        frame = gateway.requests.get(timeout=30)
                        request = {"id": frame["id"], "params": frame.get("params") or {}}
                    except queue.Empty:
                        return emit({"answered": False, "reason": "no request within 30 s"})
                if args.kind == "approval":
                    gateway.reply(request["id"], {"choice": args.text})
                else:
                    qids = [q.get("qid") for q in request["params"].get("questions", [])]
                    gateway.reply(request["id"], {"answers": {qid: args.text for qid in qids}})
                time.sleep(0.5)
                return emit({"answered": True, "request": request["id"]})
            if args.cmd == "wait-idle":
                end = time.time() + args.timeout
                while time.time() < end:
                    rows = gateway.call("session.active_list").get("sessions", [])
                    if not any(r.get("session_key") == args.id and r.get("status") not in ("idle", "", None) for r in rows):
                        return emit({"idle": True})
                    time.sleep(0.5)
                return emit({"idle": False})
            if args.cmd == "watch":
                time.sleep(args.seconds)
                return emit([f for f in gateway.events if (f.get("params") or {}).get("session_id") in (runtime, None, "")])
            if args.cmd == "spam-events":
                end, count = time.time() + args.seconds, 0
                while time.time() < end:
                    gateway.resume(args.id, args.profile)
                    count += 1
                    time.sleep(0.2)
                return emit({"attaches": count})
    finally:
        gateway.close()


if __name__ == "__main__":
    try:
        main()
    except RuntimeError as error:
        print(json.dumps({"error": str(error)}))
        sys.exit(1)
