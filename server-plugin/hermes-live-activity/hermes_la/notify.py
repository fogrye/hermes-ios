"""Regular push notifications (`apns-push-type: alert`) for the events the user wants to know about when the phone is not in
their hand:

- `needs_input`   an agent waits for an approval or a question (with Allow once / Deny, quick choices or a text reply right
                  in the notification, time-sensitive);
- `finished`      a reply finished while the user is away from that chat;
- `other_client`  a message from another device (a turn another client started) or from a bot in a group chat;
- `schedule`      a scheduled job finished or failed.

Everything here is independent of how a request reaches Apple: it builds `Notice`s, decides which registered devices get
them and hands finished requests to the `ApnsClient` (direct APNs or a relay).

**Who gets what.** A device registers `{token, environment, bundle_id, profiles, prefs, server}` (`api.py`). It is sent a
notice when its switch for the event is on, the notice's agent is among its `profiles` (none listed: every agent), and the
chat is not in front of the user: the app announces the chats it shows with its foreground lease (`Registry.shows_session`);
an app that is open on another chat, or closed, is sent the notice (an open app shows it itself, `willPresent`).
**Own sends:** a message the user typed on this phone is typed in a chat that is in front, so it falls under the same rule;
`notify_delay` (3 s) lets a lease that is about to be renewed, or a chat the user opens meanwhile, arrive first.
**Live Activity precedence:** a Live Activity alert for the same need (`content.alert_for`) would be a second banner for it,
so `covers()` tells the engine to leave the alert out of the activity's push for a device that gets the notification.
**Badge:** the number of approvals and questions waiting right now (the registry's `open_requests`, shared by every profile's
process); the app resets it to its own count when it comes to the front.
"""

from __future__ import annotations

import hashlib
import json
import logging
import threading
import time
from dataclasses import dataclass, field
from typing import Any, Callable
from urllib.parse import urlencode

from .apns import ApnsClient, Response
from .config import Config
from .content import MAX_PAYLOAD_BYTES, cut, first_line
from .store import PREFS, Registry

log = logging.getLogger("hermes_live_activity.notify")

#: Sessions that are not chats the user reads: scheduled runs (reported as `schedule`), hidden group-chat member sessions.
IGNORED_PLATFORMS = ("cron", "bot_room")
MAX_ATTEMPTS = 3
#: An approval nobody sees within ten minutes is not worth delivering late; the rest is good for an hour.
EXPIRY = {"needs_input": 600, "schedule": 6 * 3600}
DEFAULT_EXPIRY = 3600

# Categories the app registers (`NotificationCategories.swift`; `tests/fixtures/notification-categories.json` is shared).
APPROVAL = "hermes.approval"
CLARIFY_TEXT = "hermes.clarify.text"
INPUT = "hermes.input"
FINISHED = "hermes.finished"
MESSAGE = "hermes.message"
ROOM = "hermes.room"
SCHEDULE = "hermes.schedule"
MAX_CHOICES = 4


def clarify_choices_category(count: int) -> str:
    return f"hermes.clarify.choices.{count}"


@dataclass
class Notice:
    event: str  # needs_input | finished | other_client | schedule
    key: str  # claimed once, in any process
    title: str
    body: str
    category: str
    #: Groups the notifications of one chat (`thread-id`); `""` for none.
    thread: str
    #: A newer notice with the same id replaces the older one on the device (APNs `collapse-id`).
    collapse: str
    profile: str = ""
    subtitle: str = ""
    #: The chat or group chat this is about, matched against the chats in front of the user.
    session_id: str = ""
    url: str = ""
    extra: dict[str, Any] = field(default_factory=dict)
    due: float = 0.0
    attempts: int = 0
    #: Devices still to be sent (a retry goes to the ones that failed only); `None` before the first try.
    remaining: list[str] | None = None
    #: Devices whose app was in front when a message from "another device" arrived: if they have left again by the time the
    #: notice is due, the user sent it from there (a new chat's id is not in the lease yet), so it is no news to them.
    was_front: list[str] = field(default_factory=list)

    @property
    def time_sensitive(self) -> bool:
        return self.event == "needs_input"


