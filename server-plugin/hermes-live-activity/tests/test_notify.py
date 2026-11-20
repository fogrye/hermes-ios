"""Notifications: what each event sends, to whom, and when it stays silent (`hermes_la/notify.py` through the engine)."""

from __future__ import annotations

import json
from dataclasses import dataclass, field, replace
from pathlib import Path

import pytest

from hermes_la import notify
from hermes_la.apns import Response
from hermes_la.config import Config
from hermes_la.engine import Dispatcher, Engine
from hermes_la.store import Registry

SESSION = "20261120_101010_abcdef"
TOKEN = "ef" * 32
BUNDLE = "xyz.kuvshynov.hermes"


@dataclass
class Sent:
    token: str
    environment: str
    bundle: str
    payload: dict
    priority: int
    push_type: str
    expiration: int
    collapse_id: str | None
    topic: str | None

    @property
    def aps(self) -> dict:
        return self.payload["aps"]

    @property
    def app(self) -> dict:
        return self.payload["hermes"]


@dataclass
class FakeClient:
    sent: list[Sent] = field(default_factory=list)
    answers: list[Response] = field(default_factory=list)

    def send(self, token, environment, bundle, body, priority, push_type="liveactivity", expiration=0, collapse_id=None, topic=None) -> Response:
        self.sent.append(Sent(token, environment, bundle, json.loads(body), priority, push_type, expiration, collapse_id, topic))
        return self.answers.pop(0) if self.answers else Response(200, "", "id")

    def close(self) -> None:
        pass

    @property
    def alerts(self) -> list[Sent]:
        return [s for s in self.sent if s.push_type == "alert"]

    @property
    def activity_pushes(self) -> list[Sent]:
        return [s for s in self.sent if s.push_type == "liveactivity"]


@dataclass
class Rig:
    clock: object
    registry: Registry
    client: FakeClient
    dispatcher: Dispatcher
    engine: Engine
    config: Config
    home: Path

    def pump(self, seconds: float = 0.0) -> None:
        self.clock.advance(seconds)
        self.engine.tick(self.clock())
        self.dispatcher.run_due(self.clock())

    def device(self, device_id: str = "dev1", token: str = TOKEN, prefs: dict | None = None, profiles: list[str] | None = None, **extra) -> None:
        record = {
            "token": token, "environment": "sandbox", "bundle_id": BUNDLE, "profiles": profiles or [],
            "prefs": {"needs_input": True, "finished": True, "other_client": True, "schedule": True, **(prefs or {})}, "server": "srv-1",
        }
        record.update(extra)
        self.registry.set_notifications(device_id, record)

    def open_chat(self, device_id: str = "dev1", session: str = SESSION) -> None:
        self.registry.set_presence(device_id, True, [], [session])

    def turn(self, session: str = SESSION, message: str = "check the build", platform: str = "tui", profile: str = "") -> None:
        self.engine.turn_started(session, message, profile, platform)

    def finish(self, reply: str = "Build is green.\nAll 42 tests pass.", session: str = SESSION) -> None:
        self.engine.answer_text(session, reply)
        self.engine.turn_finished(session, True, False, False)


@pytest.fixture
def rig(tmp_path, clock, config) -> Rig:
    settings = replace(config, notify_delay=3.0)
    registry = Registry(tmp_path / "registry.json", clock)
    client = FakeClient()
    dispatcher = Dispatcher(registry, lambda: settings, clock, client_factory=lambda cfg: client)
    engine = Engine(registry, dispatcher, lambda: settings, clock)
    home = tmp_path / "home"
    (home / "cron").mkdir(parents=True)
    engine.home = lambda: home
    engine.tick(clock())
    return Rig(clock, registry, client, dispatcher, engine, settings, home)


def jobs_file(home: Path, *jobs: dict) -> None:
    (home / "cron" / "jobs.json").write_text(json.dumps({"jobs": list(jobs)}), encoding="utf-8")


