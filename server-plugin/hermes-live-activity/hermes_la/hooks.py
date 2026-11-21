"""The Hermes hooks of the plugin and the per-process engine they feed. Every hook swallows its own errors: a plugin must
never break a turn."""

from __future__ import annotations

import hashlib
import json
import logging
import os
import threading
import time
from pathlib import Path
from typing import Any

from .config import Config, data_dir, load_config, profile_name
from .engine import Dispatcher, Engine
from .store import Registry

log = logging.getLogger("hermes_live_activity")

_engine: Engine | None = None
_lock = threading.Lock()


class _CachedConfig:
    """`config.json` again every few seconds, so editing it needs no restart."""

    def __init__(self, directory: Path) -> None:
        self._directory = directory
        self._value = Config()
        self._loaded = 0.0
        self._lock = threading.Lock()

    def __call__(self) -> Config:
        with self._lock:
            if time.monotonic() - self._loaded > 3.0:
                self._value = load_config(self._directory)
                self._loaded = time.monotonic()
            return self._value


def _result_writer(directory: Path):
    """The last answer APNs gave, for `GET /status` (the dashboard process cannot see this process' memory)."""
    state = {"written": 0.0, "last": None}

    def write(result: dict[str, Any]) -> None:
        key = (result.get("ok"), result.get("status"), result.get("reason"), result.get("error"))
        if key == state["last"] and time.monotonic() - state["written"] < 30:
            return
        state["last"], state["written"] = key, time.monotonic()
        try:
            directory.mkdir(parents=True, exist_ok=True)
            temp = directory / f".last-push.{os.getpid()}"
            temp.write_text(json.dumps(result), encoding="utf-8")
            os.replace(temp, directory / "last-push.json")
        except OSError:
            pass

    return write


def get_engine() -> Engine:
    global _engine
    with _lock:
        if _engine is None:
            directory = data_dir()
            registry = Registry(directory / "registry.json")
            config = _CachedConfig(directory)
            dispatcher = Dispatcher(registry, config, on_result=_result_writer(directory))
            _engine = Engine(registry, dispatcher, config)
            dispatcher.start(_engine.tick)
        return _engine


def ensure_started() -> None:
    """Starts the engine in this process (its dispatcher thread also looks at the profile's scheduled jobs, which finish in
    processes that may never run a turn hook)."""
    try:
        get_engine()
    except Exception:  # health: a plugin must never break the process that loads it
        log.exception("hermes-live-activity could not start")


def _safely(function):
    def wrapper(*args: Any, **kwargs: Any) -> None:
        try:
            function(*args, **kwargs)
        except Exception:  # health: a hook must never raise into the agent
            log.exception("hermes-live-activity hook %s", function.__name__)

    wrapper.__name__ = function.__name__
    return wrapper


def _session(kwargs: dict[str, Any]) -> str:
    return str(kwargs.get("session_id") or kwargs.get("task_id") or kwargs.get("session_key") or "")


def _approval_id(kwargs: dict[str, Any]) -> str:
    """The same id on the request and on its answer (neither hook carries the gateway's request id)."""
    if kwargs.get("tool_call_id"):
        return str(kwargs["tool_call_id"])
    return "approval-" + hashlib.sha1(str(kwargs.get("command", "")).encode()).hexdigest()[:12]


_CONNECTION_VERBS = {"install": "Install", "enable": "Enable", "authorize": "Authorize", "connect": "Connect", "reconnect": "Reconnect"}


def connection_text(tool_name: str, args: Any) -> str | None:
    """What the app's connection card will ask for this tool call ("Enable MCP server: linear"), or None when the call opens no
    card (`manage_connections` status / rename, `manage_catalog` search). Only server, plugin and account names: no env values
    or URLs ever ride in `args` (Hermes takes those from the catalog, never from the call)."""
    if not isinstance(args, dict):
        return None
    if tool_name == "manage_catalog":
        if args.get("action") != "install":
            return None
        items = [i for i in args.get("items") or [] if isinstance(i, dict) and i.get("id")]
        if not items:
            return None
        noun = "skill" if all(i.get("kind") == "skill" for i in items) else "plugin"
        return f"Install {noun}{'s' if len(items) > 1 else ''}: " + ", ".join(str(i["id"]) for i in items)
    if tool_name != "manage_connections":
        return None
    action = str(args.get("action") or "status")
    if action == "display":
        return "Pick the apps to connect"
    verb = _CONNECTION_VERBS.get(action)
    targets = args.get("connectors") or []
    if verb is None or not isinstance(targets, list):
        return None
    names, mcp = [], False
    for target in targets:
        name = target.get("name") if isinstance(target, dict) else target
        if isinstance(name, str) and name.strip():
            names.append(name.strip())
            mcp = mcp or (isinstance(target, dict) and bool(target.get("mcp")))
    if not names:
        return None
    noun = ("MCP server" if mcp else "account") + ("s" if len(names) > 1 else "")
    return f"{verb} {noun}: " + ", ".join(names)


