from __future__ import annotations

from dataclasses import dataclass, field, replace

import pytest

from hermes_la.apns import ApnsUnavailable, Response
from hermes_la.config import Config
from hermes_la.engine import Dispatcher, Engine
from hermes_la.store import FOREGROUND_LEASE, Registry

SESSION = "20261120_101010_abcdef"
TOKEN = "cd" * 32


@dataclass
class Sent:
    token: str
    environment: str
    bundle: str
    payload: dict
    priority: int
    expiration: int

    @property
    def aps(self) -> dict:
        return self.payload["aps"]

    @property
    def state(self) -> dict:
        return self.aps["content-state"]


@dataclass
class FakeClient:
    sent: list[Sent] = field(default_factory=list)
    answers: list[Response] = field(default_factory=list)

    def send(self, token, environment, bundle, body, priority, push_type="liveactivity", expiration=0) -> Response:
        import json

        self.sent.append(Sent(token, environment, bundle, json.loads(body), priority, expiration))
        return self.answers.pop(0) if self.answers else Response(200, "", "id")

    def close(self) -> None:
        pass


@dataclass
class Rig:
    clock: object
    registry: Registry
    client: FakeClient
    dispatcher: Dispatcher
    engine: Engine
    config: Config

    def pump(self, seconds: float = 0.0) -> None:
        """Advances the clock and does what the dispatcher thread would do."""
        self.clock.advance(seconds)
        self.engine.tick(self.clock())
        self.dispatcher.run_due(self.clock())

    def register(self, activity_id: str = "act1", session: str = SESSION, **extra) -> None:
        record = {
            "activity_id": activity_id, "device_id": "dev1", "session_id": session, "profile": "", "push_token": TOKEN,
            "environment": "sandbox", "bundle_id": "xyz.kuvshynov.hermes", "show_tools": True,
            "base": {"chatTitle": "Fix the build", "agentName": "Atlas", "chatID": session},
        }
        record.update(extra)
        self.registry.upsert_activity(record)

    def phases(self) -> list[str]:
        return [s.state["phase"] for s in self.client.sent]


@pytest.fixture
def rig(tmp_path, clock, config) -> Rig:
    registry = Registry(tmp_path / "registry.json", clock)
    client = FakeClient()
    dispatcher = Dispatcher(registry, lambda: config, clock, client_factory=lambda cfg: client)
    engine = Engine(registry, dispatcher, lambda: config, clock)
    engine.tick(clock())  # primes: what is registered from here on is new
    return Rig(clock, registry, client, dispatcher, engine, config)


def test_first_update_goes_out_at_once_with_the_registered_identity(rig):
    rig.register()
    rig.engine.turn_started(SESSION, "build it")
    rig.pump()
    (sent,) = rig.client.sent
    assert (sent.token, sent.environment, sent.bundle, sent.priority) == (TOKEN, "sandbox", "xyz.kuvshynov.hermes", 5)
    assert sent.aps["event"] == "update" and sent.aps["timestamp"] == int(rig.clock())
    assert sent.aps["stale-date"] > sent.aps["timestamp"]
    assert sent.state["chatTitle"] == "Fix the build" and sent.state["agentName"] == "Atlas" and sent.state["phase"] == "thinking"


def test_routine_updates_are_coalesced_and_the_last_state_wins(rig):
    rig.register()
    rig.engine.turn_started(SESSION)
    rig.pump()
    rig.engine.tool_started(SESSION, "terminal", {"command": "ls"}, "c1")
    rig.pump(0.5)
    rig.engine.tool_finished(SESSION, "c1")
    rig.engine.tool_started(SESSION, "read_file", {"path": "/a/b.py"}, "c2")
    rig.pump(0.5)
    assert len(rig.client.sent) == 1  # inside the 4 s window: nothing more yet
    rig.pump(3.5)
    assert rig.phases() == ["thinking", "tool"]
    assert rig.client.sent[1].state["step"] == "Exploring b.py"  # the intermediate "Running ls" was never sent


def test_never_more_than_one_routine_push_per_interval(rig):
    rig.register()
    rig.engine.turn_started(SESSION)
    for i in range(40):
        rig.engine.tool_started(SESSION, "terminal", {"command": f"echo {i}"}, f"c{i}")
        rig.pump(1.0)
        rig.engine.tool_finished(SESSION, f"c{i}")
    times = [s.aps["timestamp"] for s in rig.client.sent]
    assert all(b - a >= 4 for a, b in zip(times, times[1:]))
    assert len(times) <= 11


