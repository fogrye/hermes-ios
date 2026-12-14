#!/bin/sh
# Installs Hermes Agent for a CI runner: the dashboard that scripts/mock/audit-stack.sh starts for the UX lab and the
# landscape audit (no ~/.hermes, no credentials: the stack's home is a throwaway folder). A git checkout of the tag with
# its locked dependencies (`uv sync --locked`, as Hermes' own CI installs it; pip cannot resolve its pins). Needs uv.
#
#   scripts/ci/install-hermes.sh <dir>     # prints the bin directory holding `hermes`; put it first on PATH
#
# HERMES_AGENT_REF: the hermes-agent git tag (default below: the version the UX lab is run against).
set -eu

dir=${1:?usage: $0 <dir>}
ref=${HERMES_AGENT_REF:-v0.23.6}

git -c advice.detachedHead=false clone --quiet --depth 1 --branch "$ref" https://github.com/NousResearch/hermes-agent.git "$dir" >&2
(cd "$dir" && uv sync --quiet --locked --python 3.14 --extra all) >&2

# A checkout has no built web UI, and `hermes dashboard --skip-build` then builds it on its first start, which takes longer
# than audit-stack.sh waits for the dashboard. Build it here with the dashboard's own build step; its node tool cache goes to
# a home inside <dir>, never ~/.hermes.
HERMES_HOME="$dir/.ci-home" "$dir/.venv/bin/python" -c '
import sys
from hermes_cli.main import PROJECT_ROOT
from hermes_cli.main_web_build import _build_web_ui
sys.exit(0 if _build_web_ui(PROJECT_ROOT / "web", fatal=True) else 1)
' >&2
[ -f "$dir/hermes_cli/web_dist/index.html" ] || { echo "the web UI build left no hermes_cli/web_dist/index.html" >&2; exit 1; }

"$dir/.venv/bin/hermes" --version >&2
echo "$dir/.venv/bin"