def collapse_id(*parts: str) -> str:
    """APNs allows 64 bytes: a digest is always short enough."""
    return "hn-" + hashlib.sha1("|".join(parts).encode()).hexdigest()[:40]


def chat_url(session_id: str, profile: str) -> str:
    return "hermes://chat?" + urlencode({k: v for k, v in (("session", session_id), ("profile", profile)) if v})


def room_url(room_id: str) -> str:
    return "hermes://room?" + urlencode({"id": room_id})


def schedule_url(job_id: str, profile: str) -> str:
    return "hermes://schedule?" + urlencode({k: v for k, v in (("job", job_id), ("profile", profile)) if v})


def build_payload(notice: Notice, record: dict[str, Any], badge: int | None) -> dict[str, Any]:
    """The push body: the `aps` dictionary the system shows and a `hermes` dictionary the app reads on a tap or an action."""
    alert: dict[str, str] = {"title": notice.title, "body": notice.body}
    if notice.subtitle:
        alert["subtitle"] = notice.subtitle
    aps: dict[str, Any] = {
        "alert": alert, "sound": "default", "category": notice.category,
        "interruption-level": "time-sensitive" if notice.time_sensitive else "active",
        "relevance-score": 1.0 if notice.time_sensitive else 0.5,
    }
    if notice.thread:
        aps["thread-id"] = notice.thread
    if badge is not None:
        aps["badge"] = badge
    app: dict[str, Any] = {"event": notice.event}
    if notice.session_id:
        app["session"] = notice.session_id
    if notice.profile:
        app["profile"] = notice.profile
    if record.get("server"):
        app["server"] = record["server"]
    if notice.url:
        app["url"] = notice.url
    app.update(notice.extra)
    return {"aps": aps, "hermes": app}


def encode(payload: dict[str, Any]) -> bytes:
    """Compact JSON; the texts shrink until the push fits what APNs takes (4 KB)."""
    body = json.dumps(payload, ensure_ascii=False, separators=(",", ":")).encode()
    alert = payload["aps"]["alert"]
    for key, limit in (("body", 200), ("body", 80), ("title", 60), ("subtitle", 40)):
        if len(body) <= MAX_PAYLOAD_BYTES:
            break
        if alert.get(key):
            alert[key] = cut(alert[key], limit)
        body = json.dumps(payload, ensure_ascii=False, separators=(",", ":")).encode()
    return body


