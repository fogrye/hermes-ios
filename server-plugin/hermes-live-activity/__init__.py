"""Hermes Live Activity: pushes the app's Lock Screen activity through APNs while the phone is locked.

This file is the agent-side half: it registers the turn hooks (they run in the process that runs the agent). The
dashboard-side half, the REST routes the app registers its activities on, is `dashboard/plugin_api.py`. Both use the
`hermes_la` package next to this file and share their state through files (see `hermes_la/config.py`).
"""

from __future__ import annotations

import sys
from pathlib import Path

_HERE = str(Path(__file__).resolve().parent)


def register(ctx) -> None:
    if _HERE not in sys.path:
        sys.path.insert(0, _HERE)
    from hermes_la.hooks import HOOKS

    for name, callback in HOOKS.items():
        ctx.register_hook(name, callback)
