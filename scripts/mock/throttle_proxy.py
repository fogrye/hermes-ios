#!/usr/bin/env python3
"""A slow-network reverse proxy for the isolated dashboard (scripts/mock/audit-stack.sh), to see what the app does while a
file is still coming. Everything is forwarded as is (websockets are tunnelled); the file routes (`/api/files/download`,
`/api/files/stream`, `/api/media`, `/api/fs/read-text`, `/api/fs/read-data-url`) first wait `--delay` seconds and then deliver
their body at `--rate` bytes per second.

  scripts/mock/throttle_proxy.py --listen 19423 --target 19421 --rate 200000 --delay 1.5 [--no-length] [--fail-first N]

--no-length drops Content-Length (the app shows an indeterminate bar); --fail-first N answers the first N file requests with a
502 (the failure page and Try Again). Binds to 127.0.0.1 only; stop it with SIGTERM.
"""
import argparse
import http.client
import select
import socket
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

SLOW = ("/api/files/download", "/api/files/stream", "/api/media", "/api/fs/read-text", "/api/fs/read-data-url")
HOP = {"connection", "keep-alive", "proxy-authenticate", "proxy-authorization", "te", "trailers", "transfer-encoding", "upgrade"}

args = None
failures_left = 0
lock = threading.Lock()


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.0"

    def log_message(self, *a):
        pass

    def tunnel(self):
        up = socket.create_connection(("127.0.0.1", args.target))
        head = f"{self.command} {self.path} HTTP/1.1\r\n" + "".join(f"{k}: {v}\r\n" for k, v in self.headers.items()) + "\r\n"
        up.sendall(head.encode())
        a, b = self.connection, up
        try:
            while True:
                r, _, _ = select.select([a, b], [], [], 60)
                if not r:
                    break
                for s in r:
                    data = s.recv(65536)
                    if not data:
                        return
                    (b if s is a else a).sendall(data)
        finally:
            up.close()

    def forward(self):
        global failures_left
        if self.headers.get("Upgrade", "").lower() == "websocket":
            return self.tunnel()
        length = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(length) if length else None
        slow = self.path.split("?")[0] in SLOW
        if slow:
            with lock:
                fail = failures_left > 0
                if fail:
                    failures_left -= 1
            time.sleep(args.delay)
            if fail:
                self.send_response(502)
                self.send_header("Content-Type", "application/json")
                self.end_headers()
                self.wfile.write(b'{"detail":"throttle proxy: injected failure"}')
                return
        up = http.client.HTTPConnection("127.0.0.1", args.target, timeout=120)
        headers = {k: v for k, v in self.headers.items() if k.lower() not in HOP}
        up.request(self.command, self.path, body=body, headers=headers)
        resp = up.getresponse()
        self.send_response(resp.status)
        for k, v in resp.getheaders():
            if k.lower() in HOP or (slow and args.no_length and k.lower() == "content-length"):
                continue
            self.send_header(k, v)
        self.end_headers()
        chunk = 8192 if slow else 65536
        sent = 0
        step = max(1, args.rate // 10) if slow and args.rate else chunk
        try:
            while True:
                data = resp.read(chunk)
                if not data:
                    break
                for start in range(0, len(data), step):
                    if slow and self.client_left():
                        raise BrokenPipeError
                    piece = data[start:start + step]
                    self.wfile.write(piece)
                    sent += len(piece)
                    if slow and args.rate:
                        time.sleep(len(piece) / args.rate)
            if slow:
                print(f"done {self.path.split('?')[0]} {sent} bytes", flush=True)
        except (BrokenPipeError, ConnectionResetError):
            print(f"cancelled {self.path.split('?')[0]} after {sent} bytes", flush=True)
        finally:
            up.close()

    def client_left(self):
        """The app closed the connection (a cancelled download): its socket reads EOF."""
        readable, _, _ = select.select([self.connection], [], [], 0)
        if not readable:
            return False
        try:
            return self.connection.recv(1, socket.MSG_PEEK) == b""
        except OSError:
            return True

    do_GET = do_POST = do_PUT = do_DELETE = do_PATCH = do_HEAD = do_OPTIONS = forward



def main():
    global args, failures_left
    p = argparse.ArgumentParser()
    p.add_argument("--listen", type=int, required=True)
    p.add_argument("--target", type=int, required=True)
    p.add_argument("--rate", type=int, default=200000, help="bytes per second for file bodies (0: unlimited)")
    p.add_argument("--delay", type=float, default=1.0, help="seconds before a file request is answered")
    p.add_argument("--no-length", action="store_true")
    p.add_argument("--fail-first", type=int, default=0)
    args = p.parse_args()
    failures_left = args.fail_first
    ThreadingHTTPServer(("127.0.0.1", args.listen), Handler).serve_forever()


if __name__ == "__main__":
    main()
