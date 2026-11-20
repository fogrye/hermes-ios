"""Dashboard routes of the Hermes Live Activity plugin (`/api/plugins/hermes-live-activity/...`); see `hermes_la/api.py`."""

from __future__ import annotations

import sys
from pathlib import Path

_PLUGIN_DIR = str(Path(__file__).resolve().parent.parent)
if _PLUGIN_DIR not in sys.path:
    sys.path.insert(0, _PLUGIN_DIR)

from hermes_la.api import router  # noqa: E402,F401