class Notifier:
    """Queues notices and sends them from the dispatcher thread (`run_due`, called once a second by the engine's tick)."""

    def __init__(
        self, registry: Registry, config: Callable[[], Config], clock: Callable[[], float] = time.time,
        client: Callable[[], ApnsClient | None] = lambda: None, on_result: Callable[[dict[str, Any]], None] | None = None,
    ) -> None:
        self.registry = registry
        self._config = config
        self._clock = clock
        self._client = client
        self._on_result = on_result or (lambda _: None)
        self._queue: list[Notice] = []
        self._lock = threading.Lock()

    # MARK: Eligibility

    def wants(self, record: dict[str, Any], event: str, profile: str) -> bool:
        """The device's switch for `event` is on and the notice's agent is one it takes notifications for."""
        prefs = record.get("prefs") or {}
        if event not in PREFS or not prefs.get(event, True):
            return False
        profiles = record.get("profiles") or []
        return not profiles or profile in profiles or (profile == "" and "default" in profiles)

    def covers(self, device_id: str, event: str, profile: str = "") -> bool:
        """The device gets this event as a notification (so a Live Activity alert for it would be a second banner)."""
        record = self.registry.notifications(device_id)
        if record is None or not self.wants(record, event, profile):
            return False
        bundle = self._config().bundle_id
        return not bundle or record.get("bundle_id", bundle) == bundle

    def recipients(self, notice: Notice) -> list[str]:
        bundle = self._config().bundle_id
        found = []
        for device_id, record in self.registry.notification_devices():
            if bundle and record.get("bundle_id", bundle) != bundle:
                continue
            if not self.wants(record, notice.event, notice.profile):
                continue
            if notice.session_id and self.registry.shows_session(device_id, notice.session_id):
                continue  # the chat is in front of the user
            if device_id in notice.was_front and not self.registry.foreground(device_id):
                continue  # sent from this device just before the user left
            found.append(device_id)
        return found

    # MARK: Queueing

    def submit(self, notice: Notice, delay: float = 0.0) -> None:
        notice.due = self._clock() + delay
        with self._lock:
            if any(n.key == notice.key for n in self._queue):
                return
            self._queue.append(notice)

    def cancel(self, key: str) -> None:
        with self._lock:
            self._queue = [n for n in self._queue if n.key != key]

    def pending(self) -> list[Notice]:
        with self._lock:
            return list(self._queue)

    # MARK: Sending

    def run_due(self, now: float | None = None) -> None:
        now = self._clock() if now is None else now
        with self._lock:
            due = [n for n in self._queue if n.due <= now]
            self._queue = [n for n in self._queue if n.due > now]
        for notice in due:
            self._deliver(notice, now)

    def _deliver(self, notice: Notice, now: float) -> None:
        if notice.remaining is None:
            if not self.registry.claim(notice.key):
                return  # another process sent it
            notice.remaining = self.recipients(notice)
        if not notice.remaining:
            return
        client = self._client()
        if client is None:
            return
        badge = self.registry.open_request_count() if notice.event == "needs_input" else None
        expiry = EXPIRY.get(notice.event, DEFAULT_EXPIRY)
        failed: list[str] = []
        retry_after = 0.0
        for device_id in notice.remaining:
            record = self.registry.notifications(device_id)
            if record is None:
                continue
            if notice.session_id and self.registry.shows_session(device_id, notice.session_id):
                continue
            body = encode(build_payload(notice, record, badge))
            bundle = record.get("bundle_id") or self._config().bundle_id
            response = client.send(
                record["token"], record.get("environment", "sandbox"), bundle, body, 5 if notice.event == "schedule" else 10,
                push_type="alert", expiration=int(now + expiry), collapse_id=notice.collapse or None, topic=bundle,
            )
            self._on_result({"at": now, "ok": response.ok, "status": response.status, "reason": response.reason, "event": f"notify:{notice.event}"})
            if response.ok:
                log.debug("notification %s sent", notice.event)
            elif response.token_is_dead:
                log.info("notification %s: the device token is gone (%s %s), registration dropped", notice.event, response.status, response.reason)
                self.registry.remove_token(record["token"])
            elif response.retryable and notice.attempts + 1 < MAX_ATTEMPTS:
                failed.append(device_id)
                retry_after = max(retry_after, response.retry_after or min(2 ** (notice.attempts + 1) * 2, 30))
            else:
                log.error("notification %s failed: %s %s", notice.event, response.status, response.reason)
        if failed:
            notice.remaining, notice.attempts = failed, notice.attempts + 1
            notice.due = now + retry_after
            with self._lock:
                self._queue.append(notice)

    # MARK: Events

    def needs_input(
        self, session_id: str, profile: str, title: str, kind: str, request_id: str, text: str, reason: str | None,
        choices: list[str] | None, questions: int, agent: str = "", delay: float = 0.0,
    ) -> Notice:
        """Something waits for the user: an approval, a question, a password, an MCP server's form, a connection card (enable /
        install / authorize), or a kind a newer Hermes adds.

        An approval, a question, an MCP form and a connection card put their own words in the notification (Hermes redacted
        the first three already; the connection's words are server names). A password, a secret value, a vault prompt and any
        kind this plugin does not know say a fixed sentence: whatever such a prompt names (a variable, a site, a command)
        stays in the chat. Only an approval and a one-part question are answered from the notification; every other kind
        opens the chat (the `hermes.input` category's Open action)."""
        offered: list[str] = []
        if kind == "approval":
            category, subtitle = APPROVAL, "Needs your approval"
            body = first_line(reason or "") or first_line(text) or "Approve a command"
        elif kind == "clarify":
            subtitle = "Needs your input"
            body = first_line(text) or "Hermes has a question"
            if questions == 1 and choices and 2 <= len(choices) <= MAX_CHOICES:
                category = clarify_choices_category(len(choices))
                offered = [cut(c, 60) for c in choices]
                # The buttons are numbered (a category's actions are fixed in the app): the text says what each number is.
                body = f"{body}  " + " · ".join(f"{i + 1} {c}" for i, c in enumerate(offered))
            elif questions == 1:
                category = CLARIFY_TEXT
            else:
                category = INPUT
        elif kind == "elicitation":
            category, subtitle, body = INPUT, "Needs your input", first_line(text) or "An MCP server asks for your input."
        elif kind == "connection":
            category, subtitle, body = INPUT, "Needs your approval", first_line(text) or "Hermes asks to set up a connection."
        elif kind == "sudo":
            category, subtitle, body = INPUT, "Needs your input", "Hermes needs a password to continue."
        else:
            category, subtitle, body = INPUT, "Needs your input", "Hermes needs your input to continue."
        extra: dict[str, Any] = {"kind": kind, "request": request_id}
        if offered:
            extra["choices"] = offered
        notice = Notice(
            "needs_input", f"need:{session_id}:{request_id}", cut(title or agent or "Hermes", 80), cut(body, 200), category,
            session_id, collapse_id("need", session_id), profile, subtitle, session_id, chat_url(session_id, profile), extra,
        )
        self.submit(notice, delay)
        return notice

    def finished(self, session_id: str, profile: str, title: str, reply: str, started_at: float) -> Notice:
        """A reply finished: the first line of it, once the chat has had `notify_delay` to be opened."""
        notice = Notice(
            "finished", f"done:{session_id}:{int(started_at)}", cut(title or "Hermes", 80), cut(first_line(reply) or "Finished", 200),
            FINISHED, session_id, collapse_id("chat", session_id), profile, "", session_id, chat_url(session_id, profile),
        )
        self.submit(notice, self._config().notify_delay)
        return notice

    def other_client(self, session_id: str, profile: str, title: str, message: str, started_at: float) -> Notice:
        """A message another device sent into a chat (the turn it started runs here)."""
        notice = Notice(
            "other_client", f"msg:{session_id}:{int(started_at)}", cut(title or "Hermes", 80), cut(first_line(message), 200), MESSAGE,
            session_id, collapse_id("chat", session_id), profile, "New message", session_id, chat_url(session_id, profile),
        )
        notice.was_front = [device_id for device_id, _ in self.registry.notification_devices() if self.registry.foreground(device_id)]
        self.submit(notice, self._config().notify_delay)
        return notice

    def room_message(self, room_id: str, member: str, text: str, turn_id: str, title: str = "", delay: float | None = None) -> Notice:
        """A bot's message in a group chat."""
        notice = Notice(
            "other_client", f"room:{room_id}:{turn_id}:{member}", cut(title or "Group chat", 80),
            cut(f"{member}: {first_line(text)}" if member else first_line(text), 200), ROOM, room_id,
            collapse_id("room", room_id), "", "New message", room_id, room_url(room_id), {"room": room_id},
        )
        self.submit(notice, self._config().notify_delay if delay is None else delay)
        return notice

    def room_needs_input(self, room_id: str, member: str, command: str, request_id: str, title: str = "") -> Notice:
        notice = Notice(
            "needs_input", f"room-need:{room_id}:{request_id}", cut(title or "Group chat", 80),
            cut(f"{member}: {first_line(command)}" if member else first_line(command), 200), INPUT, room_id,
            collapse_id("room-need", room_id), "", "Needs your approval", room_id, room_url(room_id),
            {"kind": "approval", "room": room_id, "request": request_id},
        )
        self.submit(notice)
        return notice

    def schedule(self, job_id: str, name: str, profile: str, ok: bool, text: str, run_at: str) -> Notice:
        """A scheduled job finished (`text`: the start of its output) or failed (`text`: the error)."""
        notice = Notice(
            "schedule", f"job:{profile}:{job_id}:{run_at}", cut(name or "Scheduled job", 80),
            cut(first_line(text) or ("Finished" if ok else "Failed"), 200), SCHEDULE, f"job:{job_id}",
            collapse_id("job", profile, job_id), profile, "Scheduled job finished" if ok else "Scheduled job failed", "",
            schedule_url(job_id, profile), {"job": job_id, "ok": ok},
        )
        self.submit(notice)
        return notice
