"""Every prompt Hermes can wait on beyond an approval and a clarify question: the connection card (enable / install /
authorize an MCP server, a plugin, an account), an MCP server's form (`elicitation`), a sudo password and kinds nobody knows.
Each notifies with the category that opens the chat, and nothing a prompt names (a command, a variable, a site) reaches a push."""

from __future__ import annotations

import json
import time

import pytest

from hermes_la import hooks
from test_plugin import SESSION, live, register_phone, server  # noqa: F401  (fixtures)

def needs_input(server, count: int = 1, timeout: float = 6.0):
    """The `needs_input` alerts, once `count` of them arrived (a turn's "new message" alert may come first)."""
    deadline = time.time() + timeout
    while True:
        found = [a for a in server.requests if a.headers.get("apns-push-type") == "alert" and a.json["hermes"]["event"] == "needs_input"]
        if len(found) >= count or time.time() > deadline:
            return found
        time.sleep(0.05)


ENABLE = {"action": "enable", "connectors": [{"name": "audit-mcp", "mcp": True}]}


@pytest.mark.parametrize(
    ("tool", "args", "text"),
    [
        ("manage_connections", ENABLE, "Enable MCP server: audit-mcp"),
        ("manage_connections", {"action": "install", "connectors": [{"name": "linear", "mcp": True}, {"name": "notion", "mcp": True}]}, "Install MCP servers: linear, notion"),
        ("manage_connections", {"action": "authorize", "connectors": [{"name": "linear", "mcp": True}]}, "Authorize MCP server: linear"),
        ("manage_connections", {"action": "connect", "connectors": ["gmail"]}, "Connect account: gmail"),
        ("manage_connections", {"action": "reconnect", "connectors": [{"name": "gmail", "alias": "work"}]}, "Reconnect account: gmail"),
        ("manage_connections", {"action": "display"}, "Pick the apps to connect"),
        ("manage_catalog", {"action": "install", "items": [{"kind": "plugin", "id": "hermes-chan"}]}, "Install plugin: hermes-chan"),
        ("manage_catalog", {"action": "install", "items": [{"kind": "skill", "id": "a"}, {"kind": "skill", "id": "b"}]}, "Install skills: a, b"),
    ],
)
def test_the_calls_that_open_a_card_are_worded_with_names_only(tool, args, text):
    assert hooks.connection_text(tool, args) == text


@pytest.mark.parametrize(
    ("tool", "args"),
    [
        ("manage_connections", {"action": "status"}),
        ("manage_connections", {"action": "rename", "connectors": [{"name": "gmail", "alias": "a", "to": "b"}]}),
        ("manage_connections", {"action": "enable", "connectors": []}),
        ("manage_connections", "not a dict"),
        ("manage_catalog", {"action": "search", "query": "mail"}),
        ("terminal", {"command": "ls"}),
    ],
)
def test_the_calls_that_open_no_card_say_nothing(tool, args):
    assert hooks.connection_text(tool, args) is None


def test_an_mcp_enable_card_notifies_and_opens_the_chat(live, server):  # noqa: F811
    ctx, registry = live
    register_phone(registry)
    h = ctx.hooks
    h["pre_llm_call"](session_id=SESSION, user_message="enable the mcp", platform="tui")
    h["pre_tool_call"](tool_name="manage_connections", args=ENABLE, session_id=SESSION, tool_call_id="call_0")
    (alert,) = needs_input(server)
    assert alert.json["aps"]["category"] == "hermes.input"
    assert alert.json["aps"]["alert"]["subtitle"] == "Needs your approval"
    assert alert.json["aps"]["alert"]["body"] == "Enable MCP server: audit-mcp"
    assert alert.json["aps"]["interruption-level"] == "time-sensitive" and alert.headers["apns-priority"] == "10"
    assert alert.json["hermes"]["kind"] == "connection" and alert.json["hermes"]["request"] == "connection-call_0"
    assert alert.json["hermes"]["url"] == f"hermes://chat?session={SESSION}"


def test_a_connection_call_that_needed_no_card_sends_no_notification(live, server):  # noqa: F811
    ctx, registry = live
    register_phone(registry)
    h = ctx.hooks
    h["pre_llm_call"](session_id=SESSION, user_message="enable the mcp", platform="tui")
    h["pre_tool_call"](tool_name="manage_connections", args=ENABLE, session_id=SESSION, tool_call_id="call_0")
    h["post_tool_call"](tool_name="manage_connections", session_id=SESSION, tool_call_id="call_0")   # already enabled: finished at once
    time.sleep(1.2)   # past notify_delay (0.3 s) and a few dispatcher ticks
    assert needs_input(server, 1, timeout=0) == []


def test_a_connection_that_is_answered_stops_counting_and_withdraws_nothing_sent_twice(live, server):  # noqa: F811
    ctx, registry = live
    register_phone(registry)
    h = ctx.hooks
    h["pre_llm_call"](session_id=SESSION, user_message="go", platform="tui")
    h["pre_tool_call"](tool_name="manage_connections", args=ENABLE, session_id=SESSION, tool_call_id="call_0")
    assert needs_input(server)
    h["post_tool_call"](tool_name="manage_connections", session_id=SESSION, tool_call_id="call_0")
    assert hooks.get_engine().turns[SESSION].requests == []


def test_an_mcp_servers_form_uses_its_own_words(live, server):  # noqa: F811
    ctx, registry = live
    register_phone(registry)
    h = ctx.hooks
    h["pre_llm_call"](session_id=SESSION, user_message="go", platform="tui")
    h["on_human_input_request"](kind="elicitation", request_id="e1", session_id=SESSION, session_key=SESSION, platform="tui", prompt="linear asks: Which workspace?")
    (alert,) = needs_input(server)
    assert alert.json["aps"]["category"] == "hermes.input"
    assert alert.json["aps"]["alert"]["body"] == "linear asks: Which workspace?"
    assert alert.json["hermes"]["kind"] == "elicitation"


@pytest.mark.parametrize("kind", ["sudo", "secret", "vault.code", "something-new"])
def test_a_password_or_an_unknown_prompt_never_puts_its_text_in_a_push(live, server, kind):  # noqa: F811
    ctx, registry = live
    register_phone(registry)
    h = ctx.hooks
    h["pre_llm_call"](session_id=SESSION, user_message="install", platform="tui")
    h["on_human_input_request"](
        kind=kind, request_id="p1", session_id=SESSION, session_key=SESSION, platform="tui",
        prompt="sudo env GITHUB_TOKEN=ghp_LEAK apt-get install jq",
    )
    (alert,) = needs_input(server)
    assert alert.json["aps"]["category"] == "hermes.input"
    body = alert.json["aps"]["alert"]["body"]
    assert body in ("Hermes needs a password to continue.", "Hermes needs your input to continue.")
    time.sleep(0.5)   # the Live Activity pushes of the same request, if any
    assert "ghp_LEAK" not in json.dumps([r.json for r in server.requests])
