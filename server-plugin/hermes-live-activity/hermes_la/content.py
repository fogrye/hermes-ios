"""What the Lock Screen shows: the app's `TurnActivityAttributes.ContentState`, built from a turn's state.

The JSON this module writes is exactly what the app's synthesized `Codable` reads (`App/Features/LiveActivity/Shared/
TurnActivityAttributes.swift`): the same keys, `phase` as one of the app's raw strings, optionals left out when empty.
`tests/test_content.py` checks it against `fixtures/content-state.json`, which the app's `LiveActivityPushFixtureTests`
decodes as well, so a change on one side fails the other side's tests.
"""

from __future__ import annotations

import json
import re
from dataclasses import dataclass, field
from typing import Any
from urllib.parse import urlparse

PHASES = ("thinking", "tool", "writing", "approval", "clarify", "done", "failed", "stopped")
FINISHED = ("done", "failed", "stopped")
NEEDS_INPUT = ("approval", "clarify")

#: ActivityKit allows 4 KB for the attributes and the content state together; APNs rejects a larger push.
MAX_PAYLOAD_BYTES = 4096


@dataclass
class Turn:
    """One running (or just finished) turn of a stored session, as the hooks reported it."""

    session_id: str
    started_at: float
    profile: str = ""
    title: str = ""
    #: What the agent is doing while nothing waits on the user: `thinking`, `tool` or `writing`.
    base: str = "thinking"
    tool_name: str = ""
    tool_args: Any = None
    tool_call_id: str | None = None
    #: Approvals and questions the turn waits on, oldest first: `{id, kind, text, reason}`.
    requests: list[dict[str, Any]] = field(default_factory=list)
    #: `done`, `failed` or `stopped` once the turn is over.
    outcome: str | None = None
    excerpt: str | None = None
    duration: float | None = None
    #: Where the turn runs (`tui`, `cron`, `telegram`, …) and whether a parent session started it (a delegated subagent).
    platform: str = ""
    parent_session_id: str = ""
    #: The whole reply, for the first line of the "finished" notification.
    reply: str | None = None
    #: What the last `clarify` tool call asked: `{"questions": n, "choices": [...] (one question only)}`.
    clarify: dict[str, Any] | None = None

    @property
    def finished(self) -> bool:
        return self.outcome is not None

    @property
    def phase(self) -> str:
        if self.outcome:
            return self.outcome
        if self.requests:
            return "approval" if self.requests[0].get("kind") == "approval" else "clarify"
        return self.base



# MARK: Text

def cut(text: str, limit: int) -> str:
    """`ContentState.cut`: newlines collapse to spaces, a longer text ends in an ellipsis."""
    collapsed = " ".join(part for part in re.split(r"[\n\r\u2028\u2029\x0b\x0c\x85]+", text) if part)
    if len(collapsed) <= limit:
        return collapsed
    return collapsed[: limit - 1] + "\u2026"


def first_line(text: str) -> str:
    for line in re.split(r"[\n\r]+", text):
        if line.strip():
            return line.strip()
    return ""


def compact(text: str, limit: int = 72) -> str:
    """`ToolPresentation.compact`: the first line, trimmed and cut for a title."""
    line = first_line(text or "")
    if len(line) <= limit:
        return line
    return line[: limit - 1] + "\u2026"


# MARK: Tool titles (a port of `ToolPresentation.describe` for a running tool)

_EDIT_TOOLS = {"edit_file", "patch", "write_file"}
_CATEGORY = {
    "browser_navigate": "browse", "delegate_task": "delegate", "execute_code": "run", "list_files": "explore",
    "read_file": "explore", "search_files": "explore", "session_search_recall": "search", "terminal": "run",
    "vision_analyze": "analyze", "web_extract": "read", "web_search": "search",
}
_PRESENT_VERB = {
    "analyze": "Analyzing", "browse": "Opening", "delegate": "Delegating", "edit": "Editing", "explore": "Exploring",
    "interact": "Performing", "other": "Using", "read": "Reading", "run": "Running", "search": "Searching",
}
_CATEGORY_SYMBOL = {
    "edit": "pencil", "explore": "doc.text.magnifyingglass", "search": "magnifyingglass", "read": "globe", "browse": "safari",
    "interact": "hand.tap", "analyze": "eye", "run": "terminal", "delegate": "person.2", "other": "wrench.and.screwdriver",
}
_SYMBOL_BY_NAME = {"web_search": "globe", "memory": "brain", "execute_code": "curlybraces"}


