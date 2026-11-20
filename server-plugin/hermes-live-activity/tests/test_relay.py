"""The two sending backends behind `ApnsClient`: direct APNs (alert headers) and a relay (fake relay on a local HTTP server)."""

from __future__ import annotations

import json
import threading
from dataclasses import dataclass, field, replace
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import pytest

from fake_apns import FakeApns
from hermes_la import apns
from hermes_la.apns import ApnsClient, ApnsUnavailable
from hermes_la.config import Config, load_config
from hermes_la.engine import Dispatcher, Engine
from hermes_la.store import Registry

TOKEN = "ab" * 32
BUNDLE = "xyz.kuvshynov.hermes"
SECRET = "s3cret-per-server"
BODY = json.dumps({"aps": {"alert": {"title": "t", "body": "b"}}, "hermes": {"event": "finished"}}).encode()


@dataclass
class FakeRelay:
    """Answers like a relay in front of APNs: APNs' status and `reason`, passed through."""

    status: int = 200
    reason: str = ""
    headers: dict[str, str] = field(default_factory=dict)
    requests: list[dict] = field(default_factory=list)
    redirect: str | None = None
    server: ThreadingHTTPServer | None = None

    def start(self) -> "FakeRelay":
        relay = self

        class Handler(BaseHTTPRequestHandler):
            def do_POST(self) -> None:  # noqa: N802
                length = int(self.headers.get("content-length") or 0)
                body = self.rfile.read(length)
                relay.requests.append({"path": self.path, "headers": {k.lower(): v for k, v in self.headers.items()}, "json": json.loads(body)})
                if relay.redirect:
                    self.send_response(307)
                    self.send_header("location", relay.redirect)
                    self.end_headers()
                    return
                self.send_response(relay.status)
                for name, value in relay.headers.items():
                    self.send_header(name, value)
                payload = json.dumps({"reason": relay.reason} if relay.reason else {}).encode()
                self.send_header("content-type", "application/json")
                self.send_header("content-length", str(len(payload)))
                self.end_headers()
                self.wfile.write(payload)

            def log_message(self, *args) -> None:
                pass

        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        return self

    @property
    def url(self) -> str:
        return f"http://127.0.0.1:{self.server.server_address[1]}/v1/push"

    def stop(self) -> None:
        if self.server is not None:
            self.server.shutdown()
            self.server.server_close()
            self.server = None


@pytest.fixture
def relay():
    fake = FakeRelay().start()
    yield fake
    fake.stop()


@pytest.fixture
def relay_config(relay) -> Config:
    return Config(relay_url=relay.url, relay_secret=SECRET, bundle_id=BUNDLE)


def send(client: ApnsClient, **extra):
    return client.send(TOKEN, "production", BUNDLE, BODY, 10, push_type="alert", expiration=1_800_003_600, collapse_id="hn-abc", **extra)


# MARK: Choosing the backend

def test_a_key_selects_direct_even_when_a_relay_is_configured(config):
    both = replace(config, relay_url="https://relay.example/v1/push", relay_secret="x")
    assert both.backend == "direct" and both.missing() == []


def test_a_relay_needs_its_url_secret_and_bundle():
    assert Config().backend == "direct"
    assert Config(relay_url="https://relay.example").backend == "relay"
    assert Config(relay_secret="x").backend == "relay"
    assert Config(relay_url="https://r").missing() == ["relay_secret", "bundle_id"]
    assert Config(relay_url="https://r", relay_secret="x", bundle_id=BUNDLE).missing() == []


def test_unconfigured_direct_still_names_the_key_settings():
    assert Config().missing() == ["key_id", "team_id", "key_path", "bundle_id"]
    with pytest.raises(ApnsUnavailable, match="relay_secret"):
        ApnsClient(Config(relay_url="https://r", bundle_id=BUNDLE))


def test_the_relay_settings_come_from_the_file_and_the_environment(isolated_data, monkeypatch):
    isolated_data.mkdir(parents=True, exist_ok=True)
    (isolated_data / "config.json").write_text(json.dumps({"relay_url": "https://a.example", "bundle_id": BUNDLE}))
    monkeypatch.setenv("HERMES_LA_RELAY_SECRET", "from-env")
    loaded = load_config()
    assert (loaded.backend, loaded.relay_url, loaded.relay_secret) == ("relay", "https://a.example", "from-env")


def test_diagnosis_of_a_relay(relay_config):
    assert apns.diagnose(relay_config) == []
    assert apns.diagnose(replace(relay_config, relay_url="ftp://x")) == ["relay_url must be an http(s) URL"]
    assert "relay_secret" in apns.diagnose(replace(relay_config, relay_secret=""))[0]
    assert apns.transport_name(relay_config) == "relay"


# MARK: Relay