# MARK: Needs input

def test_an_approval_notifies_at_once_with_everything_the_app_needs(rig):
    rig.device()
    rig.turn()
    rig.engine.request_opened(SESSION, "call_0", "approval", "rm -rf /tmp/build", "delete in root path")
    rig.pump()
    (sent,) = rig.client.alerts
    assert sent.push_type == "alert" and sent.topic == BUNDLE and sent.token == TOKEN and sent.environment == "sandbox"
    assert sent.priority == 10 and sent.expiration == int(rig.clock()) + 600
    assert sent.collapse_id.startswith("hn-") and len(sent.collapse_id) <= 64
    assert sent.aps["alert"] == {"title": "check the build", "subtitle": "Needs your approval", "body": "delete in root path"}
    assert sent.aps["category"] == notify.APPROVAL and sent.aps["thread-id"] == SESSION
    assert sent.aps["interruption-level"] == "time-sensitive" and sent.aps["badge"] == 1 and sent.aps["sound"] == "default"
    assert sent.app == {
        "event": "needs_input", "session": SESSION, "server": "srv-1", "kind": "approval", "request": "call_0",
        "url": f"hermes://chat?session={SESSION}",
    }


def test_a_question_with_choices_offers_them_as_buttons(rig):
    rig.device()
    rig.turn()
    args = {"questions": [{"question": "Which colour?", "choices": ["red", "blue", "green"]}]}
    rig.engine.tool_started(SESSION, "clarify", args, "call_1")
    rig.engine.request_opened(SESSION, "clarify-r1", "clarify", "Which colour?")
    rig.pump()
    (sent,) = rig.client.alerts
    assert sent.aps["category"] == "hermes.clarify.choices.3"
    assert sent.app["choices"] == ["red", "blue", "green"]
    assert sent.aps["alert"]["body"] == "Which colour?  1 red · 2 blue · 3 green"  # the buttons are numbered


@pytest.mark.parametrize(("args", "category"), [
    ({"questions": [{"question": "Name?"}]}, notify.CLARIFY_TEXT),
    ({"questions": [{"question": "Pick", "choices": list("abcde")}]}, notify.CLARIFY_TEXT),
    ({"questions": [{"question": "One", "choices": ["a", "b"]}, {"question": "Two"}]}, notify.INPUT),
    ({"questions": [{"question": "Pick", "choices": ["only"]}]}, notify.CLARIFY_TEXT),
])
def test_the_category_follows_what_a_question_can_be_answered_with(rig, args, category):
    rig.device()
    rig.turn()
    rig.engine.tool_started(SESSION, "clarify", args, "call_1")
    rig.engine.request_opened(SESSION, "clarify-r1", "clarify", "Question")
    rig.pump()
    assert rig.client.alerts[0].aps["category"] == category


def test_a_password_prompt_opens_the_app_only(rig):
    rig.device()
    rig.turn()
    rig.engine.request_opened(SESSION, "sudo-r1", "sudo", "")
    rig.pump()
    sent = rig.client.alerts[0]
    assert sent.aps["category"] == notify.INPUT and sent.aps["alert"]["body"] == "Hermes needs a password to continue."


def test_the_badge_counts_what_waits_and_drops_what_was_answered(rig):
    rig.device()
    rig.turn()
    rig.engine.request_opened(SESSION, "call_0", "approval", "ls", "d")
    rig.pump()
    rig.turn(session="20261120_111111_bbbbbb")
    rig.engine.request_opened("20261120_111111_bbbbbb", "call_9", "approval", "pwd", "d")
    rig.pump()
    assert [s.aps["badge"] for s in rig.client.alerts] == [1, 2]
    rig.engine.request_resolved(SESSION, "call_0")
    assert rig.registry.open_request_count() == 1
    rig.engine.turn_finished("20261120_111111_bbbbbb", True, False, False)
    assert rig.registry.open_request_count() == 0


