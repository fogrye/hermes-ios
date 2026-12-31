#!/bin/sh
# Builds the test targets of a CI run once, for the jobs that run them without building (test-without-building).
#
#   scripts/ci/build-tests.sh <derived data> <log dir> <scheme>...   # e.g. Hermes HermesUXLabTests
#
# The schemes share the derived data, so the app and its packages are compiled once; each has its own log, <log dir>/<scheme>.log.
# arm64 only: a generic destination would compile the embedded watch app for x86_64 as well, which no job runs.
#
# COMPILATION_CACHE_DIR: a directory that keeps Xcode's compilation cache between runs (none: no cache).
set -eu

usage="usage: $0 <derived data> <log dir> <scheme>..."
root=$(cd "$(dirname "$0")/../.." && pwd)
derived=${1:?$usage}
logs=${2:?$usage}
shift 2
[ $# -gt 0 ] || { echo "$usage" >&2; exit 2; }

cd "$root"
xcodegen generate --quiet
mkdir -p "$logs"
for scheme in "$@"; do
    echo "==> building $scheme"
    status_file=$(mktemp)
    { code=0
        xcodebuild build-for-testing -project Hermes.xcodeproj -scheme "$scheme" -destination 'generic/platform=iOS Simulator' \
            -derivedDataPath "$derived" ARCHS=arm64 \
            ${COMPILATION_CACHE_DIR:+COMPILATION_CACHE_ENABLE_CACHING=YES "COMPILATION_CACHE_CAS_PATH=$COMPILATION_CACHE_DIR"} 2>&1 || code=$?
        echo "$code" > "$status_file"; } | tee "$logs/$scheme.log"
    status=$(cat "$status_file")
    rm -f "$status_file"
    [ "$status" -eq 0 ] || exit "$status"
done
