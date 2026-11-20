"""APNs `liveactivity` pushes: the provider token (JWT, ES256), the HTTP/2 transports and the answer's meaning.

The transport is httpx with HTTP/2 when the `h2` package is installed (declared in `plugin.yaml`), and the `curl` program
(`--http2`) otherwise; both send the same request. Neither the key, the JWT nor a device token is ever logged.
"""

from __future__ import annotations

import base64
import json
import logging
import shutil
import subprocess
import threading
import time
from dataclasses import dataclass
from pathlib import Path
import ssl
from typing import Any, Callable

from .config import Config

log = logging.getLogger("hermes_live_activity.apns")

SANDBOX_URL = "https://api.sandbox.push.apple.com"
PRODUCTION_URL = "https://api.push.apple.com"

#: APNs asks for a provider token no more often than every 20 minutes and refuses one older than 60.
JWT_LIFETIME = 45 * 60


class ApnsUnavailable(Exception):
    """The plugin cannot send (no key, no way to speak HTTP/2): the message says what to fix."""


@dataclass(frozen=True)
class Response:
    status: int
    reason: str = ""
    apns_id: str = ""
    retry_after: float | None = None

    @property
    def ok(self) -> bool:
        return self.status == 200

    @property
    def token_is_dead(self) -> bool:
        """The device token will never work again: drop the registration."""
        return self.status == 410 or (self.status == 400 and self.reason in ("BadDeviceToken", "DeviceTokenNotForTopic"))

    @property
    def retryable(self) -> bool:
        return self.status in (429, 500, 502, 503, 504) or self.status == 0


