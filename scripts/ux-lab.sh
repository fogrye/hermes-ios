#!/bin/sh
# The UX lab: odd actions and edge cases against an isolated dashboard, with invariants checked automatically.
#
#   scripts/ux-lab.sh <simulator-udid-or-name> [options]
#
#     --only Suite[/testName][,…]   run only these (scripts/ux/ux_plan.py list prints them); default all
#     --subset                      the small-phone subset (UXSubset: portrait and landscape checks of the layout-sensitive scenarios)
#     --run NAME                    run folder name (default: a timestamp); the same name from several devices fills one report
#     --keep-stack                  do not reset the isolated stack first (quick re-runs)
#     --no-build                    reuse the build of an earlier run (or one made elsewhere and unpacked into UX_DERIVED)
#     --build-only                  build the tests for any simulator and stop (no simulator, no servers)
#     --appearance light|dark       (default light)
#
# One run, one device: the script boots the simulator if needed, resets and starts the isolated stack (dashboard + mock
# provider, `scripts/mock/audit-stack.sh`), starts the host bridge (`scripts/ux/ux_host.py`: server faults, the second client,
# video, os_log slices, crash reports), builds and runs the XCUITest target HermesUXLabTests, and writes
#
#     $UX_SCREENS/<run>/report.md                      one verdict per scenario and device, with evidence links
#     $UX_SCREENS/<run>/<device>-<ios>/<suite>/<scenario>/{before,after}.png, tree.txt, app.log, video.mp4, result.json
#
# A scenario that does not pass gets one more attempt, in a run of its own, and the report shows both: `<scenario>.attempt-1` keeps
# the first one's evidence, a broken invariant (FAIL) stays red whatever the second attempt says, and a scenario the harness could
# not drive (ERROR) is red when it fails twice and FLAKY when the second attempt passes. (xcodebuild's -retry-tests-on-failure did
# neither: a failing scenario ends the runner process, and xcodebuild then goes on with the next test without repeating it.)
#
# Environment: UX_ROOT (stack folder, default /tmp/hermes-ios/uxlab/stack), UX_DASH_PORT (18973), UX_MOCK_PORT (18974),
# UX_SEED (a file that keeps the seeded home between runs; default none),
# UX_SCREENS (/tmp/hermes-ios/screens/uxlab), UX_DERIVED (<repo>/.build/DD-UXLab). Never run two labs on one simulator, nor one
# beside another xcodebuild run on it (AGENTS.md); two labs on two simulators need their own UX_ROOT, ports and UX_DERIVED.
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
export AUDIT_ROOT=${UX_ROOT:-/tmp/hermes-ios/uxlab/stack}
export AUDIT_DASH_PORT=${UX_DASH_PORT:-18973}
export AUDIT_MOCK_PORT=${UX_MOCK_PORT:-18974}
export AUDIT_HOME=${AUDIT_HOME:-$AUDIT_ROOT/home}
export AUDIT_SCRATCH=${AUDIT_SCRATCH:-$AUDIT_ROOT/scratch}
screens=${UX_SCREENS:-/tmp/hermes-ios/screens/uxlab}
derived=${UX_DERIVED:-"$root/.build/DD-UXLab"}
stack="$root/scripts/mock/audit-stack.sh"

usage() {
    sed -n '2,/^set -eu/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//' >&2
    exit 2
}

build_tests() {
    cd "$root"
    for attempt in 1 2 3 4 5; do xcodegen generate --quiet && break; [ "$attempt" = 5 ] && exit 1; sleep $((attempt * 3)); done
    mkdir -p "$AUDIT_ROOT/logs"
    echo "==> building the UX lab tests"
    xcodebuild build-for-testing -project Hermes.xcodeproj -scheme HermesUXLabTests -derivedDataPath "$derived" "$@" \
        > "$AUDIT_ROOT/logs/build.log" 2>&1 || { echo "build failed: $AUDIT_ROOT/logs/build.log" >&2; exit 1; }
}

