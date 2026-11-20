"""The REST surface the app registers its activities on, mounted by the dashboard at `/api/plugins/hermes-live-activity/`
(behind the dashboard's own authentication: session token, bearer token or the sign-in proxy in front of it).

    GET    status                              feature detection and readiness
    POST   activities                          register (or refresh) the push token of one activity
    DELETE activities/{activity_id}            the activity ended or the user switched them off
    PUT    devices/{device_id}/push-to-start   the device's push-to-start token (iOS 17.2+)
    DELETE devices/{device_id}/push-to-start
    POST   presence                            the app is open (`foreground: true`, renewed every ~20 s) or has left;
                                               `open_sessions` names the chats in front of the user (no notification for them)
    PUT    devices/{device_id}/notifications   the device's notification token, switches, agents and server id
    DELETE devices/{device_id}/notifications   sign-out, a server switch or notifications switched off
"""

from __future__ import annotations

import json
import re
import time
from typing import Any, Literal

from fastapi import APIRouter, HTTPException
from pydantic import BaseModel, Field, field_validator

from . import apns
from .config import API_VERSION, PLUGIN_NAME, VERSION, data_dir, load_config
from .store import PREFS, Registry

_ID = re.compile(r"^[A-Za-z0-9._:\-]{1,128}$")
_HEX = re.compile(r"^[0-9a-fA-F]{32,512}$")
_BUNDLE = re.compile(r"^[A-Za-z0-9.\-]{3,155}$")

router = APIRouter()

_registry: Registry | None = None
_diagnosis: tuple[float, list[str], str] | None = None


def registry() -> Registry:
    global _registry
    directory = data_dir()
    if _registry is None or _registry.path.parent != directory:
        _registry = Registry(directory / "registry.json")
    return _registry


def _checked(pattern: re.Pattern[str], value: str, name: str) -> str:
    if not pattern.match(value):
        raise ValueError(f"{name} is malformed")
    return value


class Identity(BaseModel):
    """What the app shows for the chat: the server fills the rest of the content state in."""

    chatTitle: str = Field(default="", max_length=200)
    agentName: str = Field(default="", max_length=100)
    avatarFile: str | None = Field(default=None, max_length=200)
    chatID: str | None = Field(default=None, max_length=200)
    profile: str | None = Field(default=None, max_length=100)


class ActivityBody(BaseModel):
    activity_id: str
    device_id: str
    session_id: str = Field(min_length=1, max_length=200)
    profile: str = Field(default="", max_length=100)
    push_token: str
    environment: Literal["sandbox", "production"]
    bundle_id: str
    show_tools: bool = True
    base: Identity = Identity()

    @field_validator("activity_id", "device_id")
    @classmethod
    def _ids(cls, value: str) -> str:
        return _checked(_ID, value, "id")

    @field_validator("push_token")
    @classmethod
    def _token(cls, value: str) -> str:
        return _checked(_HEX, value, "push_token").lower()

    @field_validator("bundle_id")
    @classmethod
    def _bundle(cls, value: str) -> str:
        return _checked(_BUNDLE, value, "bundle_id")


class PushToStartBody(BaseModel):
    token: str
    environment: Literal["sandbox", "production"]
    bundle_id: str

    @field_validator("token")
    @classmethod
    def _token(cls, value: str) -> str:
        return _checked(_HEX, value, "token").lower()

    @field_validator("bundle_id")
    @classmethod
    def _bundle(cls, value: str) -> str:
        return _checked(_BUNDLE, value, "bundle_id")


class NotificationsBody(BaseModel):
    token: str
    environment: Literal["sandbox", "production"]
    bundle_id: str
    #: The agents (profiles) the device wants notifications for; none listed: every agent. `""` / `default` is the default agent.
    profiles: list[str] = Field(default_factory=list, max_length=100)
    #: Per-event switches: needs_input, finished, other_client, schedule. A missing switch is on.
    prefs: dict[str, bool] = Field(default_factory=dict)
    #: What the app calls this server (a digest): echoed in every push so a tap on another server's notification is not opened here.
    server: str = Field(default="", max_length=128)

    @field_validator("token")
    @classmethod
    def _token(cls, value: str) -> str:
        return _checked(_HEX, value, "token").lower()

    @field_validator("bundle_id")
    @classmethod
    def _bundle(cls, value: str) -> str:
        return _checked(_BUNDLE, value, "bundle_id")