def test_a_live_activity_alert_is_left_out_when_the_device_gets_the_notification(rig):
    record = {
        "activity_id": "act1", "device_id": "dev1", "session_id": SESSION, "profile": "", "push_token": "cd" * 32,
        "environment": "sandbox", "bundle_id": BUNDLE, "show_tools": True,
        "base": {"chatTitle": "Fix the build", "agentName": "Atlas", "chatID": SESSION},
    }
    rig.registry.upsert_activity(record)
    rig.device()
    rig.turn()
    rig.engine.request_opened(SESSION, "call_0", "approval", "ls", "d")
    rig.pump()
    approval = next(s for s in rig.client.activity_pushes if s.aps["content-state"]["phase"] == "approval")
    assert "alert" not in approval.aps  # the activity still updates, silently
    assert len(rig.client.alerts) == 1 and rig.client.alerts[0].aps["alert"]["title"] == "Fix the build"


def test_without_a_notification_registration_the_activity_keeps_its_alert(rig):
    rig.registry.upsert_activity({
        "activity_id": "act1", "device_id": "dev1", "session_id": SESSION, "profile": "", "push_token": "cd" * 32,
        "environment": "sandbox", "bundle_id": BUNDLE, "show_tools": True, "base": {"chatTitle": "Fix the build", "agentName": "Atlas"},
    })
    rig.turn()
    rig.engine.request_opened(SESSION, "call_0", "approval", "ls", "d")
    rig.pump()
    approval = next(s for s in rig.client.activity_pushes if s.aps["content-state"]["phase"] == "approval")
    assert approval.aps["alert"]["title"] == "Atlas needs your approval" and rig.client.alerts == []


def test_a_device_with_needs_input_switched_off_leaves_the_alert_to_the_activity(rig):
    rig.registry.upsert_activity({
        "activity_id": "act1", "device_id": "dev1", "session_id": SESSION, "profile": "", "push_token": "cd" * 32,
        "environment": "sandbox", "bundle_id": BUNDLE, "show_tools": True, "base": {"chatTitle": "Fix", "agentName": "Atlas"},
    })
    rig.device(prefs={"needs_input": False})
    rig.turn()
    rig.engine.request_opened(SESSION, "call_0", "approval", "ls", "d")
    rig.pump()
    approval = next(s for s in rig.client.activity_pushes if s.aps["content-state"]["phase"] == "approval")
    assert "alert" in approval.aps and rig.client.alerts == []


# MARK: Finished replies

def test_a_finished_reply_notifies_after_the_delay_with_its_first_line(rig):
    rig.device()
    rig.registry.upsert_activity({
        "activity_id": "act1", "device_id": "dev2", "session_id": SESSION, "profile": "", "push_token": "cd" * 32,
        "environment": "sandbox", "bundle_id": BUNDLE, "show_tools": True, "base": {"chatTitle": "Fix the build", "agentName": "Atlas"},
    })
    rig.turn(message="check the build")
    rig.finish()
    rig.pump(1)
    assert rig.client.alerts == []  # the chat may still be opened
    rig.pump(3)
    (sent,) = [s for s in rig.client.alerts if s.app["event"] == "finished"]
    assert sent.aps["alert"] == {"title": "Fix the build", "body": "Build is green."}
    assert sent.aps["category"] == notify.FINISHED and sent.aps["thread-id"] == SESSION
    assert sent.aps["interruption-level"] == "active" and "badge" not in sent.aps and sent.priority == 10


def test_the_title_falls_back_to_the_first_message(rig):
    rig.device()
    rig.turn(message="check the build\nplease")
    rig.finish()
    rig.pump(4)
    assert [s.aps["alert"]["title"] for s in rig.client.alerts if s.app["event"] == "finished"] == ["check the build"]


def test_a_chat_in_front_of_the_user_gets_no_notification(rig):
    rig.device()
    rig.open_chat()
    rig.turn()
    rig.engine.request_opened(SESSION, "call_0", "approval", "ls", "d")
    rig.finish()
    rig.pump(5)
    assert rig.client.alerts == []


