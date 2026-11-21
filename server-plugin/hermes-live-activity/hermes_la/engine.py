"""Turn tracking and push scheduling.

`Engine` turns Hermes' hook calls into one `Turn` per stored session (the app's own `TurnTracker`, on the server's side)
and, for every activity the app registered for that session, a content state. `Dispatcher` decides *when* a state goes
out and sends it: routine updates at most one per `min_update_interval` (the last state always follows), a request for the
user and the end of the turn at once, a keep-alive for a long quiet turn, nothing at all while the app is open and
updating the activity itself.

Hook callbacks only change memory and wake the dispatcher thread; they never wait for the network.
"""

from __future__ import annotations

import json
import logging
import threading
import time
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Callable

from . import content, notify
from .apns import ApnsClient, ApnsUnavailable, Response
from .config import Config, current_home, profile_name
from .content import Turn
from .notify import Notifier
from .store import Registry

#: How often a profile's scheduled jobs are looked at for a finished run.
JOB_SCAN_INTERVAL = 5.0

log = logging.getLogger("hermes_live_activity")

#: How long a finished or silent turn is remembered.
TURN_TTL = 6 * 3600
#: A keep-alive moves the stale date this far ahead (the app's own is 150 s).
STALE_AFTER = 240.0
#: A push-to-start waits this long after the app was last open: the app starts (and registers) its own activity 8 s into a turn,
#: also when it was left meanwhile, and a push-to-start then would show the turn twice.
START_GRACE = 12.0
#: How long a finished activity stays on the Lock Screen when nobody is looking.
LINGER = {"done": 120.0, "stopped": 120.0, "failed": 300.0}
MAX_ATTEMPTS = 3


@dataclass
class Pending:
    event: str  # update | end | start
    state: dict[str, Any]
    #: Goes out at once, past the throttle.
    critical: bool
    #: APNs priority 10 (a request for the user, the end of a turn, a start); routine updates are priority 5.
    urgent: bool = False
    alert: dict[str, str] | None = None
    dismiss_in: float | None = None
    attributes: dict[str, Any] | None = None
    started_at: float = 0.0


@dataclass
class Slot:
    key: str
    activity_id: str = ""
    device_id: str = ""
    pending: Pending | None = None
    due: float = 0.0
    last_sent: float = 0.0
    last_state: dict[str, Any] | None = None
    attempts: int = 0
    #: The time of the last try, answered or not (a keep-alive waits from there), and the earliest time of the next after a retryable error.
    last_attempt: float = 0.0
    last_timestamp: float = 0.0
    not_before: float = 0.0


