from __future__ import annotations

import json
from pathlib import Path

import pytest

from hermes_la import content
from hermes_la.content import Turn

FIXTURE = json.loads((Path(__file__).parent / "fixtures" / "content-state.json").read_text(encoding="utf-8"))


@pytest.mark.parametrize("case", FIXTURE["cases"], ids=lambda c: c["name"])
def test_state_matches_the_shared_fixture(case):
    """The app's `LiveActivityPushFixtureTests` decodes the same `state` with its `ContentState` Codable."""
    turn = Turn(**case["turn"])
    assert content.build_state(case["base"], turn, case["show_tools"]) == case["state"]


def test_fixture_uses_only_keys_the_app_knows():
    app_keys = {"phase", "chatID", "profile", "chatTitle", "agentName", "avatarFile", "step", "symbol", "request", "duration", "excerpt", "notice"}
    request_keys = {"id", "runtimeID", "storedSessionID", "profile", "text", "reason", "canAnswerHere"}
    for case in FIXTURE["cases"]:
        assert set(case["state"]) <= app_keys
        assert set(case["state"].get("request", {})) <= request_keys
        assert case["state"]["phase"] in content.PHASES


def test_cut_collapses_newlines_and_ends_in_an_ellipsis():
    assert content.cut("a\nb\n\nc", 10) == "a b c"
    assert content.cut("x" * 100, 10) == "x" * 9 + "\u2026"


def test_tool_titles_follow_the_apps_wording():
    assert content.tool_step("terminal", {"command": "ls -la\nrm x"}) == ("Running ls -la", "terminal")
    assert content.tool_step("execute_code", {"code": "print(1)"}) == ("Running code", "curlybraces")
    assert content.tool_step("web_extract", {"urls": ["https://www.example.com/a"]}) == ("Reading example.com", "globe")
    assert content.tool_step("browser_click", {}) == ("Performing browser click", "hand.tap")
    assert content.tool_step("skill_view", {"name": "git"}) == ("Loading skill git", "book")
    assert content.tool_step("mystery_tool", {}) == ("Using mystery tool", "wrench.and.screwdriver")
    assert content.tool_step("terminal", {"command": "echo"}, show_tools=False) == ("Working", "gearshape")


def test_a_long_command_is_cut_for_the_step():
    step, _ = content.tool_step("terminal", {"command": "echo " + "a" * 300})
    assert len(step) <= 90


def test_payload_shape():
    state = content.build_state({}, Turn("s", 1.0, title="t"))
    payload = content.build_payload("update", state, 1_800_000_000.7, stale_in=240)
    assert payload == {"aps": {
        "timestamp": 1_800_000_000, "event": "update", "content-state": state, "stale-date": 1_800_000_240, "relevance-score": 50.0,
    }}


def test_end_payload_has_a_dismissal_date_and_no_stale_date():
    turn = Turn("s", 1.0, outcome="done", duration=3.0)
    payload = content.build_payload("end", content.build_state({}, turn), 1_800_000_000, stale_in=240, dismiss_in=120)
    aps = payload["aps"]
    assert aps["event"] == "end" and aps["dismissal-date"] == 1_800_000_120 and "stale-date" not in aps
    assert aps["relevance-score"] == 10.0


def test_alert_for_needs_input():
    turn = Turn("s", 1.0, requests=[{"id": "1", "kind": "approval", "text": "rm -rf x", "reason": None}])
    state = content.build_state({"agentName": "Atlas"}, turn)
    alert = content.alert_for(state)
    assert alert == {"title": "Atlas needs your approval", "body": "rm -rf x"}
    payload = content.build_payload("update", state, 1.0, alert=alert)
    assert payload["aps"]["alert"] == {"title": "Atlas needs your approval", "body": "rm -rf x", "sound": "default"}
    assert payload["aps"]["relevance-score"] == 100.0


def test_start_payload_names_the_attributes():
    state = content.build_state({}, Turn("s", 1_800_000_000.0))
    payload = content.build_payload("start", state, 1_800_000_001, attributes=content.start_attributes(1_800_000_000.0), attributes_type="TurnActivityAttributes")
    assert payload["aps"]["attributes-type"] == "TurnActivityAttributes"
    assert payload["aps"]["input-push-token"] == 1
    # Seconds since 2001-01-01: ActivityKit decodes push payloads with a default JSONDecoder, i.e. `Date`'s own coding.
    assert payload["aps"]["attributes"] == {"startedAt": 1_800_000_000.0 - 978_307_200.0}


def test_encode_shrinks_an_oversized_push_under_4kb():
    turn = Turn("s", 1.0, requests=[{"id": "1", "kind": "approval", "text": "x" * 5000, "reason": "y" * 5000}], title="t" * 5000)
    state = content.build_state({}, turn)
    state["excerpt"] = "e" * 5000
    body = content.encode(content.build_payload("update", state, 1.0))
    assert len(body) <= content.MAX_PAYLOAD_BYTES
    assert json.loads(body)["aps"]["content-state"]["phase"] == "approval"