def _b64(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


class TokenProvider:
    """The ES256 provider token: `{"alg": "ES256", "kid": key id}.{"iss": team id, "iat": now}`, reused for 45 minutes."""

    def __init__(self, key_id: str, team_id: str, key_path: str, clock: Callable[[], float] = time.time) -> None:
        self._key_id, self._team_id, self._key_path, self._clock = key_id, team_id, key_path, clock
        self._key: Any = None
        self._token: str | None = None
        self._issued = 0.0
        self._lock = threading.Lock()

    def _load_key(self) -> Any:
        if self._key is None:
            try:
                from cryptography.hazmat.primitives import serialization

                pem = Path(self._key_path).read_bytes()
                self._key = serialization.load_pem_private_key(pem, password=None)
            except ImportError as exc:
                raise ApnsUnavailable("the `cryptography` package is not installed") from exc
            except (OSError, ValueError) as exc:
                raise ApnsUnavailable(f"the APNs key cannot be read from {self._key_path}: {type(exc).__name__}") from exc
        return self._key

    def token(self) -> str:
        with self._lock:
            now = self._clock()
            if self._token is None or now - self._issued >= JWT_LIFETIME:
                from cryptography.hazmat.primitives import hashes
                from cryptography.hazmat.primitives.asymmetric import ec, utils

                header = _b64(json.dumps({"alg": "ES256", "kid": self._key_id}, separators=(",", ":")).encode())
                claims = _b64(json.dumps({"iss": self._team_id, "iat": int(now)}, separators=(",", ":")).encode())
                signing_input = f"{header}.{claims}".encode()
                der = self._load_key().sign(signing_input, ec.ECDSA(hashes.SHA256()))
                r, s = utils.decode_dss_signature(der)
                signature = r.to_bytes(32, "big") + s.to_bytes(32, "big")
                self._token = f"{header}.{claims}.{_b64(signature)}"
                self._issued = now
            return self._token

    def invalidate(self) -> None:
        with self._lock:
            self._token = None


# MARK: Transports

class Transport:
    name = ""

    def post(self, url: str, headers: dict[str, str], body: bytes, timeout: float) -> tuple[int, dict[str, str], bytes]:
        raise NotImplementedError

    def close(self) -> None:
        pass


class HttpxTransport(Transport):
    name = "httpx"

    def __init__(self, ca_bundle: str = "") -> None:
        try:
            import h2  # noqa: F401
            import httpx
        except ImportError as exc:
            raise ApnsUnavailable("the `h2` package is not installed (httpx needs it for HTTP/2)") from exc
        verify: Any = ssl.create_default_context(cafile=ca_bundle) if ca_bundle else True
        self._client = httpx.Client(http2=True, verify=verify, timeout=10.0)

    def post(self, url: str, headers: dict[str, str], body: bytes, timeout: float) -> tuple[int, dict[str, str], bytes]:
        import httpx

        try:
            response = self._client.post(url, headers=headers, content=body, timeout=timeout)
        except httpx.HTTPError as exc:
            raise OSError(type(exc).__name__) from exc
        return response.status_code, {k.lower(): v for k, v in response.headers.items()}, response.content

    def close(self) -> None:
        self._client.close()


def _curl_quote(value: str) -> str:
    return '"' + value.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n").replace("\r", "\\r") + '"'


class CurlTransport(Transport):
    """`curl --http2`, with the request (headers, body) given on stdin as a config file so the provider token never appears
    in a process listing."""

    name = "curl"

    def __init__(self, ca_bundle: str = "") -> None:
        self._curl = shutil.which("curl")
        if not self._curl:
            raise ApnsUnavailable("the `curl` program is not installed")
        try:
            features = subprocess.run([self._curl, "--version"], capture_output=True, text=True, timeout=10).stdout
        except (OSError, subprocess.SubprocessError) as exc:
            raise ApnsUnavailable("`curl --version` failed") from exc
        if "HTTP2" not in features:
            raise ApnsUnavailable("this `curl` has no HTTP/2 support")
        self._ca = ca_bundle

    def post(self, url: str, headers: dict[str, str], body: bytes, timeout: float) -> tuple[int, dict[str, str], bytes]:
        lines = [f"url = {_curl_quote(url)}", 'request = "POST"', f"max-time = {int(timeout)}"]
        lines += [f"header = {_curl_quote(f'{k}: {v}')}" for k, v in headers.items()]
        lines.append(f"data-binary = {_curl_quote(body.decode())}")
        if self._ca:
            lines.append(f"cacert = {_curl_quote(self._ca)}")
        # A cleartext URL is only used against a local test server: speak HTTP/2 from the first byte.
        flag = "--http2-prior-knowledge" if url.startswith("http://") else "--http2"
        process = subprocess.run(
            [self._curl, "--silent", "--show-error", "--include", flag, "--config", "-"],
            input="\n".join(lines).encode(), capture_output=True, timeout=timeout + 5,
        )
        if process.returncode != 0:
            raise OSError(f"curl exit {process.returncode}")
        return _parse_include(process.stdout)


def _parse_include(raw: bytes) -> tuple[int, dict[str, str], bytes]:
    """The output of `curl --include`: status line, headers, blank line, body (a `100 Continue` block may come first)."""
    while True:
        head, _, rest = raw.partition(b"\r\n\r\n")
        lines = head.decode("latin-1").split("\r\n")
        status = int(lines[0].split()[1])
        if status == 100 or lines[0].startswith("HTTP/1.1 101"):
            raw = rest
            continue
        headers = {}
        for line in lines[1:]:
            name, _, value = line.partition(":")
            headers[name.strip().lower()] = value.strip()
        return status, headers, rest


def make_transport(config: Config) -> Transport:
    if config.transport == "httpx":
        return HttpxTransport(config.ca_bundle)
    if config.transport == "curl":
        return CurlTransport(config.ca_bundle)
    try:
        return HttpxTransport(config.ca_bundle)
    except ApnsUnavailable as first:
        try:
            return CurlTransport(config.ca_bundle)
        except ApnsUnavailable as second:
            raise ApnsUnavailable(f"{first}; and {second}") from second


# MARK: Client

class ApnsClient:
    def __init__(self, config: Config, clock: Callable[[], float] = time.time, transport: Transport | None = None) -> None:
        missing = config.missing()
        if missing:
            raise ApnsUnavailable("not configured: " + ", ".join(missing))
        self.config = config
        self._clock = clock
        self._tokens = TokenProvider(config.key_id, config.team_id, config.key_path, clock)
        self._tokens.token()  # reads the key now, so a wrong path shows up in /status and not on the first push
        self.transport = transport or make_transport(config)

    def _base_url(self, environment: str) -> str:
        if self.config.apns_base_url:
            return self.config.apns_base_url.rstrip("/")
        return PRODUCTION_URL if environment == "production" else SANDBOX_URL

    def send(
        self, device_token: str, environment: str, bundle_id: str, body: bytes, priority: int, push_type: str = "liveactivity",
        expiration: int = 0,
    ) -> Response:
        """One push. A 403 for an expired or invalid provider token is retried once with a fresh one."""
        url = f"{self._base_url(environment)}/3/device/{device_token}"
        for attempt in (1, 2):
            headers = {
                "authorization": f"bearer {self._tokens.token()}",
                "apns-push-type": push_type,
                "apns-topic": f"{bundle_id}.push-type.liveactivity",
                "apns-priority": str(priority),
                "apns-expiration": str(expiration),
                "content-type": "application/json",
            }
            try:
                status, answer_headers, answer = self.transport.post(url, headers, body, 10.0)
            except (OSError, subprocess.SubprocessError) as exc:
                return Response(0, f"transport: {exc}")
            reason = ""
            if status != 200:
                try:
                    reason = str(json.loads(answer or b"{}").get("reason") or "")
                except ValueError:
                    reason = ""
            retry_after = None
            if answer_headers.get("retry-after", "").isdigit():
                retry_after = float(answer_headers["retry-after"])
            response = Response(status, reason, answer_headers.get("apns-id", ""), retry_after)
            if status == 403 and reason in ("ExpiredProviderToken", "InvalidProviderToken") and attempt == 1:
                self._tokens.invalidate()
                continue
            return response
        return response  # pragma: no cover

    def close(self) -> None:
        self.transport.close()


def diagnose(config: Config) -> list[str]:
    """What keeps pushes from being sent right now (empty: ready). Reads the key and probes the transport, sends nothing."""
    problems: list[str] = []
    missing = config.missing()
    if missing:
        problems.append("not configured: " + ", ".join(missing))
    else:
        try:
            TokenProvider(config.key_id, config.team_id, config.key_path).token()
        except ApnsUnavailable as exc:
            problems.append(str(exc))
    try:
        make_transport(config).close()
    except ApnsUnavailable as exc:
        problems.append(str(exc))
    return problems


def transport_name(config: Config) -> str:
    try:
        transport = make_transport(config)
    except ApnsUnavailable:
        return "none"
    transport.close()
    return transport.name
