"""Hermes Live Activity: pushes the app's Lock Screen activity and its notifications through APNs while the phone is locked.

This file is the agent-side half: it registers the turn hooks (they run in the process that runs the agent) and starts the
engine whose thread sends the pushes. The dashboard-side half, the REST routes the app registers its activities and
notification token on, is `dashboard/plugin_api.py`. Both use the `hermes_la` package next to this file and share their state
through files (see `hermes_la/config.py`).
"""

from __future__ import annotations

import logging
import sys
from pathlib import Path

_HERE = str(Path(__file__).resolve().parent)
log = logging.getLogger("hermes_live_activity")


def register(ctx) -> None:
    if _HERE not in sys.path:
        sys.path.insert(0, _HERE)
    from hermes_la import hooks

    for name, callback in hooks.HOOKS.items():
        try:
            ctx.register_hook(name, callback)
        except Exception:  # a Hermes without that hook still gets the others
            log.warning("hermes-live-activity: this Hermes has no hook %s", name)
    hooks.ensure_started()
