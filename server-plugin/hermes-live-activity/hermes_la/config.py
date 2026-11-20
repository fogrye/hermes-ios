"""Where the plugin keeps its files and how it is configured.

Hermes runs one plugin copy per process (the dashboard answers the app's registrations, the gateway fires the turn hooks)
and per profile, so everything the copies share lives in one folder under the *root* Hermes home, whatever profile a hook
runs for:

    <root home>/plugin-data/hermes-live-activity/config.json     APNs key id, team id, key path, bundle id (or the relay)
    <root home>/plugin-data/hermes-live-activity/registry.json   registered activities, devices and notification tokens

`config.json` keys (each may also come from the environment as `HERMES_LA_<KEY>`, which wins):

    key_id        10-character id of the APNs Auth Key (developer.apple.com -> Keys)
    team_id       10-character Apple Developer Team ID
    key_path      path of the downloaded `AuthKey_<key id>.p8`
    bundle_id     the app's bundle id, e.g. xyz.kuvshynov.hermes (the push topic is `<bundle id>` for notifications and
                  `<bundle id>.push-type.liveactivity` for Live Activities)
    relay_url     a relay that holds the APNs key instead of this server; used when none of `key_id`, `team_id`, `key_path` is set
    relay_secret  the per-server secret the relay is called with (`authorization: Bearer <secret>`)
    transport     `auto` (default: HTTP/2 through httpx when `h2` is installed, else the `curl` program), `httpx` or `curl`
                  (direct APNs only; a relay is called with plain HTTPS)
    apns_base_url overrides the APNs host (tests only)
    ca_bundle     PEM file the APNs host's certificate is checked against (tests only)
    min_update_interval  seconds between two routine pushes to one activity (default 4)
    keepalive_interval   seconds a running turn may go without a push before one is sent anyway (default 90)
    start_delay   seconds a turn must run before a push-to-start opens an activity for it (default 8)
    notify_delay  seconds a finished reply, a message from another device and a bot's message wait before the notification goes
                  out, so a chat the user opens meanwhile needs none (default 3)
"""

from __future__ import annotations

import json
import os
from dataclasses import dataclass
from pathlib import Path

PLUGIN_NAME = "hermes-live-activity"
VERSION = "1.1.0"
API_VERSION = 1


def current_home() -> Path:
    """The Hermes home of the profile this code runs for (a hook under profile `scout`: `<root>/profiles/scout`)."""
    try:
        from hermes_constants import get_hermes_home  # type: ignore[import-not-found]

        return Path(get_hermes_home())
    except Exception:  # not running inside Hermes (tests, tooling)
        return Path(os.environ.get("HERMES_HOME") or Path.home() / ".hermes")


def root_home(home: Path | None = None) -> Path:
    home = home or current_home()
    if home.parent.name == "profiles":
        return home.parent.parent
    return home


def profile_name(home: Path | None = None) -> str:
    """The profile `home` belongs to; `""` for the default one."""
    home = home or current_home()
    return home.name if home.parent.name == "profiles" else ""


def data_dir() -> Path:
    override = os.environ.get("HERMES_LA_DATA_DIR")
    return Path(override) if override else root_home() / "plugin-data" / PLUGIN_NAME


@dataclass(frozen=True)
class Config:
    key_id: str = ""
    team_id: str = ""
    key_path: str = ""
    bundle_id: str = ""
    relay_url: str = ""
    relay_secret: str = ""
    transport: str = "auto"
    apns_base_url: str = ""
    ca_bundle: str = ""
    min_update_interval: float = 4.0
    keepalive_interval: float = 90.0
    start_delay: float = 8.0
    notify_delay: float = 3.0

    @property
    def backend(self) -> str:
        """`direct` (this server signs for APNs with its own key) or `relay`: any `key_*` setting selects direct, a relay is
        used only when there is none and `relay_url` or `relay_secret` is set."""
        if self.key_id or self.team_id or self.key_path:
            return "direct"
        return "relay" if self.relay_url or self.relay_secret else "direct"

    def missing(self) -> list[str]:
        """What still has to be set before a push can be sent."""
        if self.backend == "relay":
            wanted = {"relay_url": self.relay_url, "relay_secret": self.relay_secret, "bundle_id": self.bundle_id}
        else:
            wanted = {"key_id": self.key_id, "team_id": self.team_id, "key_path": self.key_path, "bundle_id": self.bundle_id}
        return [name for name, value in wanted.items() if not value]


_NUMBERS = {"min_update_interval", "keepalive_interval", "start_delay", "notify_delay"}
_STRINGS = {"key_id", "team_id", "key_path", "bundle_id", "relay_url", "relay_secret", "transport", "apns_base_url", "ca_bundle"}


def load_config(directory: Path | None = None) -> Config:
    directory = directory or data_dir()
    values: dict[str, object] = {}
    try:
        raw = json.loads((directory / "config.json").read_text(encoding="utf-8"))
        if isinstance(raw, dict):
            values.update(raw)
    except (OSError, ValueError):
        pass
    for name in _STRINGS | _NUMBERS:
        env = os.environ.get(f"HERMES_LA_{name.upper()}")
        if env:
            values[name] = env
    clean: dict[str, object] = {}
    for name in _STRINGS:
        if isinstance(values.get(name), str):
            clean[name] = values[name].strip()
    for name in _NUMBERS:
        try:
            number = float(values[name])  # type: ignore[arg-type]
        except (KeyError, TypeError, ValueError):
            continue
        if number >= 0:
            clean[name] = number
    if clean.get("transport") not in (None, "auto", "httpx", "curl"):
        clean.pop("transport")
    if clean.get("key_path"):
        clean["key_path"] = os.path.expanduser(str(clean["key_path"]))
    return Config(**clean)  # type: ignore[arg-type]