def test_an_unchanged_state_is_not_sent_again(rig):
    rig.register()
    rig.engine.turn_started(SESSION)
    rig.pump()
    rig.engine.reasoning(SESSION)
    rig.engine.reasoning(SESSION)
    rig.pump(5)
    assert len(rig.client.sent) == 1


def test_a_request_for_the_user_bypasses_the_throttle_with_an_alert_and_priority_10(rig):
    rig.register()
    rig.engine.turn_started(SESSION)
    rig.pump()
    rig.engine.request_opened(SESSION, "c1", "approval", "rm -rf /tmp/x", "delete in root path")
    rig.pump(0.1)
    sent = rig.client.sent[-1]
    assert sent.state["phase"] == "approval" and sent.state["request"]["text"] == "rm -rf /tmp/x"
    assert sent.state["request"]["canAnswerHere"] is False and sent.state["request"]["reason"] == "delete in root path"
    assert sent.priority == 10 and sent.expiration > int(rig.clock())
    assert sent.aps["alert"] == {"title": "Atlas needs your approval", "body": "rm -rf /tmp/x", "sound": "default"}


def test_answering_goes_back_to_work_without_a_second_alert(rig):
    rig.register()
    rig.engine.turn_started(SESSION)
    rig.engine.request_opened(SESSION, "c1", "approval", "rm x")
    rig.pump()
    rig.engine.request_resolved(SESSION, "c1")
    rig.pump(5)
    assert rig.phases() == ["approval", "thinking"]
    assert "alert" not in rig.client.sent[1].aps


def test_a_question_is_a_clarify_phase(rig):
    rig.register()
    rig.engine.turn_started(SESSION)
    rig.engine.request_opened(SESSION, "clarify-1", "clarify", "Which colour?")
    rig.pump()
    assert rig.client.sent[-1].state["phase"] == "clarify"
    assert rig.client.sent[-1].aps["alert"]["title"] == "Atlas needs your input"


def test_finishing_sends_an_end_event_and_drops_the_registration(rig):
    rig.register()
    rig.engine.turn_started(SESSION)
    rig.pump()
    rig.engine.answer_text(SESSION, "All done.")
    rig.clock.advance(30)
    rig.engine.turn_finished(SESSION, completed=True, failed=False, interrupted=False)
    rig.pump(0.1)
    sent = rig.client.sent[-1]
    assert sent.aps["event"] == "end" and sent.priority == 10
    assert sent.state["phase"] == "done" and sent.state["excerpt"] == "All done." and sent.state["duration"] == pytest.approx(30.1, abs=0.2)
    assert sent.aps["dismissal-date"] == sent.aps["timestamp"] + 120
    assert rig.registry.activity("act1") is None
    assert SESSION not in rig.engine.turns


@pytest.mark.parametrize("flags,phase,dismiss", [
    (dict(completed=False, failed=True, interrupted=False), "failed", 300),
    (dict(completed=False, failed=False, interrupted=True), "stopped", 120),
    (dict(completed=False, failed=False, interrupted=False), "failed", 300),
])
def test_how_a_turn_ended(rig, flags, phase, dismiss):
    rig.register()
    rig.engine.turn_started(SESSION)
    rig.engine.turn_finished(SESSION, **flags)
    rig.pump()
    sent = rig.client.sent[-1]
    assert sent.state["phase"] == phase and sent.aps["dismissal-date"] == sent.aps["timestamp"] + dismiss
    assert "excerpt" not in sent.state


def test_an_end_is_never_overtaken_by_a_late_update(rig):
    rig.register()
    rig.engine.turn_started(SESSION)
    rig.pump()
    rig.engine.turn_finished(SESSION, True, False, False)
    # A hook that arrives after the end (the turn is gone) changes nothing.
    rig.engine.tool_started(SESSION, "terminal", {"command": "x"}, "c9")
    rig.pump(10)
    assert rig.phases() == ["thinking", "done"]


def test_another_session_gets_nothing(rig):
    rig.register(session="other")
    rig.engine.turn_started(SESSION)
    rig.pump(10)
    assert rig.client.sent == []


def test_nothing_is_sent_while_the_app_is_open_and_the_activity_is_caught_up_when_it_leaves(rig):
    rig.register()
    rig.registry.set_presence("dev1", True, [])
    rig.engine.turn_started(SESSION)
    rig.pump()
    rig.engine.tool_started(SESSION, "terminal", {"command": "ls"}, "c1")
    rig.pump(10)
    assert rig.client.sent == []
    rig.registry.set_presence("dev1", False, [])
    rig.pump(0.1)
    (sent,) = rig.client.sent
    assert sent.state["phase"] == "tool" and sent.state["step"] == "Running ls"