def test_another_chat_in_front_does_not_silence_this_one(rig):
    rig.device()
    rig.open_chat(session="some-other-chat")
    rig.turn()
    rig.finish()
    rig.pump(5)
    assert [s.app["event"] for s in rig.client.alerts] == ["finished"]


def test_a_lapsed_lease_no_longer_silences_the_chat(rig):
    rig.device()
    rig.open_chat()
    rig.turn()
    rig.finish()
    rig.pump(60)  # the app was killed: its 45 s lease ran out
    assert [s.app["event"] for s in rig.client.alerts] == ["finished"]


def test_the_chat_opened_during_the_delay_needs_no_notification(rig):
    rig.device()
    rig.turn()
    rig.finish()
    rig.pump(1)
    rig.open_chat()
    rig.pump(5)
    assert rig.client.alerts == []


def test_a_message_sent_from_the_phone_just_before_the_user_left_is_no_news(rig):
    rig.device()
    rig.open_chat(session="chat-list")  # the app is in front; a new chat has no id in the lease yet
    rig.turn()
    rig.pump(1)
    rig.registry.set_presence("dev1", False, [], [])  # the user leaves within the delay
    rig.pump(5)
    assert rig.client.alerts == []


def test_a_message_from_another_device_while_the_app_is_in_front_elsewhere_still_notifies(rig):
    rig.device()
    rig.open_chat(session="some-other-chat")
    rig.turn()
    rig.pump(5)
    assert [s.app["event"] for s in rig.client.alerts] == ["other_client"]


@pytest.mark.parametrize(("completed", "failed", "interrupted"), [(False, True, False), (False, False, True)])
def test_a_failed_or_stopped_turn_sends_nothing(rig, completed, failed, interrupted):
    rig.device()
    rig.turn()
    rig.engine.answer_text(SESSION, "partial")
    rig.engine.turn_finished(SESSION, completed, failed, interrupted)
    rig.pump(5)
    assert [s for s in rig.client.alerts if s.app["event"] == "finished"] == []


def test_the_reply_replaces_the_older_notification_of_its_chat(rig):
    rig.device()
    rig.turn()
    rig.pump(4)  # a message from another device
    rig.finish()
    rig.pump(4)
    assert [s.app["event"] for s in rig.client.alerts] == ["other_client", "finished"]
    assert rig.client.alerts[0].collapse_id == rig.client.alerts[1].collapse_id


# MARK: Other devices and bots

def test_a_message_from_another_device_notifies_with_the_message(rig):
    rig.device()
    rig.turn(message="deploy staging\nthen tell me")
    rig.pump(4)
    (sent,) = rig.client.alerts
    assert sent.app["event"] == "other_client" and sent.aps["alert"] == {"title": "deploy staging", "subtitle": "New message", "body": "deploy staging"}
    assert sent.aps["category"] == notify.MESSAGE


def test_the_message_notice_gives_way_to_the_reply_of_a_quick_turn(rig):
    rig.device()
    rig.turn()
    rig.pump(1)
    rig.finish()
    rig.pump(5)
    assert [s.app["event"] for s in rig.client.alerts] == ["finished"]


def test_a_message_typed_on_this_phone_is_not_news(rig):
    rig.device()
    rig.open_chat()  # the user is typing in that chat
    rig.turn()
    rig.pump(5)
    assert rig.client.alerts == []


@pytest.mark.parametrize("platform", ["cron", "bot_room"])
def test_sessions_that_are_not_chats_stay_quiet(rig, platform):
    rig.device()
    rig.turn(platform=platform)
    rig.engine.request_opened(SESSION, "call_0", "approval", "ls", "d")
    rig.finish()
    rig.pump(5)
    assert rig.client.alerts == []