class Dispatcher:
    """Sends the states the engine hands over. `run_due` is the unit of work; `start` runs it on a thread."""

    def __init__(
        self, registry: Registry, config: Callable[[], Config], clock: Callable[[], float] = time.time,
        client_factory: Callable[[Config], ApnsClient] = ApnsClient, on_result: Callable[[dict[str, Any]], None] | None = None,
    ) -> None:
        self.registry = registry
        self._config = config
        self._clock = clock
        self._client_factory = client_factory
        self._on_result = on_result or (lambda _: None)
        self._client: ApnsClient | None = None
        self._client_config: Config | None = None
        self._complained: str | None = None
        self.slots: dict[str, Slot] = {}
        self._cond = threading.Condition()
        self._thread: threading.Thread | None = None
        self._stopping = False

    # MARK: Queueing

    def submit(
        self, key: str, pending: Pending, activity_id: str = "", device_id: str = "", force: bool = False,
    ) -> None:
        config = self._config()
        with self._cond:
            slot = self.slots.setdefault(key, Slot(key, activity_id, device_id))
            if slot.pending is not None and slot.pending.event == "end" and pending.event != "end":
                return  # an end never gives way to a later update
            if not force and pending.event == "update" and not pending.alert and slot.pending is None and slot.last_state == pending.state:
                return  # nothing the Lock Screen would show changed
            slot.pending = pending
            slot.attempts = 0
            now = self._clock()
            if pending.critical or slot.last_sent == 0:
                slot.due = now
            else:
                slot.due = max(now, slot.last_sent + config.min_update_interval)
            slot.due = max(slot.due, slot.not_before)
            self._cond.notify_all()

    def last_activity(self, key: str) -> float:
        with self._cond:
            slot = self.slots.get(key)
            return max(slot.last_sent, slot.last_attempt) if slot else 0.0

    def client(self) -> ApnsClient | None:
        """The APNs client the notifications go through (`None`: the plugin is not set up)."""
        return self._client_for(self._config())

    def report(self, result: dict[str, Any]) -> None:
        self._on_result(result)

    # MARK: Sending

    def run_due(self, now: float | None = None) -> float | None:
        """Sends everything that is due; returns when the next send is due (`None`: nothing waits)."""
        now = self._clock() if now is None else now
        while True:
            with self._cond:
                due = [s for s in self.slots.values() if s.pending is not None and s.due <= now]
                if not due:
                    waiting = [s.due for s in self.slots.values() if s.pending is not None]
                    return min(waiting) if waiting else None
                slot = min(due, key=lambda s: s.due)
                pending, slot.pending = slot.pending, None
            slot.last_attempt = now
            self._deliver(slot, pending, now)

    def _client_for(self, config: Config) -> ApnsClient | None:
        if self._client is None or self._client_config != config:
            if self._client is not None:
                self._client.close()
                self._client = None
            try:
                self._client = self._client_factory(config)
                self._client_config = config
                self._complained = None
            except ApnsUnavailable as exc:
                if self._complained != str(exc):
                    log.warning("Live Activity pushes are off: %s", exc)
                    self._complained = str(exc)
                self._on_result({"at": self._clock(), "ok": False, "error": str(exc)})
                return None
        return self._client

    def _deliver(self, slot: Slot, pending: Pending, now: float) -> None:
        config = self._config()
        if pending.event == "start":
            device = self.registry.device(slot.device_id)
            target = device.get("push_to_start") or {}
            token = target.get("token")
            environment, bundle = target.get("environment", "sandbox"), target.get("bundle_id", "")
        else:
            record = self.registry.activity(slot.activity_id)
            token = record.get("push_token") if record else None
            environment = record.get("environment", "sandbox") if record else "sandbox"
            bundle = record.get("bundle_id", "") if record else ""
        if not token:
            self.slots.pop(slot.key, None)
            return
        client = self._client_for(config)
        if client is None:
            return
        bundle = bundle or config.bundle_id
        if bundle != config.bundle_id:
            log.warning("activity %s is registered for bundle %s, the plugin is configured for %s: dropped",
                        slot.activity_id or slot.device_id, bundle, config.bundle_id)
            self._forget(slot, pending)
            return
        # `timestamp` orders the pushes of one activity: two in the same second must still be told apart.
        stamp = max(now, slot.last_timestamp + 1.0)
        slot.last_timestamp = stamp
        payload = content.build_payload(
            pending.event, pending.state, stamp, stale_in=STALE_AFTER if pending.event != "end" else None,
            dismiss_in=pending.dismiss_in, alert=pending.alert,
            attributes=pending.attributes, attributes_type="TurnActivityAttributes" if pending.event == "start" else None,
        )
        body = content.encode(payload)
        priority = 10 if pending.urgent or pending.alert else 5
        expiration = int(now + 300) if priority == 10 else 0
        response = client.send(token, environment, bundle, body, priority, expiration=expiration)
        self._settle(slot, pending, response, now)

    def _forget(self, slot: Slot, pending: Pending) -> None:
        self.slots.pop(slot.key, None)
        if pending.event == "start":
            self.registry.set_push_to_start(slot.device_id, None)
        else:
            self.registry.remove_activity(slot.activity_id)

    def _settle(self, slot: Slot, pending: Pending, response: Response, now: float) -> None:
        label = slot.activity_id or f"start:{slot.device_id}"
        slot.last_attempt = now
        self._on_result({"at": now, "ok": response.ok, "status": response.status, "reason": response.reason, "event": pending.event})
        if response.ok:
            slot.last_sent, slot.last_state, slot.attempts, slot.not_before = now, pending.state, 0, 0.0
            log.debug("push %s %s ok", pending.event, label)
            if pending.event == "end":
                self.slots.pop(slot.key, None)
                self.registry.remove_activity(slot.activity_id)
            return
        if response.token_is_dead:
            log.info("push %s %s: the device token is gone (%s %s), registration dropped", pending.event, label, response.status, response.reason)
            self._forget(slot, pending)
            return
        if response.retryable and slot.attempts < MAX_ATTEMPTS:
            slot.attempts += 1
            delay = response.retry_after or min(2 ** slot.attempts * 2, 30)
            with self._cond:
                if slot.pending is None:  # a newer state may already wait: it wins
                    slot.pending = pending
                slot.due = slot.not_before = now + delay
                self._cond.notify_all()
            log.info("push %s %s: %s %s, retry %d in %.0fs", pending.event, label, response.status, response.reason, slot.attempts, delay)
            return
        log.error("push %s %s failed: %s %s", pending.event, label, response.status, response.reason)

    # MARK: Thread

    def start(self, tick: Callable[[float], None]) -> None:
        if self._thread is not None:
            return

        def loop() -> None:
            while not self._stopping:
                try:
                    now = self._clock()
                    tick(now)
                    next_due = self.run_due(now)
                except Exception:  # health: the loop must outlive any one failure
                    log.exception("Live Activity dispatcher")
                    next_due = None
                with self._cond:
                    wait = 1.0 if next_due is None else max(0.05, min(1.0, next_due - self._clock()))
                    self._cond.wait(timeout=wait)

        self._thread = threading.Thread(target=loop, name="hermes-live-activity", daemon=True)
        self._thread.start()

    def stop(self) -> None:
        self._stopping = True
        with self._cond:
            self._cond.notify_all()
        if self._thread is not None:
            self._thread.join(timeout=5)
            self._thread = None


