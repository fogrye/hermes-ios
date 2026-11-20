"""The plugin as Hermes loads it: `register(ctx)`, the hooks with the kwargs Hermes passes, a real dispatcher thread and a
fake APNs server behind a real HTTP/2 client."""

from __future__ import annotations

import importlib.util
import json
import sys
import time
from dataclasses import asdict
from pathlib import Path

import pytest

from fake_apns import FakeApns, Received
from hermes_la import hooks
from hermes_la.store import Registry

PLUGIN_DIR = Path(__file__).resolve().parent.parent
SESSION = "20261120_141321_66abdb"
TURN = f"{SESSION}:{SESSION}:190bc191"


class Ctx:
    def __init__(self) -> None:
        self.hooks: dict[str, object] = {}

    def register_hook(self, name, callback) -> None:
        self.hooks[name] = callback


@pytest.fixture
def server():
    fake = FakeApns(tls=True).start()
    yield fake
    fake.stop()


@pytest.fixture
def live(server, config, isolated_data, monkeypatch):
    """The plugin configured against the fake server, its engine thread running."""
    from dataclasses import replace

    isolated_data.mkdir(parents=True, exist_ok=True)
    settings = replace(config, apns_base_url=server.url, ca_bundle=str(server.ca_path), min_update_interval=0.3, keepalive_interval=60, start_delay=0.5, notify_delay=0.3)
    (isolated_data / "config.json").write_text(json.dumps({k: v for k, v in asdict(settings).items() if v}), encoding="utf-8")
    monkeypatch.setattr(hooks, "_engine", None)
    spec = importlib.util.spec_from_file_location("hermes_live_activity_entry", PLUGIN_DIR / "__init__.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    ctx = Ctx()
    module.register(ctx)
    registry = Registry(isolated_data / "registry.json")
    yield ctx, registry
    if hooks._engine is not None:
        hooks._engine.dispatcher.stop()
    hooks._engine = None


def register_activity(registry: Registry, **extra) -> None:
    registry.upsert_activity({
        "activity_id": "act-1", "device_id": "dev-1", "session_id": SESSION, "profile": "", "push_token": "ab" * 32,
        "environment": "sandbox", "bundle_id": "xyz.kuvshynov.hermes", "show_tools": True,
        "base": {"chatTitle": "run a tool please", "agentName": "Hermes", "chatID": SESSION}, **extra,
    })


def declared_hooks() -> list[str]:
    """`provides_hooks` of plugin.yaml (a plain list; no YAML library needed)."""
    names, inside = [], False
    for line in (PLUGIN_DIR / "plugin.yaml").read_text().splitlines():
        if line.startswith("provides_hooks:"):
            inside = True
        elif inside and line.startswith("  - "):
            names.append(line[4:].strip())
        elif inside and not line.startswith(" "):
            break
    return names


def test_register_hooks_exactly_what_the_manifest_declares(monkeypatch):
    ctx = Ctx()
    spec = importlib.util.spec_from_file_location("hermes_live_activity_entry2", PLUGIN_DIR / "__init__.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    started = []
    monkeypatch.setattr(hooks, "ensure_started", lambda: started.append(True))
    module.register(ctx)
    assert started == [True]  # the engine thread also watches the profile's scheduled jobs
    assert sorted(ctx.hooks) == sorted(declared_hooks())


def test_a_whole_turn_reaches_apns_through_the_hooks(live, server):
    ctx, registry = live
    register_activity(registry)
    h = ctx.hooks
    # The kwargs are the ones the probe saw Hermes 0.23.2 pass (session_id is the stored session id the app knows).
    h["pre_llm_call"](session_id=SESSION, task_id=SESSION, turn_id=TURN, user_message="run a tool please", is_first_turn=True, model="m", platform="tui")
    h["pre_tool_call"](tool_name="terminal", args={"command": "echo hello"}, task_id=SESSION, session_id=SESSION, tool_call_id="call_0")
    time.sleep(0.5)
    h["post_tool_call"](tool_name="terminal", args={}, result="{}", task_id=SESSION, session_id=SESSION, tool_call_id="call_0", duration_ms=5)
    h["on_stream_delta"](session_id=SESSION, delta="Done", kind="text")
    h["post_llm_call"](session_id=SESSION, assistant_response="Done, the command ran.")
    h["on_session_end"](session_id=SESSION, completed=True, failed=False, interrupted=False)
    received = server.wait_for(3, timeout=5)
    phases = [r.json["aps"]["content-state"]["phase"] for r in received]
    assert phases[0] in ("thinking", "tool") and phases[-1] == "done"
    assert received[-1].json["aps"]["event"] == "end"
    assert received[-1].json["aps"]["content-state"]["excerpt"] == "Done, the command ran."
    assert all(r.headers["apns-topic"] == "xyz.kuvshynov.hermes.push-type.liveactivity" for r in received)
    assert all(r.path == f"/3/device/{'ab' * 32}" for r in received)
    # The activity is finished: its registration is gone.
    deadline = time.time() + 2
    while time.time() < deadline and registry.activity("act-1"):
        time.sleep(0.05)
    assert registry.activity("act-1") is None


def test_approval_hooks_alert_with_priority_10(live, server):
    ctx, registry = live
    register_activity(registry)
    h = ctx.hooks
    h["pre_llm_call"](session_id=SESSION, user_message="x")
    h["pre_approval_request"](command="rm -rf /tmp/x", description="delete in root path", session_key=SESSION, surface="gateway", tool_call_id="call_0", session_id=SESSION)
    deadline = time.time() + 4
    while time.time() < deadline and not any(r.json["aps"]["content-state"]["phase"] == "approval" for r in server.requests):
        time.sleep(0.05)
    approval = next(r for r in server.requests if r.json["aps"]["content-state"]["phase"] == "approval")
    assert approval.headers["apns-priority"] == "10"
    assert approval.json["aps"]["alert"]["title"] == "Hermes needs your approval"
    assert approval.json["aps"]["content-state"]["request"]["reason"] == "delete in root path"
    h["post_approval_response"](command="rm -rf /tmp/x", description="d", session_key=SESSION, surface="gateway", choice="once", tool_call_id="call_0", session_id=SESSION)
    deadline = time.time() + 4
    while time.time() < deadline and server.requests[-1].json["aps"]["content-state"]["phase"] == "approval":
        time.sleep(0.05)
    assert server.requests[-1].json["aps"]["content-state"]["phase"] == "thinking"


def test_smart_approvals_nobody_answers_are_ignored(live, server):
    ctx, registry = live
    register_activity(registry)
    ctx.hooks["pre_llm_call"](session_id=SESSION, user_message="x")
    ctx.hooks["pre_approval_request"](command="ls", description="d", session_key=SESSION, surface="smart", session_id=SESSION)
    time.sleep(1)
    assert all(r.json["aps"]["content-state"]["phase"] != "approval" for r in server.requests)


def test_clarify_and_sudo_requests(live, server):
    ctx, registry = live
    register_activity(registry)
    h = ctx.hooks
    h["pre_llm_call"](session_id=SESSION, user_message="x")
    h["on_human_input_request"](kind="clarify", request_id="r1", session_id=SESSION, session_key=SESSION, platform="tui", prompt="Which colour?")
    deadline = time.time() + 4
    while time.time() < deadline and not any(r.json["aps"]["content-state"]["phase"] == "clarify" for r in server.requests):
        time.sleep(0.05)
    clarify = next(r for r in server.requests if r.json["aps"]["content-state"]["phase"] == "clarify")
    assert clarify.json["aps"]["content-state"]["request"]["text"] == "Which colour?"
    h["on_human_input_resolved"](kind="clarify", request_id="r1", session_id=SESSION, session_key=SESSION, outcome="submitted")


def test_a_hook_never_raises_into_the_agent(live, monkeypatch):
    ctx, registry = live
    monkeypatch.setattr(hooks, "get_engine", lambda: (_ for _ in ()).throw(RuntimeError("boom")))
    ctx.hooks["pre_llm_call"](session_id=SESSION, user_message="x")
    ctx.hooks["on_session_end"](session_id=SESSION, completed=True)


def test_hooks_without_a_session_do_nothing(live, server):
    ctx, registry = live
    ctx.hooks["pre_llm_call"](user_message="x")
    ctx.hooks["pre_tool_call"](tool_name="t", args={})
    assert server.requests == []


def test_a_dead_token_from_apns_drops_the_registration(live, server):
    ctx, registry = live
    server.responder = lambda r: (410, {"reason": "Unregistered"}, {})
    register_activity(registry)
    ctx.hooks["pre_llm_call"](session_id=SESSION, user_message="x")
    deadline = time.time() + 4
    while time.time() < deadline and registry.activity("act-1"):
        time.sleep(0.05)
    assert registry.activity("act-1") is None
    last = json.loads((Path(registry.path).parent / "last-push.json").read_text())
    assert last["status"] == 410 and last["reason"] == "Unregistered"


def register_phone(registry: Registry, **extra) -> None:
    registry.set_notifications("dev-1", {
        "token": "cd" * 32, "environment": "production", "bundle_id": "xyz.kuvshynov.hermes", "profiles": [],
        "prefs": {"needs_input": True, "finished": True, "other_client": True, "schedule": True}, "server": "srv-1", **extra,
    })


def wait_for_alerts(server, count: int, timeout: float = 6.0) -> list[Received]:
    deadline = time.time() + timeout
    while time.time() < deadline:
        alerts = [r for r in server.requests if r.headers.get("apns-push-type") == "alert"]
        if len(alerts) >= count:
            return alerts
        time.sleep(0.05)
    return [r for r in server.requests if r.headers.get("apns-push-type") == "alert"]


def test_an_approval_reaches_apns_as_an_alert_with_the_notification_headers(live, server):
    ctx, registry = live
    register_phone(registry)
    h = ctx.hooks
    h["pre_llm_call"](session_id=SESSION, user_message="clean up", platform="tui", parent_session_id="")
    h["pre_approval_request"](command="rm -rf /tmp/x", description="delete in root path", session_key=SESSION, surface="gateway", tool_call_id="call_0", session_id=SESSION)
    (alert,) = [a for a in wait_for_alerts(server, 1) if a.json["hermes"]["event"] == "needs_input"]
    assert alert.headers["apns-topic"] == "xyz.kuvshynov.hermes" and alert.headers["apns-priority"] == "10"
    assert alert.headers["apns-collapse-id"].startswith("hn-") and alert.path == f"/3/device/{'cd' * 32}"
    assert alert.json["aps"]["category"] == "hermes.approval" and alert.json["aps"]["thread-id"] == SESSION
    assert alert.json["hermes"]["url"] == f"hermes://chat?session={SESSION}"


def test_a_clarify_tool_call_gives_its_choices_to_the_notification(live, server):
    ctx, registry = live
    register_phone(registry)
    h = ctx.hooks
    h["pre_llm_call"](session_id=SESSION, user_message="paint it", platform="tui")
    h["pre_tool_call"](tool_name="clarify", args={"questions": [{"question": "Which colour?", "choices": ["red", "blue"]}]}, session_id=SESSION, tool_call_id="call_3")
    h["on_human_input_request"](kind="clarify", request_id="r1", session_id=SESSION, session_key=SESSION, platform="tui", prompt="Which colour?")
    alert = next(a for a in wait_for_alerts(server, 1) if a.json["hermes"]["event"] == "needs_input")
    assert alert.json["aps"]["category"] == "hermes.clarify.choices.2" and alert.json["hermes"]["choices"] == ["red", "blue"]


def test_a_finished_reply_and_a_cron_session_through_the_hooks(live, server):
    ctx, registry = live
    register_phone(registry)
    h = ctx.hooks
    h["pre_llm_call"](session_id="cron_j1_20261120_090000", user_message="report", platform="cron")
    h["post_llm_call"](session_id="cron_j1_20261120_090000", assistant_response="Report ready.")
    h["on_session_end"](session_id="cron_j1_20261120_090000", completed=True, failed=False, interrupted=False, platform="cron")
    h["pre_llm_call"](session_id=SESSION, user_message="build", platform="tui")
    h["post_llm_call"](session_id=SESSION, assistant_response="Built.\nDone.")
    h["on_session_end"](session_id=SESSION, completed=True, failed=False, interrupted=False, platform="tui")
    alerts = wait_for_alerts(server, 1)
    assert [a.json["hermes"]["event"] for a in alerts] == ["finished"]
    assert alerts[0].json["aps"]["alert"]["body"] == "Built."


def test_a_group_chat_member_streams_through_the_room_hook(live, server):
    ctx, registry = live
    register_phone(registry)
    ctx.hooks["on_room_member_activity"](room_id="room-1", thread_id="t", member_id="atlas", turn_id="turn-1", task_id="k", execution_generation=0, kind="message.delta", seq=1, payload={"text": "Hello team"})
    (alert,) = wait_for_alerts(server, 1)
    assert alert.json["hermes"]["room"] == "room-1" and alert.json["aps"]["alert"]["body"] == "atlas: Hello team"