def test_a_delegated_subagent_stays_quiet(rig):
    rig.device()
    rig.engine.turn_started("child", "sub task", "", "tui", SESSION)
    rig.engine.answer_text("child", "done")
    rig.engine.turn_finished("child", True, False, False)
    rig.pump(5)
    assert rig.client.alerts == []


def test_a_group_chat_message_notifies_once_the_bot_stopped_typing(rig):
    rig.device()
    engine = rig.engine
    for text in ("Looks fine. ", "Merged it.\n", "Anything else?"):
        engine.room_activity("room-1", "atlas", "turn-1", "message.delta", {"text": text})
        rig.pump(0.5)
    assert rig.client.alerts == []
    rig.pump(4)
    (sent,) = rig.client.alerts
    assert sent.app["event"] == "other_client" and sent.app["room"] == "room-1" and sent.app["url"] == "hermes://room?id=room-1"
    assert sent.aps["alert"]["body"] == "atlas: Looks fine. Merged it." and sent.aps["category"] == notify.ROOM and sent.aps["thread-id"] == "room-1"
    rig.pump(10)
    assert len(rig.client.alerts) == 1


def test_a_group_chat_open_in_front_gets_no_notification(rig):
    rig.device()
    rig.registry.set_presence("dev1", True, [], ["room-1"])
    rig.engine.room_activity("room-1", "atlas", "turn-1", "message.delta", {"text": "hi"})
    rig.pump(5)
    assert rig.client.alerts == []


def test_a_member_asking_for_approval_notifies_at_once(rig):
    rig.device()
    rig.engine.room_activity("room-1", "atlas", "turn-1", "request.opened", {"command": "git push --force", "request_id": "r1"})
    rig.pump()
    (sent,) = rig.client.alerts
    assert sent.app["event"] == "needs_input" and sent.aps["alert"]["body"] == "atlas: git push --force" and sent.aps["category"] == notify.INPUT


# MARK: Scheduled jobs

def test_a_scheduled_job_that_finished_or_failed_notifies(rig):
    rig.device()
    base = {"id": "j1", "name": "Morning report", "last_run_at": None, "last_status": None}
    jobs_file(rig.home, base, {**base, "id": "j2", "name": "Backup"})
    rig.pump(6)  # primes: nothing that ran before counts
    rig.turn(session="cron_j1_20261120_090000", platform="cron")
    rig.finish("Revenue is up 4%.\nDetails follow.", session="cron_j1_20261120_090000")
    jobs_file(
        rig.home, {**base, "last_run_at": "2026-11-20T09:00:00", "last_status": "ok"},
        {**base, "id": "j2", "name": "Backup", "last_run_at": "2026-11-20T09:00:05", "last_status": "error", "last_error": "disk full"},
    )
    rig.pump(6)
    ok, failed = sorted(rig.client.alerts, key=lambda s: s.aps["alert"]["title"], reverse=True)
    assert ok.aps["alert"] == {"title": "Morning report", "subtitle": "Scheduled job finished", "body": "Revenue is up 4%."}
    assert failed.aps["alert"] == {"title": "Backup", "subtitle": "Scheduled job failed", "body": "disk full"}
    assert ok.aps["category"] == notify.SCHEDULE and ok.app == {
        "event": "schedule", "server": "srv-1", "url": "hermes://schedule?job=j1", "job": "j1", "ok": True,
    }
    assert ok.priority == 5 and "thread-id" in ok.aps
    rig.pump(30)
    assert len(rig.client.alerts) == 2


def test_runs_from_before_the_process_started_are_not_reported(rig):
    rig.device()
    jobs_file(rig.home, {"id": "j1", "name": "Old", "last_run_at": "2026-11-19T09:00:00", "last_status": "ok"})
    rig.pump(6)
    rig.pump(30)
    assert rig.client.alerts == []


def test_a_cancelled_run_is_not_a_failure(rig):
    rig.device()
    base = {"id": "j1", "name": "Job", "last_run_at": None}
    jobs_file(rig.home, base)
    rig.pump(6)
    jobs_file(rig.home, {**base, "last_run_at": "2026-11-20T09:00:00", "last_status": "cancelled"})
    rig.pump(6)
    assert rig.client.alerts == []