[ $# -ge 1 ] || usage
if [ "$1" = --build-only ]; then
    build_tests -destination "generic/platform=iOS Simulator" ARCHS=arm64
    exit 0
fi
target=$1
shift
only=""
reset=1
build=1
appearance=light
run=$(date +%Y%m%d-%H%M%S)
subset=0
while [ $# -gt 0 ]; do
    case "$1" in
    --only) only=${2:?--only needs a value}; shift 2 ;;
    --subset) subset=1; shift ;;
    --run) run=${2:?--run needs a name}; shift 2 ;;
    --keep-stack) reset=0; shift ;;
    --no-build) build=0; shift ;;
    --appearance) appearance=${2:?}; shift 2 ;;
    *) usage ;;
    esac
done
if [ "$subset" = 1 ] && [ -z "$only" ]; then only="UXSubsetTests"; fi
# A name that is no scenario ends the run here, before minutes of simulator, build and servers.
python3 "$root/scripts/ux/ux_plan.py" list --only "$only" > /dev/null

# MARK: Simulator

udid=$(xcrun simctl list devices | awk -v t="$target" '
    function id(s,    n, f, i) { n = split(s, f, /[ ()]+/); for (i = 1; i <= n; i++) if (length(f[i]) == 36 && f[i] ~ /^[0-9A-F-]+$/) return f[i] }
    index($0, "(" t ")") || index($0, "    " t " (") == 1 { print id($0); exit }')
[ -n "$udid" ] || { echo "no simulator matches '$target'" >&2; exit 1; }
info=$(xcrun simctl list devices | awk -v u="$udid" '/^-- / { ios = $3 } index($0, u) { sub(/^ +/, ""); sub(/ \(.*/, ""); print $0 "|" ios; exit }')
device=$(printf '%s' "${info%|*}" | tr -d ' ')
ios=${info#*|}
tag="$device-$ios"
out="$screens/$run"
ctl="$out/ctl-$tag"
mkdir -p "$out" "$AUDIT_ROOT" "$ctl"
echo "==> UX lab $tag on $udid, run $run, output $out"

state=$(xcrun simctl list devices | awk -v u="$udid" 'index($0, u) { print ($0 ~ /Booted/) ? "Booted" : "Shutdown" }')
booted_here=0
boot_pid=""
# Minutes on a CI runner: beside the servers' start, which does not need the phone. Not beside a build or the seeding of a new
# home, which are as busy: on three cores the seeding took 970 s beside a boot, and about 420 s without.
boot_phone() {
    [ "$state" != Booted ] || return 0
    (xcrun simctl boot "$udid" && xcrun simctl bootstatus "$udid" -b) > /dev/null 2>&1 &
    boot_pid=$!
    booted_here=1
    state=Booted
}
clock=$(date +%s)
stamp() { echo "==> $1 ($(($(date +%s) - clock)) s)"; }

host_pid=""
cleanup() {
    [ -z "$boot_pid" ] || kill "$boot_pid" 2> /dev/null || true
    [ -z "$host_pid" ] || kill "$host_pid" 2> /dev/null || true
    xcrun simctl ui "$udid" content_size large > /dev/null 2>&1 || true
    xcrun simctl ui "$udid" appearance light > /dev/null 2>&1 || true
    "$stack" stop > /dev/null 2>&1 || true
    if [ "$booted_here" = 1 ]; then xcrun simctl shutdown "$udid" > /dev/null 2>&1 || true; fi
}
trap cleanup EXIT INT TERM

# MARK: Build

# Before the servers: a compile error does not wait for them.
if [ "$build" = 1 ]; then build_tests -destination "id=$udid"; fi
# The newest test run description of the build: the tests need neither the project nor its sources.
# shellcheck disable=SC2012
testrun=$(ls -t "$derived"/Build/Products/HermesUXLabTests_*.xctestrun 2> /dev/null | sed -n 1p)
[ -n "$testrun" ] || { echo "no build of the UX lab tests in $derived (run without --no-build)" >&2; exit 1; }

# MARK: Servers

if [ "$reset" = 1 ]; then
    "$stack" reset
    # UX_SEED: a seeded home kept as a file (CI caches it): unpacked when it is there, made for the next run when it is not.
    if [ -n "${UX_SEED:-}" ]; then
        if [ -s "$UX_SEED" ] && "$stack" seed-load "$UX_SEED"; then
            stamp "saved home loaded"
        else
            "$stack" reset
            "$stack" seed-save "$UX_SEED"
            stamp "home seeded"
        fi
    fi
fi
boot_phone
"$stack" start
stamp "servers up"
token=$("$stack" token)
server="http://127.0.0.1:$AUDIT_DASH_PORT"

# MARK: The phone

if [ -n "$boot_pid" ]; then
    wait "$boot_pid" || { echo "the simulator did not boot" >&2; exit 1; }
    boot_pid=""
fi
xcrun simctl bootstatus "$udid" -b > /dev/null 2>&1
stamp "simulator ready"
xcrun simctl ui "$udid" appearance "$appearance"
xcrun simctl ui "$udid" content_size large
# The swipe-typing introduction would cover the keyboard the first time it shows.
xcrun simctl spawn "$udid" defaults write com.apple.keyboard.preferences DidShowContinuousPathIntroduction -bool true || true
# A hardware keyboard "connected" to the simulator hides the soft one: keyboard scenarios need it on screen.
xcrun simctl spawn "$udid" defaults write com.apple.keyboard.preferences AutomaticMinimizationEnabled -bool false || true
xcrun simctl spawn "$udid" defaults write com.apple.keyboard.preferences HardwareKeyboardLastSeen -bool false || true

# MARK: Host bridge

python3 "$root/scripts/ux/ux_host.py" serve --ctl "$ctl" --out "$out" --udid "$udid" --stack "$stack" --server "$server" \
    > "$out/host-$tag.log" 2>&1 &
host_pid=$!

# MARK: Run

# Runs the scenarios named in the file $1; $2 names the result bundle and the log. A scenario that hangs is ended after 15 minutes
# (the slowest one takes 13 on a CI runner).
run_scenarios() {
    selection=$(sed 's|^|-only-testing:HermesUXLabTests/|' "$1")
    "$root/scripts/clean.sh" path "$AUDIT_ROOT/logs/$2.xcresult" > /dev/null 2>&1 || true
    code=0
    # shellcheck disable=SC2086
    TEST_RUNNER_HERMES_AUDIT_SERVER="$server" \
    TEST_RUNNER_HERMES_AUDIT_TOKEN="$token" \
    TEST_RUNNER_HERMES_AUDIT_TAG="$tag" \
    TEST_RUNNER_HERMES_AUDIT_SCREENS="$out/$tag/_audit" \
    TEST_RUNNER_UX_OUT="$out" \
    TEST_RUNNER_UX_CTL="$ctl" \
    TEST_RUNNER_UX_TAG="$tag" \
    TEST_RUNNER_UX_UDID="$udid" \
        xcodebuild test-without-building -xctestrun "$testrun" -destination "id=$udid" $selection \
        -test-timeouts-enabled YES -default-test-execution-time-allowance 900 -maximum-test-execution-time-allowance 900 \
        -resultBundlePath "$AUDIT_ROOT/logs/$2.xcresult" > "$AUDIT_ROOT/logs/$2.log" 2>&1 || code=$?
    echo "==> $(wc -l < "$1" | tr -d ' ') scenario(s), xcodebuild exit $code ($AUDIT_ROOT/logs/$2.log)"
}

mkdir -p "$out/$tag" "$AUDIT_ROOT/logs"
# What was asked for, next to the results: the report calls a scenario that left none MISSING. Shards of one run share the folder.
expected="$out/$tag/expected-$(printf '%s' "$only" | cksum | cut -d' ' -f1).txt"
python3 "$root/scripts/ux/ux_plan.py" list --only "$only" > "$expected"
run_scenarios "$expected" "run-$tag"
python3 "$root/scripts/ux/ux_host.py" again --out "$out" --tag "$tag" > "$AUDIT_ROOT/again.txt"
if [ -s "$AUDIT_ROOT/again.txt" ]; then
    echo "==> once more: $(tr '\n' ' ' < "$AUDIT_ROOT/again.txt")"
    "$stack" start  # the scenario that failed may have left the servers down
    run_scenarios "$AUDIT_ROOT/again.txt" "run-$tag-again"
fi

# MARK: Report

echo "==> report $out/report.md"
python3 "$root/scripts/ux/ux_host.py" report --out "$out"
