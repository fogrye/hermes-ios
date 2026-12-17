#!/bin/sh
# The performance baselines: cold launch, scrolling the chat list and a long transcript, memory and CPU of opening a chat,
# measured with XCTest metrics on the Release app against an isolated dashboard (the nightly's `perf` job). UI tests:
# Tests/HermesPerfTests (their own target and scheme, never part of `scripts/test.sh app` or `ui`).
#
#   scripts/perf.sh <simulator-udid-or-name> [options]
#
#     --only Test[,…]               run only these (testLaunchToFirstFrame, testLaunchToResponsive, testScrollChatList,
#                                   testScrollLongTranscript, testOpenShortChat, testOpenHugeChat); default all
#     --configuration Release|Debug the app's build configuration (default Release: what users run; Debug numbers say little)
#     --keep-stack                  do not reset the isolated stack first (reuses its seeded chats)
#     --no-build                    reuse the build of an earlier run
#
# Nothing fails on a number: a simulator's timings are noisy, so the tests only measure. The script writes, in $PERF_OUT,
#
#     Perf.xcresult        the result bundle (the measurements, and a screenshot and tree of any failed step)
#     metrics.json         every measurement of every test (what one night is compared with another by)
#     summary.md           launch, scroll duration, memory and CPU per test, then every metric
#
# `scripts/ci/perf-summary.py` reads them out of the bundle (`xcresulttool get test-results metrics`). PERF_PREVIOUS: the
# metrics.json of an earlier run; the summary then shows the change against it. The exit status is xcodebuild's (a test that
# could not run), or 1 when the bundle holds no measurement.
#
# The app is Release, so the Debug-only launch hook is not there: the first test signs in through the login screen with
# "Use a session token" (the stack's public URL does not resolve on this Mac, so the password sign-in would be dropped at
# the first request), and the simulator's keychain and the app are cleared first so that a stale account of another server
# cannot be found. Seeding (about 5 minutes, once per stack): 30 short chats, a chat of four long answers and a
# short chat on top of them, so the list has pages to scroll and the transcript thirty screens.
#
# Environment: PERF_ROOT (stack folder, default /tmp/hermes-ios/perf/stack), PERF_DASH_PORT (18975), PERF_MOCK_PORT (18976),
# PERF_OUT (/tmp/hermes-ios/perf/out), PERF_DERIVED (<repo>/.build/DD-Perf), PERF_PREVIOUS. Never run two on one simulator, nor
# one beside another xcodebuild run on it (AGENTS.md); two runs on two simulators need their own PERF_ROOT, ports and PERF_DERIVED.
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
export AUDIT_ROOT=${PERF_ROOT:-/tmp/hermes-ios/perf/stack}
export AUDIT_DASH_PORT=${PERF_DASH_PORT:-18975}
export AUDIT_MOCK_PORT=${PERF_MOCK_PORT:-18976}
export AUDIT_HOME=${AUDIT_HOME:-$AUDIT_ROOT/home}
export AUDIT_SCRATCH=${AUDIT_SCRATCH:-$AUDIT_ROOT/scratch}
out=${PERF_OUT:-/tmp/hermes-ios/perf/out}
derived=${PERF_DERIVED:-"$root/.build/DD-Perf"}
stack="$root/scripts/mock/audit-stack.sh"
bundle_id=xyz.kuvshynov.hermes

usage() {
    sed -n '2,/^set -eu/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//' >&2
    exit 2
}

[ $# -ge 1 ] || usage
target=$1
shift
only=""
reset=1
build=1
configuration=Release
while [ $# -gt 0 ]; do
    case "$1" in
    --only) only=${2:?--only needs a value}; shift 2 ;;
    --configuration) configuration=${2:?}; shift 2 ;;
    --keep-stack) reset=0; shift ;;
    --no-build) build=0; shift ;;
    *) usage ;;
    esac
done
case "$configuration" in Release | Debug) ;; *) usage ;; esac

# MARK: Simulator