@_safely
def pre_llm_call(**kwargs: Any) -> None:
    session = _session(kwargs)
    if session:
        get_engine().turn_started(
            session, kwargs.get("user_message"), profile_name(), str(kwargs.get("platform") or ""), str(kwargs.get("parent_session_id") or ""),
        )


@_safely
def pre_tool_call(tool_name: str = "", args: Any = None, **kwargs: Any) -> None:
    session = _session(kwargs)
    if session:
        get_engine().tool_started(session, tool_name, args, kwargs.get("tool_call_id"))
        text = connection_text(tool_name, args)
        if text and kwargs.get("tool_call_id"):
            get_engine().connection_opened(session, str(kwargs["tool_call_id"]), text)


@_safely
def post_tool_call(**kwargs: Any) -> None:
    session = _session(kwargs)
    if session:
        get_engine().tool_finished(session, kwargs.get("tool_call_id"))


@_safely
def on_stream_delta(delta: Any = "", kind: str = "text", **kwargs: Any) -> None:
    session = _session(kwargs)
    if not session:
        return
    if kind == "text":
        if isinstance(delta, str) and delta.strip():
            get_engine().writing(session)
    else:
        get_engine().reasoning(session)


@_safely
def pre_approval_request(command: str = "", description: str = "", surface: str = "", **kwargs: Any) -> None:
    session = _session(kwargs)
    if session and surface != "smart":  # a smart decision is made by a model: nobody is asked
        get_engine().request_opened(session, _approval_id({**kwargs, "command": command}), "approval", command, description or None)


@_safely
def post_approval_response(command: str = "", **kwargs: Any) -> None:
    session = _session(kwargs)
    if session:
        get_engine().request_resolved(session, _approval_id({**kwargs, "command": command}))


@_safely
def on_human_input_request(kind: str = "", request_id: str = "", prompt: str = "", **kwargs: Any) -> None:
    session = _session(kwargs)
    if session and kind != "approval":  # approvals come with their reason from pre_approval_request
        # The prompt's own words only for a question and an MCP server's form (Hermes redacted them); a password and every kind
        # this plugin does not know get a fixed sentence, so nothing a prompt names ever reaches a notification.
        if kind in ("clarify", "elicitation"):
            text = prompt
        elif kind == "sudo":
            text = "Hermes needs a password to continue."
        else:
            text = "Hermes needs your input to continue."
        get_engine().request_opened(session, f"{kind}-{request_id}", kind, text)


@_safely
def on_human_input_resolved(kind: str = "", request_id: str = "", **kwargs: Any) -> None:
    session = _session(kwargs)
    if session and kind != "approval":
        get_engine().request_resolved(session, f"{kind}-{request_id}")


@_safely
def post_llm_call(assistant_response: Any = "", **kwargs: Any) -> None:
    session = _session(kwargs)
    if session:
        get_engine().answer_text(session, assistant_response)


@_safely
def on_session_end(completed: bool = False, failed: bool = False, interrupted: bool = False, **kwargs: Any) -> None:
    session = _session(kwargs)
    if session:
        get_engine().turn_finished(session, bool(completed), bool(failed), bool(interrupted))


@_safely
def on_room_member_activity(room_id: str = "", member_id: str = "", turn_id: str = "", kind: str = "", payload: Any = None, **kwargs: Any) -> None:
    if room_id and kind:
        get_engine().room_activity(room_id, member_id, turn_id, kind, payload)


HOOKS = {
    "pre_llm_call": pre_llm_call,
    "pre_tool_call": pre_tool_call,
    "post_tool_call": post_tool_call,
    "on_stream_delta": on_stream_delta,
    "pre_approval_request": pre_approval_request,
    "post_approval_response": post_approval_response,
    "on_human_input_request": on_human_input_request,
    "on_human_input_resolved": on_human_input_resolved,
    "post_llm_call": post_llm_call,
    "on_session_end": on_session_end,
    "on_room_member_activity": on_room_member_activity,
}
