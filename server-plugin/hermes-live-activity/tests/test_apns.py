from __future__ import annotations

import base64
import json
import shutil
import subprocess
from dataclasses import replace

import pytest
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec, utils

from fake_apns import FakeApns, Received
from hermes_la import apns
from hermes_la.apns import ApnsClient, ApnsUnavailable, TokenProvider
from hermes_la.config import Config

TOKEN = "ab" * 32
BODY = json.dumps({"aps": {"timestamp": 1, "event": "update", "content-state": {"phase": "thinking"}}}).encode()


def b64d(part: str) -> bytes:
    return base64.urlsafe_b64decode(part + "=" * (-len(part) % 4))


def test_provider_token_is_es256_with_key_id_and_team_id(config, key_path, clock):
    jwt = TokenProvider(config.key_id, config.team_id, config.key_path, clock).token()
    header, claims, signature = jwt.split(".")
    assert json.loads(b64d(header)) == {"alg": "ES256", "kid": "ABC123DEFG"}
    assert json.loads(b64d(claims)) == {"iss": "TEAM123456", "iat": int(clock.now)}
    raw = b64d(signature)
    assert len(raw) == 64  # r || s, 32 bytes each: the JWS form, not DER
    public = serialization.load_pem_public_key(key_path.with_suffix(".pub").read_bytes())
    public.verify(utils.encode_dss_signature(int.from_bytes(raw[:32], "big"), int.from_bytes(raw[32:], "big")),
                  f"{header}.{claims}".encode(), ec.ECDSA(hashes.SHA256()))


def test_provider_token_is_reused_for_45_minutes_then_renewed(config, clock):
    provider = TokenProvider(config.key_id, config.team_id, config.key_path, clock)
    first = provider.token()
    clock.advance(44 * 60)
    assert provider.token() == first
    clock.advance(2 * 60)
    assert provider.token() != first


def test_missing_and_unreadable_keys_are_explained(tmp_path):
    with pytest.raises(ApnsUnavailable, match="not configured: key_id, team_id, key_path, bundle_id"):
        ApnsClient(Config())
    broken = Config(key_id="K", team_id="T", key_path=str(tmp_path / "nope.p8"), bundle_id="b.c", transport="curl")
    with pytest.raises(ApnsUnavailable, match="cannot be read"):
        ApnsClient(broken)
    assert apns.diagnose(Config()) and "not configured" in apns.diagnose(Config())[0]


def serve(responder=None, tls=True) -> FakeApns:
    server = FakeApns(tls=tls)
    if responder:
        server.responder = responder
    return server.start()


TRANSPORTS = ["httpx-tls", "curl-tls", "curl-cleartext"]


def client_for(kind: str, server: FakeApns, config: Config) -> ApnsClient:
    transport = "httpx" if kind.startswith("httpx") else "curl"
    return ApnsClient(replace(config, transport=transport, apns_base_url=server.url, ca_bundle=str(server.ca_path or "")))


@pytest.mark.parametrize("kind", TRANSPORTS)
def test_request_carries_the_headers_apns_requires(kind, config):
    if kind.startswith("curl") and not shutil.which("curl"):
        pytest.skip("no curl")
    server = serve(tls=kind != "curl-cleartext")
    try:
        client = client_for(kind, server, config)
        response = client.send(TOKEN, "sandbox", "xyz.kuvshynov.hermes", BODY, priority=10, expiration=1_800_000_300)
        assert response.ok and response.apns_id
        (request,) = server.wait_for(1)
        headers = request.headers
        assert request.method == "POST" and request.path == f"/3/device/{TOKEN}"
        assert headers["apns-push-type"] == "liveactivity"
        assert headers["apns-topic"] == "xyz.kuvshynov.hermes.push-type.liveactivity"
        assert headers["apns-priority"] == "10"
        assert headers["apns-expiration"] == "1800000300"
        assert headers["content-type"] == "application/json"
        scheme, _, jwt = headers["authorization"].partition(" ")
        assert scheme == "bearer" and jwt.count(".") == 2
        assert json.loads(b64d(jwt.split(".")[0]))["kid"] == "ABC123DEFG"
        assert request.json == json.loads(BODY)
    finally:
        server.stop()