def test_a_lapsed_foreground_lease_hands_the_activity_to_the_server(rig):
    rig.register()
    rig.registry.set_presence("dev1", True, [])
    rig.engine.turn_started(SESSION)
    rig.pump()
    rig.engine.reasoning(SESSION)
    rig.pump(FOREGROUND_LEASE - 5)
    assert rig.client.sent == []
    rig.pump(10)  # the app was killed: no "left" call ever came, the lease ran out
    assert rig.phases() == ["thinking"]


def test_the_lease_is_renewed_by_the_app(rig):
    rig.register()
    rig.registry.set_presence("dev1", True, [])
    rig.engine.turn_started(SESSION)
    for _ in range(6):
        rig.pump(20)
        rig.registry.set_presence("dev1", True, [])
    assert rig.client.sent == []


def test_a_registration_made_in_the_background_is_caught_up(rig):
    rig.engine.turn_started(SESSION)
    rig.engine.tool_started(SESSION, "web_search", {"query": "swift"}, "c1")
    rig.pump(2)
    assert rig.client.sent == []
    rig.register()
    rig.pump(0.1)
    (sent,) = rig.client.sent
    assert sent.state["step"] == "Searching \u201cswift\u201d"


def test_a_long_quiet_turn_is_kept_alive(rig):
    rig.register()
    rig.engine.turn_started(SESSION)
    rig.pump()
    rig.pump(60)
    assert len(rig.client.sent) == 1
    rig.pump(35)
    assert len(rig.client.sent) == 2
    assert rig.client.sent[1].state == rig.client.sent[0].state
    assert rig.client.sent[1].aps["stale-date"] > rig.client.sent[0].aps["stale-date"]


def test_dead_tokens_drop_the_registration(rig):
    rig.register()
    rig.client.answers = [Response(410, "Unregistered")]
    rig.engine.turn_started(SESSION)
    rig.pump()
    assert rig.registry.activity("act1") is None
    rig.engine.tool_started(SESSION, "terminal", {"command": "x"}, "c1")
    rig.pump(10)
    assert len(rig.client.sent) == 1


def test_a_bad_device_token_drops_the_registration(rig):
    rig.register()
    rig.client.answers = [Response(400, "BadDeviceToken")]
    rig.engine.turn_started(SESSION)
    rig.pump()
    assert rig.registry.activity("act1") is None


def test_a_rejected_payload_keeps_the_registration(rig):
    rig.register()
    rig.client.answers = [Response(400, "BadPayload")]
    rig.engine.turn_started(SESSION)
    rig.pump()
    assert rig.registry.activity("act1") is not None


def test_rate_limited_pushes_are_retried_with_the_servers_delay_and_the_newest_state(rig):
    rig.register()
    rig.client.answers = [Response(429, "TooManyRequests", retry_after=10)]
    rig.engine.turn_started(SESSION)
    rig.pump()
    rig.engine.tool_started(SESSION, "terminal", {"command": "ls"}, "c1")
    rig.pump(5)
    assert len(rig.client.sent) == 1  # the retry is not due before 10 s
    rig.pump(6)
    assert [s.state["phase"] for s in rig.client.sent] == ["thinking", "tool"]


def test_retries_stop_after_three_attempts(rig):
    rig.register()
    rig.client.answers = [Response(503, "ServiceUnavailable")] * 10
    rig.engine.turn_started(SESSION)
    for _ in range(12):  # a minute: shorter than the keep-alive, which would try again later
        rig.pump(5)
    assert len(rig.client.sent) == 4  # the first try and three retries


def test_a_registration_for_another_bundle_is_not_pushed(rig):
    rig.register(bundle_id="com.example.other")
    rig.engine.turn_started(SESSION)
    rig.pump()
    assert rig.client.sent == [] and rig.registry.activity("act1") is None


def test_an_unconfigured_plugin_stays_quiet(tmp_path, clock):
    registry = Registry(tmp_path / "registry.json", clock)

    def refuse(config):
        raise ApnsUnavailable("not configured: key_id")

    dispatcher = Dispatcher(registry, lambda: Config(), clock, client_factory=refuse)
    engine = Engine(registry, dispatcher, lambda: Config(), clock)
    engine.tick(clock())
    registry.upsert_activity({"activity_id": "a", "device_id": "d", "session_id": SESSION, "push_token": TOKEN, "environment": "sandbox", "bundle_id": "b"})
    engine.turn_started(SESSION)
    engine.tick(clock())
    dispatcher.run_due(clock())  # no exception, nothing sent


