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
"$dir/.venv/bin/hermes" --version >&2
echo "$dir/.venv/bin"