def test_the_provider_token_never_appears_in_curls_arguments(config, monkeypatch):
    server = serve(tls=False)
    seen: list[list[str]] = []
    real = subprocess.run

    def spy(args, *a, **k):
        seen.append(list(args))
        return real(args, *a, **k)

    monkeypatch.setattr(subprocess, "run", spy)
    try:
        client_for("curl-cleartext", server, config).send(TOKEN, "sandbox", "xyz.kuvshynov.hermes", BODY, 5)
        server.wait_for(1)
    finally:
        server.stop()
    flat = " ".join(" ".join(a) for a in seen)
    assert "bearer" not in flat and TOKEN not in flat and "aps" not in flat


def test_priority_5_and_zero_expiration_for_routine_updates(config):
    server = serve()
    try:
        client_for("httpx-tls", server, config).send(TOKEN, "production", "xyz.kuvshynov.hermes", BODY, priority=5)
        (request,) = server.wait_for(1)
        assert request.headers["apns-priority"] == "5" and request.headers["apns-expiration"] == "0"
    finally:
        server.stop()


def test_environment_picks_the_host_when_no_override(config):
    client = ApnsClient(replace(config, transport="httpx"))
    assert client.backend._base_url("sandbox") == "https://api.sandbox.push.apple.com"
    assert client.backend._base_url("production") == "https://api.push.apple.com"


@pytest.mark.parametrize("status,reason,dead,retry", [
    (410, "Unregistered", True, False),
    (400, "BadDeviceToken", True, False),
    (400, "DeviceTokenNotForTopic", True, False),
    (400, "BadPayload", False, False),
    (429, "TooManyRequests", False, True),
    (503, "ServiceUnavailable", False, True),
    (413, "PayloadTooLarge", False, False),
])
def test_answers_are_classified(status, reason, dead, retry, config):
    server = serve(lambda r: (status, {"reason": reason}, {"retry-after": "7"} if status == 429 else {}))
    try:
        response = client_for("httpx-tls", server, config).send(TOKEN, "sandbox", "xyz.kuvshynov.hermes", BODY, 5)
    finally:
        server.stop()
    assert (response.status, response.reason) == (status, reason)
    assert response.token_is_dead is dead and response.retryable is retry
    if status == 429:
        assert response.retry_after == 7


def test_an_expired_provider_token_is_renewed_once(config):
    tokens: list[str] = []

    def responder(request: Received):
        tokens.append(request.headers["authorization"])
        return (403, {"reason": "ExpiredProviderToken"}, {}) if len(tokens) == 1 else (200, None, {})

    server = serve(responder)
    try:
        client = client_for("httpx-tls", server, config)
        # The same clock second would sign the same token; move on so the renewal is visible.
        client._clock = lambda: 0
        assert client.send(TOKEN, "sandbox", "xyz.kuvshynov.hermes", BODY, 5).ok
    finally:
        server.stop()
    assert len(tokens) == 2


def test_a_forbidden_provider_token_that_stays_forbidden_is_reported(config):
    server = serve(lambda r: (403, {"reason": "InvalidProviderToken"}, {}))
    try:
        response = client_for("httpx-tls", server, config).send(TOKEN, "sandbox", "xyz.kuvshynov.hermes", BODY, 5)
    finally:
        server.stop()
    assert (response.status, response.reason) == (403, "InvalidProviderToken")
    assert not response.token_is_dead and not response.retryable
    assert len(server.requests) == 2


def test_a_dead_connection_is_a_retryable_failure(config):
    server = serve()
    client = client_for("httpx-tls", server, config)
    server.stop()
    response = client.send(TOKEN, "sandbox", "xyz.kuvshynov.hermes", BODY, 5)
    assert response.status == 0 and response.retryable


def test_auto_transport_falls_back_to_curl_without_h2(config, monkeypatch):
    monkeypatch.setitem(__import__("sys").modules, "h2", None)
    transport = apns.make_transport(replace(config, transport="auto"))
    assert transport.name == "curl"
