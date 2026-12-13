#!/bin/sh
# The UX lab: odd actions and edge cases against an isolated dashboard, with invariants checked automatically.
#
#   scripts/ux-lab.sh <simulator-udid-or-name> [options]
#
#     --only Suite[/testName][,…]   run only these (suites: UXSendTests, UXNavTests, UXLifecycleTests, UXServerTests,
#                                   UXSecondClientTests, UXContentTests, UXListTests, UXHeaderTests, UXGroupTests,
#                                   UXAttachmentTests, UXSearchTests, UXBotChatCacheTests, UXSubsetTests, UXVoiceTests); default all
#     --subset                      the small-phone subset (UXSubset: portrait and landscape checks of the layout-sensitive scenarios)
#     --run NAME                    run folder name (default: a timestamp); the same name from several devices fills one report
#     --keep-stack                  do not reset the isolated stack first (quick re-runs)
#     --no-build                    reuse the build of an earlier run
#     --appearance light|dark       (default light)
#
# One run, one device: the script boots the simulator if needed, resets and starts the isolated stack (dashboard + mock
# provider, `scripts/mock/audit-stack.sh`), starts the host bridge (`scripts/ux/ux_host.py`: server faults, the second client,
# video, os_log slices, crash reports), builds and runs the XCUITest target HermesUXLabTests, and writes
#
#     $UX_SCREENS/<run>/report.md                      pass / fail / error per scenario and device, with evidence links
#     $UX_SCREENS/<run>/<device>-<ios>/<suite>/<scenario>/{before,after}.png, tree.txt, app.log, video.mp4, result.json
#
# Environment: UX_ROOT (stack folder, default /tmp/hermes-ios/uxlab/stack), UX_DASH_PORT (18973), UX_MOCK_PORT (18974),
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

[ $# -ge 1 ] || usage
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
if [ "$state" != Booted ]; then
    xcrun simctl boot "$udid"
    booted_here=1
fi
xcrun simctl bootstatus "$udid" -b > /dev/null 2>&1

host_pid=""
cleanup() {
    [ -z "$host_pid" ] || kill "$host_pid" 2> /dev/null || true
    xcrun simctl ui "$udid" content_size large > /dev/null 2>&1 || true
    xcrun simctl ui "$udid" appearance light > /dev/null 2>&1 || true
    "$stack" stop > /dev/null 2>&1 || true
    if [ "$booted_here" = 1 ]; then xcrun simctl shutdown "$udid" > /dev/null 2>&1 || true; fi
}
trap cleanup EXIT INT TERM

xcrun simctl ui "$udid" appearance "$appearance"
xcrun simctl ui "$udid" content_size large
# The swipe-typing introduction would cover the keyboard the first time it shows.
xcrun simctl spawn "$udid" defaults write com.apple.keyboard.preferences DidShowContinuousPathIntroduction -bool true || true

# MARK: Servers

if [ "$reset" = 1 ]; then "$stack" reset; fi
"$stack" start
token=$("$stack" token)
server="http://127.0.0.1:$AUDIT_DASH_PORT"
# A hardware keyboard "connected" to the simulator hides the soft one: keyboard scenarios need it on screen.
xcrun simctl spawn "$udid" defaults write com.apple.keyboard.preferences AutomaticMinimizationEnabled -bool false || true
xcrun simctl spawn "$udid" defaults write com.apple.keyboard.preferences HardwareKeyboardLastSeen -bool false || true

# MARK: Host bridge

python3 "$root/scripts/ux/ux_host.py" serve --ctl "$ctl" --out "$out" --udid "$udid" --stack "$stack" --server "$server" \
    > "$out/host-$tag.log" 2>&1 &
host_pid=$!

# MARK: Build

cd "$root"
for attempt in 1 2 3 4 5; do xcodegen generate --quiet && break; [ "$attempt" = 5 ] && exit 1; sleep $((attempt * 3)); done
mkdir -p "$AUDIT_ROOT/logs"
if [ "$build" = 1 ]; then
    echo "==> building the UX lab tests"
    xcodebuild build-for-testing -project Hermes.xcodeproj -scheme HermesUXLabTests -destination "id=$udid" \
        -derivedDataPath "$derived" > "$AUDIT_ROOT/logs/build-$tag.log" 2>&1 || { echo "build failed: $AUDIT_ROOT/logs/build-$tag.log" >&2; exit 1; }
fi

# MARK: Run

selection=""
if [ "$subset" = 1 ] && [ -z "$only" ]; then only="UXSubsetTests"; fi
if [ -n "$only" ]; then
    for item in $(echo "$only" | tr ',' ' '); do selection="$selection -only-testing:HermesUXLabTests/$item"; done
fi
"$root/scripts/clean.sh" path "$AUDIT_ROOT/logs/run-$tag.xcresult" > /dev/null 2>&1 || true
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
    xcodebuild test-without-building -project Hermes.xcodeproj -scheme HermesUXLabTests -destination "id=$udid" \
    -derivedDataPath "$derived" -retry-tests-on-failure -test-iterations 2 $selection \
    -resultBundlePath "$AUDIT_ROOT/logs/run-$tag.xcresult" > "$AUDIT_ROOT/logs/run-$tag.log" 2>&1 || code=$?
echo "==> xcodebuild exit $code ($AUDIT_ROOT/logs/run-$tag.log)"

# MARK: Report

python3 "$root/scripts/ux/ux_host.py" report --out "$out"
fails=$(find "$out/$tag" -name result.json -exec grep -l '"status" *: *"\(FAIL\|ERROR\)"' {} + 2> /dev/null | wc -l | tr -d ' ')
echo "==> $fails scenario(s) failed or errored on $tag; report $out/report.md"
[ "$fails" = 0 ] || exit 1
exit 0