def category_of(tool_name: str) -> str:
    if tool_name in _EDIT_TOOLS:
        return "edit"
    if tool_name in _CATEGORY:
        return _CATEGORY[tool_name]
    return "interact" if tool_name.startswith("browser_") else "other"


def _first_string(args: Any, keys: tuple[str, ...]) -> str | None:
    if not isinstance(args, dict):
        return None
    for key in keys:
        value = args.get(key)
        if isinstance(value, str) and value.strip():
            return value.strip()
    return None


def _first_url(args: Any) -> str | None:
    url = _first_string(args, ("url", "target"))
    if url:
        return url
    if isinstance(args, dict) and isinstance(args.get("urls"), list) and args["urls"]:
        first = args["urls"][0]
        return first if isinstance(first, str) else None
    return None


def _host(url: str) -> str | None:
    host = urlparse(url).hostname
    if not host:
        return None
    return host[4:] if host.startswith("www.") else host


def _basename(path: str) -> str:
    normalized = path.replace("\\", "/").strip()
    parts = [part for part in normalized.split("/") if part]
    return parts[-1] if parts else normalized


def _target(name: str, category: str, args: Any) -> str:
    if category == "run":
        return compact(_first_string(args, ("command", "code")) or "")
    if category == "search":
        query = _first_string(args, ("query", "search_term"))
        return f"\u201c{compact(query, 48)}\u201d" if query else ""
    if category in ("read", "browse"):
        url = _first_url(args)
        if url:
            return _host(url) or compact(url)
        return ""
    if category in ("edit", "explore"):
        path = _first_string(args, ("path", "file", "filepath"))
        if path:
            return _basename(path)
        return compact(_first_string(args, ("query", "pattern", "url")) or "")
    return compact(_first_string(args, ("question", "goal", "task", "query", "url", "path")) or "")


def tool_step(name: str, args: Any, show_tools: bool = True) -> tuple[str, str]:
    """`(step, symbol)` of a running tool, the way `ToolPresentation.describe` titles it; "Working" when tool calls are hidden."""
    if not show_tools:
        return "Working", "gearshape"
    if name == "skill_view":
        skill = _first_string(args, ("name",))
        return "Loading skill" + (f" {skill}" if skill else ""), "book"
    category = category_of(name)
    symbol = _SYMBOL_BY_NAME.get(name) or _CATEGORY_SYMBOL[category]
    if name == "execute_code":
        return "Running code", symbol
    target = _target(name, category, args) or name.replace("_", " ")
    return f"{_PRESENT_VERB[category]} {target}", symbol

_FIXED_STEPS = {
    "thinking": ("Thinking", "brain"),
    "writing": ("Writing the reply", "text.cursor"),
    "approval": ("Needs your approval", "hand.raised.fill"),
    "clarify": ("Needs your input", "questionmark.bubble.fill"),
    "done": ("Finished", "checkmark.circle.fill"),
    "failed": ("Something went wrong", "exclamationmark.triangle.fill"),
    "stopped": ("Stopped", "stop.circle.fill"),
}

# MARK: Content state

def build_state(base: dict[str, Any], turn: Turn, show_tools: bool = True, profile: str = "") -> dict[str, Any]:
    """The `ContentState` JSON of `turn`, on top of the identity the app registered (`base`: chat title, agent name, avatar)."""
    phase = turn.phase
    if phase == "tool":
        step, symbol = tool_step(turn.tool_name, turn.tool_args, show_tools)
    else:
        step, symbol = _FIXED_STEPS[phase]
    state: dict[str, Any] = {
        "phase": phase,
        "chatTitle": base.get("chatTitle") or turn.title or "Chat",
        "agentName": base.get("agentName") or "Hermes",
        "step": step,
        "symbol": symbol,
    }
    chat_id = base.get("chatID") or turn.session_id
    if chat_id:
        state["chatID"] = chat_id
    who = base.get("profile") or profile
    if who:
        state["profile"] = who
    if base.get("avatarFile"):
        state["avatarFile"] = base["avatarFile"]
    if turn.phase in NEEDS_INPUT and turn.requests:
        request = turn.requests[0]
        body: dict[str, Any] = {
            "id": str(request.get("id") or ""),
            "runtimeID": "",
            "storedSessionID": turn.session_id,
            "profile": who or "",
            "text": request.get("text") or "",
            # The server cannot vouch for the Lock Screen policy (the app's `LockScreenApprovalPolicy`): the buttons stay in the app.
            "canAnswerHere": False,
        }
        if request.get("reason"):
            body["reason"] = request["reason"]
        state["request"] = body
    if turn.duration is not None:
        state["duration"] = round(turn.duration, 3)
    if turn.excerpt:
        state["excerpt"] = turn.excerpt
    return fit(state)