class Engine:
    def __init__(
        self, registry: Registry, dispatcher: Dispatcher, config: Callable[[], Config], clock: Callable[[], float] = time.time,
    ) -> None:
        self.registry = registry
        self.dispatcher = dispatcher
        self._config = config
        self._clock = clock
        self.turns: dict[str, Turn] = {}
        self._lock = threading.RLock()
        self._seen_seq: dict[str, int] = {}
        self._was_live: dict[str, bool] = {}
        self._primed = False
        self._started: set[tuple[str, str]] = set()
        self.notifier = Notifier(registry, config, clock, client=dispatcher.client, on_result=dispatcher.report)
        #: Where the profile's scheduled jobs live; replaceable for tests.
        self.home: Callable[[], Path] = current_home
        self._jobs: dict[str, Any] = {}
        self._jobs_primed = False
        self._jobs_scanned = 0.0
        #: The last reply of each scheduled job's run (`job id -> (text, ok)`), for its notification.
        self._cron_replies: dict[str, tuple[str, bool]] = {}
        #: A group-chat member's message as it streams: `(room, turn, member) -> {"text", "last"}`.
        self._rooms: dict[tuple[str, str, str], dict[str, Any]] = {}

    # MARK: Hook facade

    def turn_started(
        self, session_id: str, user_message: Any = "", profile: str = "", platform: str = "", parent_session_id: str = "",
    ) -> None:
        message = user_message if isinstance(user_message, str) else ""
        with self._lock:
            turn = Turn(
                session_id, self._clock(), profile=profile, title=content.compact(message, 60),
                platform=platform or "", parent_session_id=parent_session_id or "",
            )
            self.turns[session_id] = turn
        self._publish(session_id)
        if self._notifiable(turn) and message.strip():
            # From another device unless the chat is in front of the user on this one (decided when the notice is due).
            self.notifier.other_client(session_id, profile, self._title(session_id, turn), message, turn.started_at)

    def tool_started(self, session_id: str, name: str, args: Any, call_id: str | None) -> None:
        with self._lock:
            turn = self._turn(session_id)
            if turn is None:
                return
            turn.base, turn.tool_name, turn.tool_args, turn.tool_call_id = "tool", name, args, call_id
            if name == "clarify":
                turn.clarify = _clarify_shape(args)
        self._publish(session_id)

    def tool_finished(self, session_id: str, call_id: str | None) -> None:
        with self._lock:
            turn = self._turn(session_id)
            if turn is None:
                return
            if turn.tool_call_id is None or call_id is None or turn.tool_call_id == call_id:
                turn.base, turn.tool_call_id, turn.tool_name, turn.tool_args = "thinking", None, "", None
            # The tool ran, so whatever it waited on was answered.
            self._clear_requests(turn)
        self._publish(session_id)

    def reasoning(self, session_id: str) -> None:
        with self._lock:
            turn = self._turn(session_id)
            if turn is None or turn.base in ("tool", "thinking"):
                return
            turn.base = "thinking"
        self._publish(session_id)

    def writing(self, session_id: str) -> None:
        with self._lock:
            turn = self._turn(session_id)
            if turn is None or (turn.base == "writing" and not turn.requests):
                return
            turn.base, turn.tool_call_id, turn.tool_name, turn.tool_args = "writing", None, "", None
            self._clear_requests(turn)
        self._publish(session_id)

    def request_opened(
        self, session_id: str, request_id: str, kind: str, text: str, reason: str | None = None, delay: float = 0.0,
    ) -> None:
        """`kind`: `approval`, `clarify`, `sudo` (a password), `elicitation` (an MCP server's form), `connection` (enable /
        install / authorize an MCP server, a plugin or an account) or any kind a newer Hermes adds. `delay` holds the
        notification back: a request that is answered or withdrawn meanwhile (a connection that needed no card) sends none."""
        with self._lock:
            turn = self._turn(session_id)
            if turn is None:
                return
            if any(r["id"] == request_id for r in turn.requests):
                return
            turn.requests.append({"id": request_id, "kind": kind, "text": text, "reason": reason})
            clarify = dict(turn.clarify or {}) if kind == "clarify" else {}
        self.registry.track_request(f"{session_id}:{request_id}", session_id, True)
        self._publish(session_id)
        if self._notifiable(turn):
            self.notifier.needs_input(
                session_id, turn.profile, self._title(session_id, turn), kind,
                request_id, text, reason, clarify.get("choices"), int(clarify.get("questions") or 1),
                agent=turn.profile.title() if turn.profile else "Hermes", delay=delay,
            )

    def connection_opened(self, session_id: str, call_id: str, text: str) -> None:
        """A `manage_connections` / `manage_catalog` call that opens a card in the app. The notification waits `notify_delay`: a
        call that needs nothing from the user (the server was already enabled) finishes first and sends none."""
        self.request_opened(session_id, f"connection-{call_id}", "connection", text, delay=self._config().notify_delay)

    def request_resolved(self, session_id: str, request_id: str) -> None:
        with self._lock:
            turn = self._turn(session_id)
            if turn is None:
                return
            before = len(turn.requests)
            turn.requests = [r for r in turn.requests if r["id"] != request_id]
            if len(turn.requests) == before:
                return
        self.registry.track_request(f"{session_id}:{request_id}", session_id, False)
        self.notifier.cancel(f"need:{session_id}:{request_id}")
        self._publish(session_id)

    def answer_text(self, session_id: str, text: Any) -> None:
        """The reply, kept for the excerpt of the finished activity and the first line of its notification."""
        with self._lock:
            turn = self._turn(session_id)
            if turn is not None and isinstance(text, str):
                turn.excerpt = content.cut(text, 140) or None
                turn.reply = text

    def turn_finished(self, session_id: str, completed: bool, failed: bool, interrupted: bool) -> None:
        with self._lock:
            turn = self._turn(session_id)
            if turn is None:
                return
            turn.outcome = "stopped" if interrupted else "failed" if failed or not completed else "done"
            if turn.outcome != "done":
                turn.excerpt = None
            self._clear_requests(turn)
            turn.duration = max(self._clock() - turn.started_at, 0.0)
        self._publish(session_id)
        with self._lock:
            self.turns.pop(session_id, None)
        self._turn_notice(turn)

    def _clear_requests(self, turn: Turn) -> None:
        """Nothing waits on the user any more: the badge stops counting it and a notice still queued is withdrawn."""
        for request in turn.requests:
            self.registry.track_request(f"{turn.session_id}:{request['id']}", turn.session_id, False)
            self.notifier.cancel(f"need:{turn.session_id}:{request['id']}")
        turn.requests.clear()

    # MARK: Notifications

    @staticmethod
    def _notifiable(turn: Turn) -> bool:
        return turn.platform not in notify.IGNORED_PLATFORMS and not turn.parent_session_id

    def _title(self, session_id: str, turn: Turn | None = None) -> str:
        """The chat's title as the app registered it for its activity, else the start of the turn's first message."""
        for record in self.registry.activities_for_session(session_id):
            title = (record.get("base") or {}).get("chatTitle")
            if title:
                return str(title)
        return (turn.title if turn else "") or ""

    def _turn_notice(self, turn: Turn) -> None:
        """A scheduled run remembers its reply for the job's notification; a chat's turn that finished well notifies."""
        if turn.platform == "cron":
            job = turn.session_id[5:].rsplit("_", 2)[0] if turn.session_id.startswith("cron_") else ""
            if job:
                self._cron_replies[job] = (turn.reply or "", turn.outcome == "done")
            return
        if not self._notifiable(turn):
            return
        # A message notice still waiting for its delay gives way to the reply.
        self.notifier.cancel(f"msg:{turn.session_id}:{int(turn.started_at)}")
        if turn.outcome == "done" and (turn.reply or "").strip():
            self.notifier.finished(turn.session_id, turn.profile, self._title(turn.session_id, turn), turn.reply or "", turn.started_at)

    def _turn(self, session_id: str) -> Turn | None:
        turn = self.turns.get(session_id)
        return turn if turn is not None and not turn.finished else None

    # MARK: Publishing

    def state_for(self, record: dict[str, Any], turn: Turn) -> dict[str, Any]:
        return content.build_state(record.get("base") or {}, turn, record.get("show_tools", True), record.get("profile") or turn.profile)

    def _pending(self, state: dict[str, Any], turn: Turn, previous_phase: str | None) -> Pending:
        if turn.finished:
            return Pending("end", state, True, urgent=True, dismiss_in=LINGER.get(turn.outcome or "done", 120.0))
        needs = state["phase"] in content.NEEDS_INPUT
        return Pending("update", state, needs, urgent=needs, alert=content.alert_for(state) if needs and previous_phase != state["phase"] else None)

    def _publish(self, session_id: str, critical: bool = False, force: bool = False) -> None:
        with self._lock:
            turn = self.turns.get(session_id)
            if turn is None:
                return
            snapshot = Turn(**{**turn.__dict__, "requests": list(turn.requests)})
        for record in self.registry.activities_for_session(session_id):
            if self.registry.foreground(record.get("device_id", "")):
                continue  # the app is open and updates the activity itself
            state = self.state_for(record, snapshot)
            key = f"a:{record['activity_id']}"
            previous = self.dispatcher.slots.get(key)
            previous_phase = previous.last_state["phase"] if previous and previous.last_state else None
            pending = self._pending(state, snapshot, previous_phase)
            if pending.alert and self.notifier.covers(record.get("device_id", ""), "needs_input", snapshot.profile):
                pending.alert = None  # the device gets this as a notification, with its actions: one banner, not two
            if critical:
                pending.critical = True
            self.dispatcher.submit(key, pending, activity_id=record["activity_id"], device_id=record.get("device_id", ""), force=force)

    # MARK: Periodic work (runs on the dispatcher thread)

    def tick(self, now: float) -> None:
        config = self._config()
        activities = dict(self.registry.snapshot()["activities"])
        if not self._primed:
            self._seen_seq = {i: int(a.get("sync_seq") or 0) for i, a in activities.items()}
            self._primed = True
        with self._lock:
            for session_id, turn in list(self.turns.items()):
                if now - turn.started_at > TURN_TTL:
                    del self.turns[session_id]
        for activity_id, record in activities.items():
            turn = self.turns.get(record.get("session_id", ""))
            live = self.registry.foreground(record.get("device_id", ""))
            was_live = self._was_live.get(activity_id, False)
            self._was_live[activity_id] = live
            seq = int(record.get("sync_seq") or 0)
            seen = self._seen_seq.get(activity_id, 0)
            self._seen_seq[activity_id] = seq
            if turn is None or turn.finished or live:
                continue
            quiet = now - max(self.dispatcher.last_activity(f"a:{activity_id}"), float(record.get("registered_at") or 0))
            if seq > seen or was_live:
                self._publish(turn.session_id, critical=True, force=True)  # the app left (or just registered): catch the activity up
            elif quiet >= config.keepalive_interval:
                self._publish(turn.session_id, force=True)
        self._start_remote_activities(now, config)
        self._flush_rooms(now, config)
        self._scan_jobs(now)
        self.notifier.run_due(now)
        for activity_id in [i for i in self._seen_seq if i not in activities]:
            self._seen_seq.pop(activity_id, None)
            self._was_live.pop(activity_id, None)

    def _start_remote_activities(self, now: float, config: Config) -> None:
        """Push-to-start: a turn that runs on with no activity for it (started on another client, or by the app that has since
        been suspended) gets one on every device that offered a push-to-start token, once it has run `start_delay`."""
        devices = self.registry.push_to_start_devices()
        if not devices:
            return
        with self._lock:
            turns = [t for t in self.turns.values() if not t.finished and now - t.started_at >= config.start_delay]
        for turn in turns:
            if self.registry.activities_for_session(turn.session_id):
                continue
            for device_id, device in devices:
                if (turn.session_id, device_id) in self._started or self.registry.away_for(device_id) < START_GRACE:
                    continue
                self._started.add((turn.session_id, device_id))
                record = {"base": {"chatTitle": turn.title or "New chat", "agentName": turn.profile.title() if turn.profile else "Hermes"},
                          "profile": turn.profile, "show_tools": True}
                state = self.state_for(record, turn)
                pending = Pending(
                    "start", state, True, urgent=True, alert=content.start_alert(state),
                    attributes=content.start_attributes(turn.started_at), started_at=turn.started_at,
                )
                self.dispatcher.submit(f"s:{device_id}:{turn.session_id}", pending, device_id=device_id)
        if len(self._started) > 500:
            self._started = {k for k in self._started if k[0] in self.turns}

    # MARK: Group chats and scheduled jobs

    def room_activity(self, room_id: str, member_id: str, turn_id: str, kind: str, payload: Any) -> None:
        """`on_room_member_activity`: a member's streamed text becomes one notification once it has been quiet for `notify_delay`;
        an approval a member asks for notifies at once (answered in the app: a group chat's approvals are not a session's)."""
        body = payload if isinstance(payload, dict) else {}
        if kind == "message.delta" or (kind == "message.interim" and not body.get("already_streamed")):
            text = body.get("text")
            if isinstance(text, str) and text:
                with self._lock:
                    entry = self._rooms.setdefault((room_id, turn_id, member_id), {"text": "", "last": 0.0})
                    entry["text"] += text
                    entry["last"] = self._clock()
        elif kind == "request.opened":
            command = str(body.get("command") or body.get("description") or "")
            self.notifier.room_needs_input(room_id, member_id, command, str(body.get("request_id") or turn_id))

    def _flush_rooms(self, now: float, config: Config) -> None:
        with self._lock:
            quiet = [k for k, v in self._rooms.items() if now - v["last"] >= config.notify_delay]
            ready = [(k, self._rooms.pop(k)) for k in quiet]
        for (room_id, turn_id, member_id), entry in ready:
            if entry["text"].strip():
                self.notifier.room_message(room_id, member_id, entry["text"], turn_id, delay=0.0)

    def _scan_jobs(self, now: float) -> None:
        """Every few seconds: a scheduled job of this profile whose `last_run_at` moved has run; it is reported once, told apart by
        profile, job and run time (`Notifier` claims that key, so a second process that sees the run stays silent)."""
        if now - self._jobs_scanned < JOB_SCAN_INTERVAL:
            return
        self._jobs_scanned = now
        try:
            raw = json.loads((self.home() / "cron" / "jobs.json").read_text(encoding="utf-8"))
        except (OSError, ValueError):
            return
        listed = raw.get("jobs") if isinstance(raw, dict) else raw
        jobs = {str(j["id"]): j for j in listed if isinstance(j, dict) and j.get("id")} if isinstance(listed, list) else {}
        previous, self._jobs = self._jobs, {job_id: job.get("last_run_at") for job_id, job in jobs.items()}
        if not self._jobs_primed:
            self._jobs_primed = True  # runs from before this process started are old news
            return
        profile = profile_name(self.home())
        for job_id, job in jobs.items():
            at = job.get("last_run_at")
            if not at or previous.get(job_id) == at or job.get("last_status") == "cancelled":
                continue
            reply, _ = self._cron_replies.pop(job_id, ("", True))
            ok = job.get("last_status") in ("ok", "delivery_failed")
            text = reply if ok else str(job.get("last_error") or reply or "")
            self.notifier.schedule(job_id, str(job.get("name") or job_id), profile, ok, text, str(at))
        if len(self._cron_replies) > 100:
            self._cron_replies.clear()


def _clarify_shape(args: Any) -> dict[str, Any]:
    """How many questions a `clarify` call asks and, for exactly one, its choices (what a notification can offer as buttons)."""
    questions = args.get("questions") if isinstance(args, dict) else None
    if not isinstance(questions, list) or not questions:
        return {"questions": 1}
    shape: dict[str, Any] = {"questions": len(questions)}
    first = questions[0] if isinstance(questions[0], dict) else {}
    if len(questions) == 1 and isinstance(first.get("choices"), list):
        shape["choices"] = [str(c) for c in first["choices"] if isinstance(c, (str, int, float))]
    return shape
