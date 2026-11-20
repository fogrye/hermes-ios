"""The registry: activities the app registered and the devices they belong to.

One JSON file shared by every Hermes process that runs this plugin. The dashboard writes it (the app registers over
REST); the gateway reads it from the turn hooks. Writers take an exclusive lock on a sidecar file and replace the file
atomically; readers never lock: they re-read when the file's modification time or size changed.
"""

from __future__ import annotations

import contextlib
import copy
import fcntl
import json
import os
import threading
import time
from pathlib import Path
from typing import Any, Callable

#: An activity lives at most eight hours (ActivityKit's own limit) and its token is useless after.
ACTIVITY_TTL = 8 * 3600
#: How long a foreground announcement holds: the app renews it every 20 s while it is open.
FOREGROUND_LEASE = 45.0


def empty() -> dict[str, Any]:
    return {"version": 1, "activities": {}, "devices": {}}


class Registry:
    def __init__(self, path: Path, clock: Callable[[], float] = time.time) -> None:
        self.path = Path(path)
        self._clock = clock
        self._cache: dict[str, Any] = empty()
        self._stamp: tuple[int, int] | None = None
        self._lock = threading.RLock()

    # MARK: Reading

    def snapshot(self) -> dict[str, Any]:
        """The current content (a shared object: callers must not change it)."""
        with self._lock:
            try:
                info = self.path.stat()
                stamp = (info.st_mtime_ns, info.st_size)
            except OSError:
                self._cache, self._stamp = empty(), None
                return self._cache
            if stamp != self._stamp:
                try:
                    data = json.loads(self.path.read_text(encoding="utf-8"))
                    if not isinstance(data, dict):
                        raise ValueError("registry is not an object")
                    data.setdefault("activities", {})
                    data.setdefault("devices", {})
                    self._cache, self._stamp = data, stamp
                except (OSError, ValueError):
                    # A half-written or damaged file: keep what was known, the next change replaces it.
                    pass
            return self._cache

    def activities_for_session(self, session_id: str) -> list[dict[str, Any]]:
        return [a for a in self.snapshot()["activities"].values() if a.get("session_id") == session_id]

    def activity(self, activity_id: str) -> dict[str, Any] | None:
        return self.snapshot()["activities"].get(activity_id)

    def device(self, device_id: str) -> dict[str, Any]:
        return self.snapshot()["devices"].get(device_id) or {}

    def foreground(self, device_id: str) -> bool:
        """The app on this device is open and updates the activity itself."""
        return float(self.device(device_id).get("foreground_until") or 0) > self._clock()

    def away_for(self, device_id: str) -> float:
        """Seconds since the app on this device was last open (a left app counts from its message, a lapsed lease from its end);
        `inf` for a device that never reported being open."""
        device = self.device(device_id)
        until = float(device.get("foreground_until") or 0)
        if until > self._clock():
            return 0.0
        since = max(until, float(device.get("left_at") or 0))
        return self._clock() - since if since else float("inf")

    def push_to_start_devices(self) -> list[tuple[str, dict[str, Any]]]:
        return [
            (device_id, device) for device_id, device in self.snapshot()["devices"].items()
            if isinstance(device.get("push_to_start"), dict) and device["push_to_start"].get("token")
        ]

    # MARK: Writing

    def mutate(self, change: Callable[[dict[str, Any]], Any]) -> Any:
        """Runs `change` on a private copy of the data under the file lock and stores the result."""
        self.path.parent.mkdir(parents=True, exist_ok=True)
        with contextlib.suppress(OSError):
            os.chmod(self.path.parent, 0o700)
        lock_path = self.path.with_suffix(".lock")
        with open(lock_path, "a+") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            try:
                try:
                    data = json.loads(self.path.read_text(encoding="utf-8"))
                    if not isinstance(data, dict):
                        raise ValueError
                except (OSError, ValueError):
                    data = empty()
                data.setdefault("activities", {})
                data.setdefault("devices", {})
                data = copy.deepcopy(data)
                result = change(data)
                self._prune(data)
                temp = self.path.with_suffix(f".tmp{os.getpid()}")
                temp.write_text(json.dumps(data, separators=(",", ":")), encoding="utf-8")
                os.chmod(temp, 0o600)
                os.replace(temp, self.path)
                with self._lock:
                    self._stamp = None
                return result
            finally:
                fcntl.flock(lock, fcntl.LOCK_UN)

    def _prune(self, data: dict[str, Any]) -> None:
        now = self._clock()
        data["activities"] = {
            key: value for key, value in data["activities"].items()
            if now - float(value.get("registered_at") or now) < ACTIVITY_TTL
        }

    def upsert_activity(self, record: dict[str, Any]) -> None:
        def change(data: dict[str, Any]) -> None:
            now = self._clock()
            previous = data["activities"].get(record["activity_id"]) or {}
            merged = {**previous, **record}
            merged["registered_at"] = previous.get("registered_at") or now
            merged["updated_at"] = now
            merged["sync_seq"] = int(previous.get("sync_seq") or 0) + 1
            data["activities"][record["activity_id"]] = merged

        self.mutate(change)

    def remove_activity(self, activity_id: str) -> bool:
        def change(data: dict[str, Any]) -> bool:
            return data["activities"].pop(activity_id, None) is not None

        return bool(self.mutate(change))

    def set_push_to_start(self, device_id: str, record: dict[str, Any] | None) -> None:
        def change(data: dict[str, Any]) -> None:
            device = data["devices"].setdefault(device_id, {})
            if record is None:
                device.pop("push_to_start", None)
            else:
                device["push_to_start"] = {**record, "updated_at": self._clock()}

        self.mutate(change)

    def set_presence(self, device_id: str, foreground: bool, activity_ids: list[str]) -> None:
        """The app is open (a lease, renewed every 20 s) or left: the activities of the device are then pushed a fresh state."""
        def change(data: dict[str, Any]) -> None:
            device = data["devices"].setdefault(device_id, {})
            device["foreground_until"] = self._clock() + FOREGROUND_LEASE if foreground else 0
            if not foreground:
                device["left_at"] = self._clock()
                for activity in data["activities"].values():
                    if activity.get("device_id") == device_id and (not activity_ids or activity["activity_id"] in activity_ids):
                        activity["sync_seq"] = int(activity.get("sync_seq") or 0) + 1

        self.mutate(change)