def fit(state: dict[str, Any]) -> dict[str, Any]:
    """`ContentState.fitted()`: strings cut to what the 4 KB budget and the widget layouts hold."""
    out = dict(state)
    out["chatTitle"] = cut(out.get("chatTitle", ""), 80)
    out["agentName"] = cut(out.get("agentName", ""), 40)
    out["step"] = cut(out.get("step", ""), 90)
    if out.get("excerpt"):
        out["excerpt"] = cut(out["excerpt"], 140)
    if out.get("notice"):
        out["notice"] = cut(out["notice"], 100)
    if isinstance(out.get("request"), dict):
        request = dict(out["request"])
        request["text"] = cut(request.get("text", ""), 200)
        if request.get("reason"):
            request["reason"] = cut(request["reason"], 80)
        out["request"] = request
    return out


# MARK: Payload

def relevance(state: dict[str, Any]) -> float:
    if state["phase"] in NEEDS_INPUT:
        return 100.0
    return 10.0 if state["phase"] in FINISHED else 50.0


def alert_for(state: dict[str, Any]) -> dict[str, str] | None:
    """The banner for a state that needs the user, worded like the app's `alert(for:)`."""
    if state["phase"] == "approval":
        request = state.get("request") or {}
        return {"title": f"{state['agentName']} needs your approval", "body": request.get("text") or state["chatTitle"]}
    if state["phase"] == "clarify":
        request = state.get("request") or {}
        return {"title": f"{state['agentName']} needs your input", "body": request.get("text") or state["chatTitle"]}
    return None


def start_alert(state: dict[str, Any]) -> dict[str, str]:
    """The banner a push-to-start must carry (Apple: "include an alert"), so a Live Activity never appears unannounced."""
    return {"title": f"{state['agentName']} is working", "body": state["chatTitle"]}


def build_payload(
    event: str, state: dict[str, Any], now: float, stale_in: float | None = None, dismiss_in: float | None = None,
    alert: dict[str, str] | None = None, attributes: dict[str, Any] | None = None, attributes_type: str | None = None,
) -> dict[str, Any]:
    """The `aps` dictionary of a `liveactivity` push. `event` is `update`, `end` or `start` (push-to-start: it also names the
    attributes type and carries the attributes)."""
    aps: dict[str, Any] = {"timestamp": int(now), "event": event, "content-state": state}
    if attributes_type:
        aps["attributes-type"] = attributes_type
        aps["attributes"] = attributes or {}
        # iOS 18+: without this the activity a push-to-start opens never reports a push token to update it with.
        aps["input-push-token"] = 1
    if event != "end" and stale_in:
        aps["stale-date"] = int(now + stale_in)
    if event == "end" and dismiss_in is not None:
        aps["dismissal-date"] = int(now + dismiss_in)
    if alert:
        aps["alert"] = {"title": alert["title"], "body": alert["body"], "sound": "default"}
    aps["relevance-score"] = relevance(state)
    return {"aps": aps}


def encode(payload: dict[str, Any]) -> bytes:
    """Compact JSON; the strings are shrunk (reply excerpt, request text, titles) until the push fits 4 KB."""
    body = json.dumps(payload, ensure_ascii=False, separators=(",", ":")).encode()
    if len(body) <= MAX_PAYLOAD_BYTES:
        return body
    state = payload["aps"]["content-state"]
    for key, limit in (("excerpt", 60), ("chatTitle", 40), ("step", 40)):
        if state.get(key):
            state[key] = cut(state[key], limit)
        body = json.dumps(payload, ensure_ascii=False, separators=(",", ":")).encode()
        if len(body) <= MAX_PAYLOAD_BYTES:
            return body
    request = state.get("request")
    if isinstance(request, dict):
        request["text"] = cut(request.get("text", ""), 60)
        request.pop("reason", None)
    body = json.dumps(payload, ensure_ascii=False, separators=(",", ":")).encode()
    return body


def start_attributes(started_at: float) -> dict[str, Any]:
    """`TurnActivityAttributes` for a push-to-start. `startedAt` goes out as seconds since the Foundation reference date
    (2001-01-01), `Date`'s default coding, which is what ActivityKit's default `JSONDecoder` reads from a push."""
    return {"startedAt": round(started_at - 978307200.0, 3)}
