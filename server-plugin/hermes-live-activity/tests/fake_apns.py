"""A fake APNs server for the tests: HTTP/2 over TLS (self-signed certificate) or, for `curl --http2-prior-knowledge`, in
cleartext. It records every request and answers through a `responder`.

Run standalone to try the plugin by hand:  python fake_apns.py [port]   (cleartext, answers 200 to everything)
"""

from __future__ import annotations

import asyncio
import datetime
import json
import ssl
import sys
import tempfile
import threading
from dataclasses import dataclass, field
from pathlib import Path
from typing import Callable

import h2.config
import h2.connection
import h2.events
import h2.settings
from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.x509.oid import NameOID


@dataclass
class Received:
    method: str
    path: str
    headers: dict[str, str]
    body: bytes

    @property
    def json(self) -> dict:
        return json.loads(self.body)

    @property
    def token(self) -> str:
        return self.path.rsplit("/", 1)[-1]


Responder = Callable[[Received], tuple[int, dict | None, dict[str, str]]]


def ok(_: Received) -> tuple[int, dict | None, dict[str, str]]:
    return 200, None, {"apns-id": "00000000-0000-0000-0000-000000000001"}


def make_certificate(directory: Path) -> tuple[Path, Path]:
    key = ec.generate_private_key(ec.SECP256R1())
    name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "localhost")])
    now = datetime.datetime.now(datetime.timezone.utc)
    certificate = (
        x509.CertificateBuilder().subject_name(name).issuer_name(name).public_key(key.public_key())
        .serial_number(x509.random_serial_number()).not_valid_before(now - datetime.timedelta(days=1))
        .not_valid_after(now + datetime.timedelta(days=2))
        .add_extension(x509.SubjectAlternativeName([x509.DNSName("localhost"), x509.IPAddress(__import__("ipaddress").ip_address("127.0.0.1"))]), False)
        .sign(key, hashes.SHA256())
    )
    cert_path, key_path = directory / "cert.pem", directory / "key.pem"
    cert_path.write_bytes(certificate.public_bytes(serialization.Encoding.PEM))
    key_path.write_bytes(key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption()))
    return cert_path, key_path


@dataclass
class FakeApns:
    responder: Responder = ok
    tls: bool = True
    requests: list[Received] = field(default_factory=list)
    port: int = 0
    ca_path: Path | None = None
    _loop: asyncio.AbstractEventLoop | None = None
    _server: asyncio.base_events.Server | None = None
    _thread: threading.Thread | None = None
    _dir: tempfile.TemporaryDirectory | None = None
    _lock: threading.Lock = field(default_factory=threading.Lock)

    @property
    def url(self) -> str:
        return f"{'https' if self.tls else 'http'}://localhost:{self.port}"

    def start(self) -> "FakeApns":
        ready = threading.Event()

        def run() -> None:
            self._loop = asyncio.new_event_loop()
            asyncio.set_event_loop(self._loop)
            context = None
            if self.tls:
                self._dir = tempfile.TemporaryDirectory()
                cert, key = make_certificate(Path(self._dir.name))
                self.ca_path = cert
                context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
                context.load_cert_chain(cert, key)
                context.set_alpn_protocols(["h2"])
            self._server = self._loop.run_until_complete(asyncio.start_server(self._serve, "127.0.0.1", self.port, ssl=context))
            self.port = self._server.sockets[0].getsockname()[1]
            ready.set()
            self._loop.run_forever()

        self._thread = threading.Thread(target=run, daemon=True)
        self._thread.start()
        ready.wait(10)
        return self

    def stop(self) -> None:
        loop = self._loop
        if loop and self._thread and self._thread.is_alive():

            async def shutdown() -> None:
                if self._server:
                    self._server.close()
                current = asyncio.current_task()
                tasks = [t for t in asyncio.all_tasks() if t is not current]
                for task in tasks:
                    task.cancel()
                await asyncio.gather(*tasks, return_exceptions=True)

            asyncio.run_coroutine_threadsafe(shutdown(), loop).result(5)
            loop.call_soon_threadsafe(loop.stop)
        if self._thread:
            self._thread.join(5)
        if self._dir:
            self._dir.cleanup()

    def wait_for(self, count: int, timeout: float = 5.0) -> list[Received]:
        import time

        deadline = time.time() + timeout
        while time.time() < deadline:
            with self._lock:
                if len(self.requests) >= count:
                    return list(self.requests)
            time.sleep(0.02)
        with self._lock:
            return list(self.requests)

    async def _serve(self, reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
        connection = h2.connection.H2Connection(h2.config.H2Configuration(client_side=False))
        connection.initiate_connection()
        writer.write(connection.data_to_send())
        streams: dict[int, dict] = {}
        try:
            while True:
                data = await reader.read(65536)
                if not data:
                    break
                for event in connection.receive_data(data):
                    if isinstance(event, h2.events.RequestReceived):
                        streams[event.stream_id] = {"headers": {k.decode() if isinstance(k, bytes) else k: v.decode() if isinstance(v, bytes) else v for k, v in event.headers}, "body": b""}
                    elif isinstance(event, h2.events.DataReceived):
                        streams[event.stream_id]["body"] += event.data
                        connection.acknowledge_received_data(event.flow_controlled_length, event.stream_id)
                    elif isinstance(event, h2.events.StreamEnded):
                        stream = streams.pop(event.stream_id)
                        headers = stream["headers"]
                        received = Received(headers.get(":method", ""), headers.get(":path", ""), headers, stream["body"])
                        with self._lock:
                            self.requests.append(received)
                        status, body, extra = self.responder(received)
                        payload = json.dumps(body).encode() if body is not None else b""
                        connection.send_headers(
                            event.stream_id,
                            [(":status", str(status)), ("content-length", str(len(payload))), ("content-type", "application/json"), *extra.items()],
                        )
                        connection.send_data(event.stream_id, payload, end_stream=True)
                writer.write(connection.data_to_send())
                await writer.drain()
        except (ConnectionError, ssl.SSLError):
            pass
        finally:
            writer.close()


if __name__ == "__main__":
    def logging_responder(received: Received) -> tuple[int, dict | None, dict[str, str]]:
        headers = {k: v for k, v in received.headers.items() if k.startswith("apns-")}
        print(json.dumps({"path": received.path, "headers": headers, "body": received.json}), flush=True)
        return ok(received)

    server = FakeApns(responder=logging_responder, tls=False, port=int(sys.argv[1]) if len(sys.argv) > 1 else 0)
    server.start()
    print(f"fake APNs on {server.url}", flush=True)
    threading.Event().wait()
