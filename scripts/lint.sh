#!/bin/sh
# SwiftLint over the app, tests and every package (config: .swiftlint.yml). Fails on any violation.
#
#   scripts/lint.sh            # lint
#   scripts/lint.sh --fix      # apply SwiftLint's automatic corrections, then lint
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

if [ "${1:-}" = "--fix" ]; then
    swiftlint --fix --quiet --config .swiftlint.yml
fi
swiftlint lint --strict --quiet --config .swiftlint.yml