def test_the_relay_gets_the_whole_request_and_the_secret(relay, relay_config):
    relay.headers = {"apns-id": "id-1"}
    response = send(ApnsClient(relay_config))
    assert response.ok and response.apns_id == "id-1"
    (request,) = relay.requests
    assert request["path"] == "/v1/push" and request["headers"]["authorization"] == f"Bearer {SECRET}"
    assert request["json"] == {
        "device_token": TOKEN, "environment": "production", "topic": BUNDLE, "push_type": "alert", "priority": 10,
        "expiration": 1_800_003_600, "collapse_id": "hn-abc", "payload": json.loads(BODY),
    }


def test_a_live_activity_through_the_relay_keeps_its_topic_suffix(relay, relay_config):
    ApnsClient(relay_config).send(TOKEN, "sandbox", BUNDLE, BODY, 5, push_type="liveactivity")
    request = relay.requests[0]["json"]
    assert request["topic"] == f"{BUNDLE}.push-type.liveactivity" and request["push_type"] == "liveactivity" and "collapse_id" not in request


@pytest.mark.parametrize(("status", "reason", "dead", "retryable"), [
    (410, "Unregistered", True, False),
    (400, "BadDeviceToken", True, False),
    (400, "DeviceTokenNotForTopic", True, False),
    (400, "BadPayload", False, False),
    (403, "InvalidProviderToken", False, False),
    (429, "TooManyRequests", False, True),
    (503, "ServiceUnavailable", False, True),
    (401, "RelayUnauthorized", False, False),
])
def test_the_relays_answer_means_what_apns_answer_means(relay, relay_config, status, reason, dead, retryable):
    relay.status, relay.reason = status, reason
    response = send(ApnsClient(relay_config))
    assert (response.status, response.reason, response.token_is_dead, response.retryable) == (status, reason, dead, retryable)
    assert len(relay.requests) == 1  # a rejected push is not repeated by the backend; the engine decides


def test_a_retry_after_from_the_relay_is_honoured(relay, relay_config):
    relay.status, relay.reason, relay.headers = 429, "TooManyRequests", {"retry-after": "17"}
    assert send(ApnsClient(relay_config)).retry_after == 17.0


def test_an_unreachable_relay_is_a_retryable_failure(relay, relay_config):
    relay.stop()
    response = send(ApnsClient(relay_config))
    assert response.status == 0 and response.retryable and response.reason.startswith("relay:")


def test_a_redirecting_relay_is_not_followed(relay, relay_config):
    relay.redirect = "http://127.0.0.1:1/elsewhere"
    response = send(ApnsClient(relay_config))
    assert response.status == 307 and len(relay.requests) == 1


def test_the_whole_notification_path_runs_through_a_relay(relay, relay_config, tmp_path, clock):
    registry = Registry(tmp_path / "registry.json", clock)
    registry.set_notifications("dev1", {
        "token": TOKEN, "environment": "production", "bundle_id": BUNDLE, "profiles": [],
        "prefs": {"needs_input": True, "finished": True, "other_client": True, "schedule": True}, "server": "srv",
    })
    dispatcher = Dispatcher(registry, lambda: relay_config, clock)
    engine = Engine(registry, dispatcher, lambda: relay_config, clock)
    engine.tick(clock())
    engine.turn_started("20261120_101010_abcdef", "run it", "", "tui")
    engine.request_opened("20261120_101010_abcdef", "call_0", "approval", "ls /", "list the root")
    engine.tick(clock())
    (request,) = relay.requests
    assert request["json"]["push_type"] == "alert" and request["json"]["topic"] == BUNDLE and request["json"]["environment"] == "production"
    assert request["json"]["payload"]["aps"]["category"] == "hermes.approval"
    relay.status, relay.reason = 410, "Unregistered"
    engine.request_opened("20261120_101010_abcdef", "call_1", "approval", "pwd", "again")
    engine.tick(clock())
    assert registry.notifications("dev1") is None  # the relay's 410 dropped the token exactly like APNs' own


# MARK: Direct

def test_a_direct_alert_carries_the_alert_headers(config):
    server = FakeApns(tls=True).start()
    try:
        client = ApnsClient(replace(config, transport="httpx", apns_base_url=server.url, ca_bundle=str(server.ca_path)))
        assert send(client).ok
        (received,) = server.requests
    finally:
        server.stop()
    assert received.path == f"/3/device/{TOKEN}"
    assert received.headers["apns-push-type"] == "alert" and received.headers["apns-topic"] == BUNDLE
    assert received.headers["apns-collapse-id"] == "hn-abc" and received.headers["apns-priority"] == "10"
    assert received.headers["apns-expiration"] == "1800003600" and received.headers["authorization"].startswith("bearer ")
    assert received.json == json.loads(BODY)


def test_a_direct_live_activity_has_no_collapse_header(config):
    server = FakeApns(tls=True).start()
    try:
        client = ApnsClient(replace(config, transport="httpx", apns_base_url=server.url, ca_bundle=str(server.ca_path)))
        client.send(TOKEN, "sandbox", BUNDLE, BODY, 5)
        (received,) = server.requests
    finally:
        server.stop()
    assert received.headers["apns-topic"] == f"{BUNDLE}.push-type.liveactivity" and "apns-collapse-id" not in received.headers
