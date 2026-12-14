#!/bin/sh
# Fails when an xcodebuild log holds a warning about this repository's own files (AGENTS.md: zero build warnings) and
# annotates each one on the workflow run. Remote packages (under .build) are left out.
#
#   scripts/ci/warnings.sh <xcodebuild log>
set -eu

root=$(cd "$(dirname "$0")/../.." && pwd)
log=${1:?usage: $0 <xcodebuild log>}

found=$(awk -v root="$root/" 'index($0, root) == 1 && index($0, root ".build/") != 1 && / warning: / { print }' "$log" | sort -u)
if [ -z "$found" ]; then
    echo "no build warnings"
    exit 0
fi
printf '%s\n' "$found" | while IFS= read -r line; do
    echo "::warning title=Build warning::${line#"$root"/}"
done
echo "$(printf '%s\n' "$found" | wc -l | tr -d ' ') build warning(s) in this repository's files" >&2
exit 1