def test_a_job_of_a_profile_names_the_profile_in_its_link(rig):
    rig.device()
    rig.home = rig.home.parent / "profiles" / "atlas"
    (rig.home / "cron").mkdir(parents=True)
    rig.engine.home = lambda: rig.home
    base = {"id": "j1", "name": "Job", "last_run_at": None}
    jobs_file(rig.home, base)
    rig.pump(6)
    jobs_file(rig.home, {**base, "last_run_at": "2026-11-20T09:00:00", "last_status": "ok"})
    rig.pump(6)
    assert rig.client.alerts[0].app["url"] == "hermes://schedule?job=j1&profile=atlas" and rig.client.alerts[0].app["profile"] == "atlas"


def test_two_processes_that_see_the_same_event_send_one_notification(rig, clock):
    rig.device()
    twin_dispatcher = Dispatcher(rig.registry, lambda: rig.config, clock, client_factory=lambda cfg: rig.client)
    twin = Engine(rig.registry, twin_dispatcher, lambda: rig.config, clock)
    twin.home = rig.engine.home
    for engine in (rig.engine, twin):
        engine.turn_started(SESSION, "check", "", "tui")
        engine.request_opened(SESSION, "call_0", "approval", "ls", "d")
    rig.pump()
    twin.tick(clock())
    assert len(rig.client.alerts) == 1


# MARK: Preferences and devices

def events_of_three_chats(rig) -> set[str]:
    """One chat gets a message from elsewhere, one asks for approval, one finishes: which events were notified."""
    rig.turn(session="chat-a", message="from elsewhere")
    rig.turn(session="chat-b")
    rig.engine.request_opened("chat-b", "call_0", "approval", "ls", "d")
    rig.turn(session="chat-c")
    rig.finish(session="chat-c")
    rig.pump(5)
    return {s.app["event"] for s in rig.client.alerts}


@pytest.mark.parametrize("pref", ["needs_input", "finished", "other_client"])
def test_a_switch_turns_its_event_off_and_only_its_event(rig, pref):
    rig.device(prefs={pref: False})
    assert events_of_three_chats(rig) == {"needs_input", "finished", "other_client"} - {pref}


def test_every_switch_on_notifies_every_event(rig):
    rig.device()
    assert events_of_three_chats(rig) == {"needs_input", "finished", "other_client"}


def test_switches_that_are_off_leave_the_rest_on(rig):
    rig.device(prefs={"needs_input": False, "other_client": False, "schedule": False})
    rig.turn()
    rig.engine.request_opened(SESSION, "call_0", "approval", "ls", "d")
    rig.finish()
    rig.pump(5)
    assert [s.app["event"] for s in rig.client.alerts] == ["finished"]


def test_a_device_takes_notifications_only_for_the_agents_it_listed(rig):
    rig.device(profiles=["atlas"])
    rig.device("dev2", token="aa" * 32, profiles=[])
    rig.turn(profile="scout")
    rig.finish()
    rig.pump(5)
    assert {s.token for s in rig.client.alerts} == {"aa" * 32}
    rig.client.sent.clear()
    rig.turn(session="20261120_222222_cccccc", profile="atlas")
    rig.finish(session="20261120_222222_cccccc")
    rig.pump(5)
    assert {s.token for s in rig.client.alerts} == {TOKEN, "aa" * 32}


def test_every_registered_device_is_sent_its_own_copy(rig):
    rig.device("dev1", environment="sandbox")
    rig.device("dev2", token="bb" * 32, environment="production")
    rig.turn()
    rig.finish()
    rig.pump(5)
    sent = {s.token: s.environment for s in rig.client.alerts if s.app["event"] == "finished"}
    assert sent == {TOKEN: "sandbox", "bb" * 32: "production"}