udid=$(xcrun simctl list devices | awk -v t="$target" '
    function id(s,    n, f, i) { n = split(s, f, /[ ()]+/); for (i = 1; i <= n; i++) if (length(f[i]) == 36 && f[i] ~ /^[0-9A-F-]+$/) return f[i] }
    index($0, "(" t ")") || index($0, "    " t " (") == 1 { print id($0); exit }')
[ -n "$udid" ] || { echo "no simulator matches '$target'" >&2; exit 1; }
info=$(xcrun simctl list devices | awk -v u="$udid" '/^-- / { ios = $3 } index($0, u) { sub(/^ +/, ""); sub(/ \(.*/, ""); print $0 "|" ios; exit }')
device=$(printf '%s' "${info%|*}")
ios=${info#*|}
echo "==> perf $device (iOS $ios, $configuration) on $udid, output $out"

state=$(xcrun simctl list devices | awk -v u="$udid" 'index($0, u) { print ($0 ~ /Booted/) ? "Booted" : "Shutdown" }')
booted_here=0
if [ "$state" != Booted ]; then
    xcrun simctl boot "$udid"
    booted_here=1
fi
xcrun simctl bootstatus "$udid" -b > /dev/null 2>&1

cleanup() {
    xcrun simctl ui "$udid" content_size large > /dev/null 2>&1 || true
    "$stack" stop > /dev/null 2>&1 || true
    if [ "$booted_here" = 1 ]; then xcrun simctl shutdown "$udid" > /dev/null 2>&1 || true; fi
}
trap cleanup EXIT INT TERM

# The same look every night: a different appearance or text size would change what is drawn.
xcrun simctl ui "$udid" appearance light
xcrun simctl ui "$udid" content_size large
# The swipe-typing introduction would cover the keyboard the first time it shows; a "hardware keyboard" hides the soft one.
xcrun simctl spawn "$udid" defaults write com.apple.keyboard.preferences DidShowContinuousPathIntroduction -bool true || true
xcrun simctl spawn "$udid" defaults write com.apple.keyboard.preferences AutomaticMinimizationEnabled -bool false || true
xcrun simctl spawn "$udid" defaults write com.apple.keyboard.preferences HardwareKeyboardLastSeen -bool false || true

# MARK: Servers and data

mkdir -p "$out" "$AUDIT_ROOT/logs"
if [ "$reset" = 1 ]; then "$stack" reset; fi
"$stack" start
token=$("$stack" token)
server="http://127.0.0.1:$AUDIT_DASH_PORT"

client() { python3 "$root/scripts/ux/ux_client.py" --server "$server" --token "$token" "$@"; }
json_field() { python3 -c 'import json, sys; print(json.load(sys.stdin)[sys.argv[1]])' "$1"; }

# Tries each step of a chat three times: the first turn after the dashboard started can be slow to answer.
retry() {
    for attempt in 1 2 3; do
        "$@" && return 0
        [ "$attempt" = 3 ] || sleep 3
    done
    echo "failed three times: $*" >&2
    return 1
}

# A chat titled $1 with one turn per remaining argument (each waits for its reply to end). The prompts carry no keyword of
# the mock provider (scripts/mock/mock_provider.py) except the ones that choose the reply: "huge" is the long answer.
seed_chat() {
    title=$1
    shift
    id=$(retry client create --title "$title" | json_field stored_id)
    for prompt in "$@"; do retry client send "$id" "$prompt" --wait > /dev/null; done
    # The first reply may have named the chat after itself.
    retry client rename "$id" "$title" > /dev/null
}

if [ ! -e "$AUDIT_ROOT/.seeded-perf" ]; then
    echo "==> seeding chats"
    n=1
    while [ "$n" -le 30 ]; do
        seed_chat "Perf filler $(printf '%02d' "$n")" "hello number $n"
        n=$((n + 1))
    done
    seed_chat "Perf huge transcript" "huge answer please" "huge answer part two please" "huge answer part three please" \
        "huge answer part four please"
    seed_chat "Perf short hello" "short hello please"
    touch "$AUDIT_ROOT/.seeded-perf"
fi
seeded=$(client sessions | python3 -c 'import json, sys; print(len(json.load(sys.stdin)))')
[ "$seeded" -ge 32 ] || { echo "only $seeded chats are on the dashboard: seeding failed" >&2; exit 1; }

# MARK: Build

cd "$root"
for attempt in 1 2 3 4 5; do xcodegen generate --quiet && break; [ "$attempt" = 5 ] && exit 1; sleep $((attempt * 3)); done
if [ "$build" = 1 ]; then
    echo "==> building the perf tests ($configuration)"
    xcodebuild build-for-testing -project Hermes.xcodeproj -scheme HermesPerfTests -configuration "$configuration" \
        -destination "id=$udid" -derivedDataPath "$derived" > "$AUDIT_ROOT/logs/build.log" 2>&1 \
        || { echo "build failed: $AUDIT_ROOT/logs/build.log" >&2; tail -n 30 "$AUDIT_ROOT/logs/build.log" >&2; exit 1; }
fi

# MARK: Run

selection=""
if [ -n "$only" ]; then
    for item in $(echo "$only" | tr ',' ' '); do selection="$selection -only-testing:HermesPerfTests/PerfTests/$item"; done
fi
result="$out/Perf.xcresult"
"$root/scripts/clean.sh" path "$result" > /dev/null 2>&1 || true
rm -f "$out/metrics.json" "$out/summary.md"
# A clean slate: no app, and no account in the simulator's keychain (the first test signs in through the login screen).
xcrun simctl uninstall "$udid" "$bundle_id" > /dev/null 2>&1 || true
xcrun simctl keychain "$udid" reset > /dev/null 2>&1 || true
code=0
# shellcheck disable=SC2086
TEST_RUNNER_HERMES_AUDIT_SERVER="$server" \
TEST_RUNNER_HERMES_AUDIT_TAG="perf" \
TEST_RUNNER_HERMES_AUDIT_SCREENS="$out/screens" \
TEST_RUNNER_HERMES_AUDIT_TOKEN="$token" \
    xcodebuild test-without-building -project Hermes.xcodeproj -scheme HermesPerfTests -destination "id=$udid" \
    -derivedDataPath "$derived" -retry-tests-on-failure -test-iterations 2 $selection \
    -resultBundlePath "$result" > "$AUDIT_ROOT/logs/run.log" 2>&1 || code=$?
echo "==> xcodebuild exit $code ($AUDIT_ROOT/logs/run.log)"
cp "$AUDIT_ROOT/logs/run.log" "$AUDIT_ROOT/logs/build.log" "$out/" 2> /dev/null || true

# MARK: Summary

set -- --meta "device=$device" --meta "ios=$ios" --meta "configuration=$configuration" \
    --meta "commit=${GITHUB_SHA:-$(git rev-parse HEAD)}"
if [ -n "${PERF_PREVIOUS:-}" ] && [ -s "$PERF_PREVIOUS" ]; then set -- "$@" --previous "$PERF_PREVIOUS"; fi
summary=0
python3 "$root/scripts/ci/perf-summary.py" "$result" --out "$out" "$@" || summary=$?
if [ -s "$out/summary.md" ]; then cat "$out/summary.md"; fi
[ "$code" = 0 ] || exit "$code"
exit "$summary"