def test_hidden_tool_calls_stay_hidden(rig):
    rig.register(show_tools=False)
    rig.engine.turn_started(SESSION)
    rig.engine.tool_started(SESSION, "terminal", {"command": "cat secrets"}, "c1")
    rig.pump()
    assert rig.client.sent[-1].state["step"] == "Working"
    assert "secrets" not in str(rig.client.sent[-1].payload)


def test_two_activities_of_one_session_each_get_their_own_state(rig):
    rig.register("a1", base={"chatTitle": "One", "agentName": "A"})
    rig.register("a2", base={"chatTitle": "Two", "agentName": "B"}, push_token="ef" * 32)
    rig.engine.turn_started(SESSION)
    rig.pump()
    assert sorted(s.state["chatTitle"] for s in rig.client.sent) == ["One", "Two"]


def test_push_to_start_opens_an_activity_for_a_turn_nobody_shows(rig):
    rig.registry.set_push_to_start("dev9", {"token": "99" * 32, "environment": "sandbox", "bundle_id": "xyz.kuvshynov.hermes"})
    rig.engine.turn_started(SESSION, "Summarise the logs", profile="atlas")
    rig.pump(3)
    assert rig.client.sent == []  # the turn must run `start_delay` first
    rig.pump(6)
    (sent,) = rig.client.sent
    assert sent.token == "99" * 32 and sent.aps["event"] == "start" and sent.priority == 10
    assert sent.aps["attributes-type"] == "TurnActivityAttributes" and "startedAt" in sent.aps["attributes"]
    assert sent.aps["input-push-token"] == 1
    assert sent.aps["alert"] == {"title": "Atlas is working", "body": "Summarise the logs", "sound": "default"}
    assert sent.state["chatTitle"] == "Summarise the logs" and sent.state["agentName"] == "Atlas" and sent.state["chatID"] == SESSION
    rig.pump(30)
    assert len(rig.client.sent) == 1  # once per turn and device


def test_push_to_start_is_skipped_when_the_turn_already_has_an_activity_or_the_app_is_open(rig):
    rig.registry.set_push_to_start("dev9", {"token": "99" * 32, "environment": "sandbox", "bundle_id": "xyz.kuvshynov.hermes"})
    rig.register()
    rig.engine.turn_started(SESSION)
    rig.pump(20)
    assert all(s.aps["event"] == "update" for s in rig.client.sent)
    rig.registry.set_presence("dev9", True, [])
    rig.engine.turn_started("another-session")
    rig.pump(20)
    assert all(s.token != "99" * 32 for s in rig.client.sent)


def test_push_to_start_waits_for_an_app_that_has_just_left(rig):
    rig.registry.set_push_to_start("dev9", {"token": "99" * 32, "environment": "sandbox", "bundle_id": "xyz.kuvshynov.hermes"})
    rig.registry.set_presence("dev9", True, [])
    rig.engine.turn_started(SESSION)
    rig.pump(5)
    rig.registry.set_presence("dev9", False, [])  # left 5 s into the turn: its own activity may still start at 8 s
    rig.pump(9)
    assert rig.client.sent == []
    rig.pump(6)
    assert [s.aps["event"] for s in rig.client.sent] == ["start"]


def test_a_dead_push_to_start_token_is_forgotten(rig):
    rig.registry.set_push_to_start("dev9", {"token": "99" * 32, "environment": "sandbox", "bundle_id": "xyz.kuvshynov.hermes"})
    rig.client.answers = [Response(410, "Unregistered")]
    rig.engine.turn_started(SESSION)
    rig.pump(9)
    assert rig.registry.push_to_start_devices() == []


def test_timestamps_of_one_activity_strictly_increase(rig):
    rig.register()
    rig.engine.turn_started(SESSION)
    rig.pump()
    rig.engine.request_opened(SESSION, "c1", "approval", "rm x")
    rig.pump()  # the same second: APNs orders pushes by this number
    rig.engine.request_resolved(SESSION, "c1")
    rig.engine.turn_finished(SESSION, True, False, False)
    rig.pump()
    stamps = [s.aps["timestamp"] for s in rig.client.sent]
    assert len(stamps) == 3 and stamps == sorted(set(stamps))