def test_a_device_registered_for_another_bundle_is_skipped(rig):
    rig.device(bundle_id="com.example.other")
    rig.turn()
    rig.finish()
    rig.pump(5)
    assert rig.client.alerts == []


def test_a_signed_out_device_gets_nothing(rig):
    rig.device()
    rig.registry.set_notifications("dev1", None)
    rig.turn()
    rig.finish()
    rig.pump(5)
    assert rig.client.alerts == []


def test_a_reset_app_under_a_new_device_id_does_not_double_every_notice(rig):
    rig.device("old-id")
    rig.device("new-id")  # same token: the old id's registration is gone, the phone gets one push
    assert rig.registry.notifications("old-id") is None and rig.registry.notifications("new-id")
    rig.turn()
    rig.engine.request_opened(SESSION, "call_0", "approval", "ls", "d")
    rig.pump()
    assert [s.token for s in rig.client.alerts] == [TOKEN]


def test_a_dead_token_drops_the_registration(rig):
    rig.device()
    rig.client.answers = [Response(410, "Unregistered")]
    rig.turn()
    rig.engine.request_opened(SESSION, "call_0", "approval", "ls", "d")
    rig.pump()
    assert rig.registry.notifications("dev1") is None


def test_a_busy_apns_is_tried_again_for_the_same_device_only(rig):
    rig.device()
    rig.device("dev2", token="bb" * 32)
    rig.client.answers = [Response(503, "ServiceUnavailable"), Response(200)]
    rig.engine.turn_started(SESSION, "", "", "tui")  # no message, so no "new message" notice joins the count
    rig.engine.request_opened(SESSION, "call_0", "approval", "ls", "d")
    rig.pump()
    assert len(rig.client.alerts) == 2
    rig.pump(5)
    assert [s.token for s in rig.client.alerts] == [TOKEN, "bb" * 32, TOKEN]


def test_nothing_is_sent_while_the_plugin_is_not_set_up(tmp_path, clock, config):
    from hermes_la.apns import ApnsUnavailable

    def broken(cfg):
        raise ApnsUnavailable("not configured")

    registry = Registry(tmp_path / "registry.json", clock)
    dispatcher = Dispatcher(registry, lambda: config, clock, client_factory=broken)
    engine = Engine(registry, dispatcher, lambda: config, clock)
    engine.tick(clock())
    registry.set_notifications("dev1", {"token": TOKEN, "environment": "sandbox", "bundle_id": BUNDLE, "prefs": {}})
    engine.turn_started(SESSION, "x", "", "tui")
    engine.request_opened(SESSION, "call_0", "approval", "ls", "d")
    engine.tick(clock())  # no exception


def test_the_payload_always_fits_apns(rig):
    rig.device()
    rig.turn(message="x" * 5000)
    rig.engine.request_opened(SESSION, "call_0", "approval", "y" * 9000, "z" * 9000)
    rig.pump()
    assert rig.client.alerts
    assert all(len(json.dumps(s.payload, ensure_ascii=False).encode()) <= 4096 for s in rig.client.alerts)


def test_a_relative_thread_collapse_id_is_stable_per_chat():
    assert notify.collapse_id("chat", SESSION) == notify.collapse_id("chat", SESSION)
    assert notify.collapse_id("chat", SESSION) != notify.collapse_id("need", SESSION)


def test_every_category_the_server_names_is_one_the_app_registers():
    """`tests/fixtures/notification-categories.json` is the list the app's NotificationCategoryTests compares its registered categories to."""
    fixture = json.loads((Path(__file__).parent / "fixtures" / "notification-categories.json").read_text())["categories"]
    named = {
        notify.APPROVAL, notify.CLARIFY_TEXT, notify.INPUT, notify.FINISHED, notify.MESSAGE, notify.ROOM, notify.SCHEDULE,
        *(notify.clarify_choices_category(n) for n in range(2, notify.MAX_CHOICES + 1)),
    }
    assert named == set(fixture)