class PresenceBody(BaseModel):
    device_id: str
    foreground: bool
    activity_ids: list[str] = Field(default_factory=list, max_length=20)
    open_sessions: list[str] | None = Field(default=None, max_length=20)

    @field_validator("device_id")
    @classmethod
    def _device(cls, value: str) -> str:
        return _checked(_ID, value, "device_id")


def _problems() -> tuple[list[str], str]:
    """Readiness, probed at most every ten seconds (it reads the key and looks for a transport)."""
    global _diagnosis
    now = time.monotonic()
    if _diagnosis is None or now - _diagnosis[0] > 10:
        config = load_config()
        _diagnosis = (now, apns.diagnose(config), apns.transport_name(config))
    return _diagnosis[1], _diagnosis[2]


def reset_diagnosis() -> None:
    global _diagnosis
    _diagnosis = None


@router.get("/status")
def status() -> dict[str, Any]:
    config = load_config()
    problems, transport = _problems()
    snapshot = registry().snapshot()
    last: Any = None
    try:
        last = json.loads((data_dir() / "last-push.json").read_text(encoding="utf-8"))
    except (OSError, ValueError):
        pass
    return {
        "plugin": PLUGIN_NAME,
        "version": VERSION,
        "api": API_VERSION,
        "ready": not problems,
        "problems": problems,
        "transport": transport,
        "bundle_id": config.bundle_id or None,
        "push_to_start": True,
        "notifications": True,
        "notification_devices": len(registry().notification_devices()),
        "activities": len(snapshot["activities"]),
        "last_push": last,
    }


def _bundle_must_match(bundle_id: str) -> None:
    configured = load_config().bundle_id
    if configured and configured != bundle_id:
        raise HTTPException(400, f"this server sends Live Activity pushes for {configured}, not {bundle_id}")


@router.post("/activities")
def register_activity(body: ActivityBody) -> dict[str, Any]:
    _bundle_must_match(body.bundle_id)
    registry().upsert_activity({
        "activity_id": body.activity_id,
        "device_id": body.device_id,
        "session_id": body.session_id,
        "profile": body.profile,
        "push_token": body.push_token,
        "environment": body.environment,
        "bundle_id": body.bundle_id,
        "show_tools": body.show_tools,
        "base": body.base.model_dump(exclude_none=True),
    })
    return {"ok": True}


@router.delete("/activities/{activity_id}")
def unregister_activity(activity_id: str) -> dict[str, Any]:
    _checked(_ID, activity_id, "activity_id")
    return {"ok": True, "removed": registry().remove_activity(activity_id)}


@router.put("/devices/{device_id}/push-to-start")
def register_push_to_start(device_id: str, body: PushToStartBody) -> dict[str, Any]:
    _checked(_ID, device_id, "device_id")
    _bundle_must_match(body.bundle_id)
    registry().set_push_to_start(device_id, {"token": body.token, "environment": body.environment, "bundle_id": body.bundle_id})
    return {"ok": True}


@router.delete("/devices/{device_id}/push-to-start")
def unregister_push_to_start(device_id: str) -> dict[str, Any]:
    _checked(_ID, device_id, "device_id")
    registry().set_push_to_start(device_id, None)
    return {"ok": True}


@router.put("/devices/{device_id}/notifications")
def register_notifications(device_id: str, body: NotificationsBody) -> dict[str, Any]:
    _checked(_ID, device_id, "device_id")
    _bundle_must_match(body.bundle_id)
    registry().set_notifications(device_id, {
        "token": body.token, "environment": body.environment, "bundle_id": body.bundle_id,
        "profiles": sorted({p.strip() for p in body.profiles if p.strip()}),
        "prefs": {name: bool(body.prefs.get(name, True)) for name in PREFS},
        "server": body.server,
    })
    return {"ok": True}


@router.delete("/devices/{device_id}/notifications")
def unregister_notifications(device_id: str) -> dict[str, Any]:
    _checked(_ID, device_id, "device_id")
    registry().set_notifications(device_id, None)
    return {"ok": True}


@router.post("/presence")
def presence(body: PresenceBody) -> dict[str, Any]:
    registry().set_presence(body.device_id, body.foreground, body.activity_ids, body.open_sessions)
    return {"ok": True}
