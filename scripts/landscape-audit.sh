#!/bin/sh
# The landscape screenshot audit: every screen of the app in portrait and landscape (left), against an isolated dashboard
# with a no-credentials mock provider and deterministic seed data. UI tests: Tests/HermesAuditUITests (their own target and
# scheme, never part of `scripts/test.sh app` or `ui`).
#
#   scripts/landscape-audit.sh <simulator-udid-or-name> <light|dark|both> [options]
#   scripts/landscape-audit.sh --build-only     build the tests for any simulator and stop (no simulator, no servers)
#
# `both` takes every shot in light and in dark in one pass (the appearance is switched around each shot).
#
#     --only Class[/testName][,…]   run only these (classes: ListsAuditTests, ChatAuditTests, ArtifactsAuditTests,
#                                   SettingsAuditTests, WorkspaceAuditTests, OfflineAuditTests; the offline class is preceded
#                                   by OfflinePrimeTests, which opens the chats it needs while the dashboard is up); implies no
#                                   contact sheet unless --sheet
#     --no-build                    reuse the build of an earlier run (or one made elsewhere and unpacked into AUDIT_DERIVED)
#     --skip-offline                leave out the offline set (the dashboard stays up)
#     --sheet                       build the contact sheet even with --only
#     --keep-home                   do not reset the stack: reuse the home seeded by an earlier run (quick re-runs of a few tests)
#
# Output (AUDIT_SCREENS, default /tmp/hermes-ios/screens):
#     audit-<device>-<ios>-<appearance>-<screen>-<portrait|landscape>.png   (landscape shots are turned upright with sips)
#     audit-<device>-<ios>-<appearance>-contact-<n>.png                     (portrait | landscape pairs, 10 screens a page)
#     audit-<device>-<ios>-<appearance>-defects.txt                         (findings about the app, if any)
#
# The appearance is set with `simctl ui appearance` before the app launches (every test launches the app anew). The offline
# set stops the dashboard (only the one this script started) and opens the app signed in from its caches.
#
# Every run starts with a smoke check (SmokeAuditTests: signed in, the seeded chats listed, one opens with its history from
# the server) and stops there when it fails; it also stops when the first 5 tests of the run all fail. A test that did not
# pass (failed, crashed or never started) is run again, up to three rounds; one that passed only on a later round is named as
# FLAKY, with a GitHub warning. A layout fault a test measured (`layoutFault`, written to `…-faults.txt`) is not retried and
# stays red.
#
# Environment: AUDIT_ROOT (/tmp/hermes-ios/audit: pids, token, logs, seed markers), AUDIT_HOME (the isolated HERMES_HOME;
# $AUDIT_ROOT/home), AUDIT_SCRATCH (fixtures, the mock's folder; $AUDIT_ROOT/scratch), AUDIT_SCREENS, AUDIT_DERIVED
# (<repo>/.build/DD-Audit), AUDIT_DASH_PORT (18971), AUDIT_MOCK_PORT (18972), AUDIT_DEVICE (label for the file names; default
# the simulator's name). Two audits run at once when each has its own AUDIT_ROOT (or AUDIT_HOME + AUDIT_SCRATCH), ports,
# DerivedData and simulator. Every run starts with the stack reset: a fresh home is seeded (about 6 minutes on a CI runner).
# AUDIT_SEED (a file; default none) keeps the seeded home, its chats and scratch folder between runs: loaded when it was made
# today by these scripts and this Hermes (chats of another day would be listed under another heading), else made again. What
# runs by the clock (the daily summary's run, the one-shot that has run) is never kept.
# The simulator is booted if needed and shut down again only if this script booted it. Never run two
# audits on one simulator, and never one beside another xcodebuild run on it (AGENTS.md).
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
export AUDIT_ROOT=${AUDIT_ROOT:-/tmp/hermes-ios/audit}
export AUDIT_DASH_PORT=${AUDIT_DASH_PORT:-18971}
export AUDIT_MOCK_PORT=${AUDIT_MOCK_PORT:-18972}
export AUDIT_HOME=${AUDIT_HOME:-$AUDIT_ROOT/home}
export AUDIT_SCRATCH=${AUDIT_SCRATCH:-$AUDIT_ROOT/scratch}
screens=${AUDIT_SCREENS:-/tmp/hermes-ios/screens}
started=$(date +%s)
stamp() { echo "==> $1 ($(($(date +%s) - started)) s)"; }
derived=${AUDIT_DERIVED:-"$root/.build/DD-Audit"}
stack="$root/scripts/mock/audit-stack.sh"

usage() {
    sed -n '2,/^set -eu/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//' >&2
    exit 2
}

# $@: the destination. Two audits of one checkout generate the project at the same time: the loser of the race tries again.
build_tests() {
    cd "$root"
    for attempt in 1 2 3 4 5; do xcodegen generate --quiet && break; [ "$attempt" = 5 ] && exit 1; sleep $((attempt * 3)); done
    mkdir -p "$AUDIT_ROOT/logs"
    echo "==> building the UI tests"
    xcodebuild build-for-testing -project Hermes.xcodeproj -scheme HermesAuditUITests -derivedDataPath "$derived" "$@" \
        > "$AUDIT_ROOT/logs/build.log" 2>&1 || { echo "build failed: $AUDIT_ROOT/logs/build.log" >&2; exit 1; }
}

if [ "${1:-}" = --build-only ]; then
    build_tests -destination "generic/platform=iOS Simulator" ARCHS=arm64
    exit 0
fi
[ $# -ge 2 ] || usage
target=$1
appearance=$2
shift 2
case "$appearance" in light | dark | both) ;; *) usage ;; esac
only=""
offline=1
sheet=1
reset=1
build=1
while [ $# -gt 0 ]; do
    case "$1" in
    --only) only=${2:?--only needs a value}; sheet=0; shift 2 ;;
    --skip-offline) offline=0; shift ;;
    --sheet) sheet=1; shift ;;
    --keep-home) reset=0; shift ;;
    --no-build) build=0; shift ;;
    *) usage ;;
    esac
done

# MARK: Simulator

udid=$(xcrun simctl list devices | awk -v t="$target" '
    function id(s,    n, f, i) { n = split(s, f, /[ ()]+/); for (i = 1; i <= n; i++) if (length(f[i]) == 36 && f[i] ~ /^[0-9A-F-]+$/) return f[i] }
    index($0, "(" t ")") || index($0, "    " t " (") == 1 { print id($0); exit }')
[ -n "$udid" ] || { echo "no simulator matches '$target'" >&2; exit 1; }
info=$(xcrun simctl list devices | awk -v u="$udid" '/^-- / { ios = $3 } index($0, u) { sub(/^ +/, ""); sub(/ \(.*/, ""); print $0 "|" ios; exit }')
device=${AUDIT_DEVICE:-$(printf '%s' "${info%|*}" | tr -d ' ')}
ios=${info#*|}
# The names of the files carry the appearance: with `both` the tests add it to each shot.
if [ "$appearance" = both ]; then tag="$device-$ios"; else tag="$device-$ios-$appearance"; fi
echo "==> audit $tag on $udid"

state=$(xcrun simctl list devices | awk -v u="$udid" 'index($0, u) { print ($0 ~ /Booted/) ? "Booted" : "Shutdown" }')
booted_here=0
boot_pid=""

watcher_pid=""
test_pid=""
cleanup() {
    [ -z "$test_pid" ] || kill "$test_pid" 2> /dev/null || true
    [ -z "$watcher_pid" ] || kill "$watcher_pid" 2> /dev/null || true
    [ -z "$boot_pid" ] || kill "$boot_pid" 2> /dev/null || true
    "$stack" stop > /dev/null 2>&1 || true
    if [ "$booted_here" = 1 ]; then xcrun simctl shutdown "$udid" > /dev/null 2>&1 || true; fi
}
trap cleanup EXIT
# A signal ends the script (and so runs `cleanup` once): without the exit the next round would start against stopped servers.
trap 'exit 130' INT
trap 'exit 143' TERM

# MARK: Servers and data

mkdir -p "$screens" "$AUDIT_ROOT/logs"

# MARK: Build

# Before the servers: a compile error does not wait for them.
if [ "$build" = 1 ]; then build_tests -destination "id=$udid"; fi
# The newest test run description of the build: the tests need neither the project nor its build settings.
# shellcheck disable=SC2012
testrun=$(ls -t "$derived"/Build/Products/HermesAuditUITests_*.xctestrun 2> /dev/null | sed -n 1p)
[ -n "$testrun" ] || { echo "no build of the audit tests in $derived (run without --no-build)" >&2; exit 1; }
stamp "tests built"

# The saved home to keep after seeding: none when it was loaded, or when this run does not start from a reset stack.
save=""
if [ "$reset" = 1 ]; then
    "$stack" reset
    if [ -n "${AUDIT_SEED:-}" ]; then
        save=$AUDIT_SEED
        version=$(HERMES_HOME="$AUDIT_ROOT/version-home" hermes --version | sed -n 1p)
        key="$(date +%F) $(cat "$root"/scripts/landscape-audit.sh "$root"/scripts/mock/*.sh "$root"/scripts/mock/*.py | cksum) $version"
        if [ -s "$AUDIT_SEED" ]; then
            if "$stack" seed-load "$AUDIT_SEED" "$key"; then
                save=""
                stamp "home restored"
            else
                echo "::warning title=Landscape audit::the saved home could not be used (see above): seeding a fresh one"
                "$stack" reset
            fi
        fi
    fi
fi
"$stack" seed
"$stack" mock-start
# `hermes chat` below may start a gateway that then serves the tests: with the stack's stand-in for sudo too.
PATH="$AUDIT_ROOT/bin:$PATH"
export PATH
export HERMES_HOME="$AUDIT_HOME"
scratch=$AUDIT_SCRATCH
# The classes named by --only, or the ones a full run takes: seeding is skipped for the ones that are not run.
wants() {
    [ -n "$only" ] && case ",$only" in *",$1"*) return 0 ;; esac
    return 1
}
if [ ! -e "$AUDIT_ROOT/.seeded-chats" ]; then
    echo "==> seeding chats and files"
    # Each chat gets a title (an untitled one is listed by its reply, which no test can look for). Oldest first: the list
    # shows the newest on top. "never opened" is for the offline screens and no test opens it online.
    seed_failed=0
    seed_chat() {
        # After a failure (the three tries are made) the rest would fail the same way; the run stops after the seeding.
        [ "$seed_failed" = 0 ] || return 0
        output=""
        for _ in 1 2 3; do
            # The session id is printed on stderr.
            if output=$(hermes chat -Q -q "$2" --yolo 2>&1); then break; fi
            error=$output
            output=""
            sleep 3
        done
        if [ -z "$output" ]; then
            # All of it: the tail of a gateway's start-up report is no use without its head.
            echo "seed '$2' failed: $error" >&2
            seed_failed=$((seed_failed + 1))
            # One failure to start the model connection is every failure; do not spend minutes on each of the other chats.
            if [ "$seed_failed" = 1 ]; then
                for log in "$AUDIT_HOME"/logs/*.log; do
                    [ -s "$log" ] || continue
                    echo "--- $log (last 60 lines)" >&2
                    tail -n 60 "$log" >&2
                done
                echo "--- processes holding the home" >&2
                pgrep -fl 'hermes_cli.main|gateway' >&2 || true
            fi
            return 0
        fi
        id=$(printf '%s\n' "$output" | sed -n 's/^session_id: //p')
        if [ -z "$id" ] || ! hermes sessions rename "$id" "$1" > /dev/null 2>&1; then
            echo "title '$1' failed" >&2
            seed_failed=$((seed_failed + 1))
        fi
        if [ "${3:-}" = pin ]; then hermes sessions pin "$id" > /dev/null 2>&1 || echo "pin '$1' failed" >&2; fi
    }
    seed_chat "Audit never opened" "never opened please"
    seed_chat "Audit short hello" "short hello" pin
    seed_chat "Audit link" "link please"
    seed_chat "Audit preview card" "page please"
    seed_chat "Audit diff" "diff please"
    seed_chat "Audit patch" "patch please"
    seed_chat "Audit code file" "code please"
    seed_chat "Audit pdf" "pdf please"
    seed_chat "Audit gif" "gif please"
    seed_chat "Audit image" "image please"
    seed_chat "Audit csv table" "csv please"
    # The list first: a test opens "Audit contact" by a title the list chat's contains too, and takes the upper row.
    seed_chat "Audit contact list" "vcards please"
    seed_chat "Audit contact" "vcard please"
    seed_chat "Audit tool call" "tool please"
    seed_chat "Audit huge answer" "huge answer please"
    seed_chat "Audit long answer" "long answer please"
    mkdir -p "$scratch/project/src"
    printf '# Audit project\n\nA small project for the screenshot audit.\n' > "$scratch/project/README.md"
    printf 'def main():\n    print("hello")\n' > "$scratch/project/src/main.py"
    printf 'notes about the project\n' > "$scratch/project/notes.txt"
    cp "$scratch/data.csv" "$scratch/project/data.csv"
    cp "$scratch/pic.png" "$scratch/project/pic.png"
    # A git repository (New Worktree shows only for one), by its physical path: a chat records that, and /tmp is a link.
    project=$(cd "$scratch/project" && pwd -P)
    git -C "$project" init -q -b main
    git -C "$project" add -A
    git -C "$project" -c user.name=Audit -c user.email=audit@example.invalid -c commit.gpgsign=false commit -q -m "Audit project"
    hermes project create "Audit project" "$project" --description "A small project for the screenshot audit" \
        --use > /dev/null 2>&1 || { echo "seed project failed" >&2; seed_failed=$((seed_failed + 1)); }
    # A chat of the project, for its chip in the chat list. The project tree leaves `oneshot` chats (what -q makes) out.
    (cd "$project" && hermes chat -Q -q "short hello" --yolo --source cli > /dev/null 2>&1) \
        || { echo "seed project chat failed" >&2; seed_failed=$((seed_failed + 1)); }
    # The note testMemoryConflict edits, and changes on disk while the editor is open.
    mkdir -p "$AUDIT_HOME/memories"
    printf '%s\n§\n%s\n' "The Hermes iOS app lives in ~/Projects/hermes-ios. Run scripts/test.sh before every commit." \
        "Prefers short answers." > "$AUDIT_HOME/memories/MEMORY.md"
    # Every screen the audit looks at is a screenshot of these chats: with some missing the run would spend hours on an empty
    # home and report each screen as a defect.
    if [ "$seed_failed" != 0 ]; then
        echo "==> $seed_failed pieces of the seed data could not be made: stopping before the tests (the logs are above)" >&2
        exit 1
    fi
    touch "$AUDIT_ROOT/.seeded-chats"
fi
# Before the dashboard: it must not see the schedule that runs by the clock.
if [ -n "$save" ]; then
    "$stack" seed-save "$save" "$key"
    stamp "home saved"
fi
"$stack" start
curl -sf -o /dev/null -m 30 "http://127.0.0.1:$AUDIT_DASH_PORT/api/status" \
    || { echo "==> SMOKE CHECK FAILED: the dashboard does not answer on port $AUDIT_DASH_PORT; nothing was run" >&2; exit 1; }
stamp "servers up"
# A schedule runs only while a gateway does. The one `hermes chat` started is gone when the home was saved or restored. Asked up
# to three times: a slow start answers "starting" at its deadline, and asking again waits for the same gateway.
if [ ! -e "$AUDIT_ROOT/.seeded-run" ]; then
    ensured=""
    for _ in 1 2 3; do
        if ensured=$(hermes gateway ensure 2>&1); then ensured=ready; break; fi
    done
    [ "$ensured" = ready ] || { echo "==> no gateway to run the schedules: stopping before the tests: $ensured" >&2; exit 1; }
    stamp "gateway up"
fi
if [ ! -e "$AUDIT_ROOT/.seeded-run" ]; then
    # A one-shot that has run: it completes only when its time passes and the scheduler ticks.
    hermes cron create --name "Renew homelab.dev domain" --deliver local "$(date -v+15S +%Y-%m-%dT%H:%M:%S)" \
        "Renew the domain" > /dev/null 2>&1 || echo "seed one-shot failed" >&2
    completed=0
    for _ in $(seq 1 45); do
        hermes cron tick > /dev/null 2>&1 || true
        if hermes cron list --all 2> /dev/null | grep -B1 -A6 "Renew homelab" | grep -qi completed; then completed=1; break; fi
        sleep 2
    done
    if [ "$completed" != 1 ]; then
        echo "==> the one-shot never completed: stopping before the tests" >&2
        grep -h "[Cc]ron" "$AUDIT_HOME"/logs/agent.log 2> /dev/null | tail -n 15 >&2
        exit 1
    fi
    # A schedule that has run once (the run shows on its page).
    token=$("$stack" token)
    job=$(curl -s -H "Authorization: Bearer $token" "http://127.0.0.1:$AUDIT_DASH_PORT/api/cron/jobs" \
        | sed -n 's/.*"id":"\([0-9a-f]*\)","name":"Audit daily summary".*/\1/p')
    if [ -z "$job" ] \
        || ! curl -sf -o /dev/null -X POST -H "Authorization: Bearer $token" "http://127.0.0.1:$AUDIT_DASH_PORT/api/cron/jobs/$job/trigger"; then
        echo "==> the daily summary schedule could not be run: stopping before the tests" >&2
        exit 1
    fi
    sleep 20
    touch "$AUDIT_ROOT/.seeded-run"
fi
# The boot (minutes on a CI runner) comes after everything that has a deadline: on three cores the one-shot above, due in 15 s, was
# created two minutes late beside it and never ran, and the UX lab's seeding took 970 s beside a boot instead of about 420 s.
if [ "$state" != Booted ]; then
    booted_here=1
    (xcrun simctl boot "$udid" && xcrun simctl bootstatus "$udid" -b) > /dev/null 2>&1 &
    boot_pid=$!
fi
# What only the header, gauge and back-swipe audits need (run on request, not by a full run).
if [ ! -e "$AUDIT_ROOT/.seeded-headers" ] && { wants HeaderAuditTests || wants GaugeAuditTests || wants BackSwipeAuditTests; }; then
    for title in "Hdr short" "Hdr long chat title that certainly does not fit the header bar" "Short title" "Gauge short" \
        "Gauge a very long chat title that certainly overflows the header bar"; do
        output=$(hermes chat -Q -q "short hello" --yolo 2>&1) || { echo "seed '$title' failed: $output" >&2; exit 1; }
        id=$(printf '%s\n' "$output" | sed -n 's/^session_id: //p')
        hermes sessions rename "$id" "$title" > /dev/null
    done
    hermes profile create --no-alias --clone --description "Audit bot with a long name" \
        averylongagenthandlethatsurelyoverflowsthebar > /dev/null
    touch "$AUDIT_ROOT/.seeded-headers"
fi

stamp "data seeded"

# MARK: The phone

if [ -n "$boot_pid" ]; then
    wait "$boot_pid" || { echo "==> the simulator did not boot: stopping before the tests" >&2; exit 1; }
    boot_pid=""
fi
xcrun simctl bootstatus "$udid" -b > /dev/null 2>&1
if [ "$appearance" = both ]; then
    # A new simulator ignores the tests' own switch to dark until simctl has made it once.
    xcrun simctl ui "$udid" appearance dark
    sleep 3
    xcrun simctl ui "$udid" appearance light
else
    xcrun simctl ui "$udid" appearance "$appearance"
fi
# The swipe-typing introduction would cover the keyboard the first time it shows.
xcrun simctl spawn "$udid" defaults write com.apple.keyboard.preferences DidShowContinuousPathIntroduction -bool true || true
stamp "simulator ready"

# A document in the phone's "On My iPhone" folder, for the Files picker. The folder is the file provider's group container, made
# when the Files app first runs.
local_files() {
    for plist in "$HOME/Library/Developer/CoreSimulator/Devices/$udid/data/Containers/Shared/AppGroup"/*/.com.apple.mobile_container_manager.metadata.plist; do
        [ -e "$plist" ] || continue
        [ "$(plutil -extract MCMMetadataIdentifier raw "$plist" 2> /dev/null)" = group.com.apple.FileProvider.LocalStorage ] || continue
        dirname "$plist"
        return 0
    done
    return 1
}
if ! files=$(local_files); then
    xcrun simctl launch "$udid" com.apple.DocumentsApp > /dev/null 2>&1 || true
    for _ in $(seq 1 30); do files=$(local_files) && break; sleep 2; done
    xcrun simctl terminate "$udid" com.apple.DocumentsApp > /dev/null 2>&1 || true
fi
if [ -n "${files:-}" ]; then
    mkdir -p "$files/File Provider Storage"
    cp "$scratch/doc.pdf" "$files/File Provider Storage/spec.pdf"
else
    echo "==> no On My iPhone folder on the simulator, so no spec.pdf for the Files picker: stopping before the tests" >&2
    exit 1
fi
stamp "ready for the tests"

# The Header audit asks the host to stop and start the dashboard through a file.
mkdir -p "$AUDIT_ROOT/cmd"
rm -f "$AUDIT_ROOT/cmd/cmd"
while :; do
    if [ -s "$AUDIT_ROOT/cmd/cmd" ]; then
        case "$(cat "$AUDIT_ROOT/cmd/cmd")" in
        dash-stop) "$stack" dash-stop ;;
        dash-start) "$stack" dash-start ;;
        esac >> "$AUDIT_ROOT/logs/cmd.log" 2>&1
        rm -f "$AUDIT_ROOT/cmd/cmd"
    fi
    sleep 0.5
done &
watcher_pid=$!

# MARK: Run

online="ListsAuditTests ChatAuditTests ArtifactsAuditTests SettingsAuditTests WorkspaceAuditTests PromptKindsAuditTests SubagentAuditTests ChatTitleAuditTests"

# Every test of the audit as Class/test, from the sources.
all_tests() {
    awk '
        /^([a-z]+ )*(class|extension) [A-Za-z0-9_]+/ { for (i = 1; i < NF; i++) if ($i == "class" || $i == "extension") { name = $(i + 1); sub(/:.*/, "", name) } }
        /^    func test[A-Za-z0-9_]*\(\)/ { test = $2; sub(/\(.*/, "", test); print name "/" test }
    ' "$root"/Tests/HermesAuditUITests/*.swift
}

# The tests a selection of classes and Class/test items names; an item that names none is an error.
requested() {
    for item in "$@"; do
        all_tests | awk -v item="$item" '$0 == item || index($0, item "/") == 1 { found = 1; print } END { exit !found }' \
            || { echo "no audit test is called '$item'" >&2; return 1; }
    done
}

# The first 5 tests that finished all failed: the run is broken as a whole.
all_failing() {
    awk '/^Test Case .* (passed|failed) \(/ { n++; if ($0 ~ / passed \(/) ok = 1; if (n == 5) exit } END { exit !(n >= 5 && !ok) }' "$1"
}

# Runs the tests, then every one that did not pass again (failed, crashed, never started), each round in a run of its own, up
# to $2 rounds. (xcodebuild's -retry-tests-on-failure never repeated one here: a failing test ends the runner process and
# xcodebuild goes on with the next.) A test that passed only on a later round is FLAKY, by name and as a GitHub warning.
# Not so a test that measured a layout fault on a screen it reached: the reader saw it, so it stays red and is not run again.
run_tests() {
    name=$1
    rounds=$2
    shift 2
    pending=$(requested "$@") || return 1
    faults="$screens/audit-$tag-faults.txt"
    rm -f "$faults"
    faulted=""
    round=0
    while [ "$round" -lt "$rounds" ]; do
        round=$((round + 1))
        log="$AUDIT_ROOT/logs/$name-$tag-$round.log"
        bundle="$AUDIT_ROOT/logs/$name-$tag-$round.xcresult"
        # The result bundle must not exist already.
        "$root/scripts/clean.sh" path "$bundle" > /dev/null 2>&1 || true
        arguments=""
        for item in $pending; do arguments="$arguments -only-testing:HermesAuditUITests/$item"; done
        : > "$log"
        # shellcheck disable=SC2086
        TEST_RUNNER_HERMES_AUDIT_SERVER="http://127.0.0.1:$AUDIT_DASH_PORT" \
        TEST_RUNNER_HERMES_AUDIT_TOKEN=$("$stack" token) \
        TEST_RUNNER_HERMES_AUDIT_TAG="$tag" \
        TEST_RUNNER_HERMES_AUDIT_APPEARANCES="$appearance" \
        TEST_RUNNER_HERMES_AUDIT_SCREENS="$screens" \
        TEST_RUNNER_HERMES_AUDIT_HOME="$AUDIT_HOME" \
        TEST_RUNNER_HERMES_AUDIT_CMDDIR="$AUDIT_ROOT/cmd" \
            xcodebuild test-without-building -xctestrun "$testrun" -destination "id=$udid" \
            $arguments -resultBundlePath "$bundle" > "$log" 2>&1 &
        test_pid=$!
        if [ "$round" = 1 ]; then
            while kill -0 "$test_pid" 2> /dev/null; do
                if all_failing "$log"; then
                    echo "==> $name: the first 5 tests all failed: the run is stopped ($log)" >&2
                    exit 1
                fi
                sleep 5
            done
        fi
        code=0
        wait "$test_pid" || code=$?
        test_pid=""
        # Passed: what the result bundle says passed and nothing else (a crashed or unstarted test is not there as passed).
        passed=$(xcrun xcresulttool get test-results tests --path "$bundle" --compact 2> /dev/null \
            | jq -r '[.. | objects | select(.nodeType? == "Test Case")] | group_by(.nodeIdentifier)[]
                | select(all(.[]; .result == "Passed")) | .[0].nodeIdentifier | sub("\\(\\)$"; "")') || passed=""
        remaining=""
        for test in $pending; do
            if [ -f "$faults" ] && cut -f1 "$faults" | grep -qx "$test"; then
                faulted="$faulted $test"
            elif printf '%s\n' "$passed" | grep -qx "$test"; then
                if [ "$round" -gt 1 ]; then
                    echo "==> FLAKY: $test passed only in round $round"
                    echo "::warning title=Flaky audit test::$test passed only in round $round ($tag)"
                fi
            else
                remaining="$remaining $test"
            fi
        done
        pending=$remaining
        echo "==> $name, round $round: exit $code${pending:+, not passed:$pending} ($log)"
        # A run that fails although every test passed is a failure of its own.
        if [ -z "$pending" ]; then
            [ -n "$faulted" ] || return "$code"
            break
        fi
    done
    [ -z "$pending" ] || echo "==> $name: still not passing after $rounds rounds:$pending" >&2
    if [ -n "$faulted" ]; then
        echo "==> $name: LAYOUT FAULTS (not retried):$faulted" >&2
        sed 's/^/    /' "$faults" >&2
    fi
    return 1
}

rm -f "$screens"/audit-"$tag"-FAILED-*.txt
if [ -z "$only" ]; then rm -f "$screens"/audit-"$tag"-*.png "$screens"/audit-"$tag"-defects.txt; fi

if [ "$only" != SmokeAuditTests ] && ! run_tests smoke 2 SmokeAuditTests; then
    echo "==> SMOKE CHECK FAILED (signed in, seeded chats listed, one opens from the server): nothing else was run" >&2
    exit 1
fi
stamp "smoke check passed"

# The offline screens open from what the last launch left in the caches: every online test launches the app with its state
# reset, so what is cached when the dashboard stops is whatever the last test happened to open. `OfflinePrimeTests` opens the
# chats the offline set needs, with the dashboard up, and gives the cache time to reach the disk.
prime_offline() {
    run_tests prime 3 OfflinePrimeTests || status=1
}

status=0
if [ -n "$only" ]; then
    # The offline class needs the dashboard stopped, so it runs on its own after the others.
    online_only=$(echo "$only" | tr ',' '\n' | awk '!/^OfflineAuditTests/' | paste -sd' ' -)
    offline_only=$(echo "$only" | tr ',' '\n' | awk '/^OfflineAuditTests/' | paste -sd' ' -)
    # shellcheck disable=SC2086
    if [ -n "$online_only" ]; then run_tests only 3 $online_only || status=1; fi
    if [ -n "$offline_only" ]; then
        prime_offline
        "$stack" dash-stop
        # shellcheck disable=SC2086
        run_tests offline 3 $offline_only || status=1
        "$stack" dash-start
    fi
else
    # shellcheck disable=SC2086
    run_tests online 3 $online || status=1
    if [ "$offline" = 1 ]; then
        prime_offline
        "$stack" dash-stop
        run_tests offline 3 OfflineAuditTests || status=1
        "$stack" dash-start
    fi
fi

# MARK: Turn landscape upright, contact sheets

stamp "tests done"
for file in "$screens"/audit-"$tag"-*-landscape.png; do
    [ -e "$file" ] || continue
    width=$(sips -g pixelWidth "$file" | awk '/pixelWidth/ { print $2 }')
    height=$(sips -g pixelHeight "$file" | awk '/pixelHeight/ { print $2 }')
    # The device's buffer is portrait: the phone turned left, so the picture turns a quarter turn the other way.
    if [ "$height" -gt "$width" ]; then sips -r 270 "$file" > /dev/null; fi
done
if [ "$sheet" = 1 ]; then
    if [ "$appearance" = both ]; then sheets="audit-$tag-light audit-$tag-dark"; else sheets="audit-$tag"; fi
    for prefix in $sheets; do
        python3 "$root/scripts/landscape-contact-sheet.py" "$screens" "$prefix" || echo "contact sheet failed" >&2
    done
fi

shots=$(find "$screens" -name "audit-$tag-*.png" ! -name "audit-$tag-*contact-*" | wc -l | tr -d ' ')
echo "==> $shots screenshots, $(( $(date +%s) - started )) s, appearance $appearance, $tag"
if [ -s "$screens/audit-$tag-defects.txt" ]; then
    echo "==> notes about the app:"
    sed 's/^/    /' "$screens/audit-$tag-defects.txt"
fi
if [ "$status" != 0 ]; then
    echo "==> FAILURES (after retries): see $AUDIT_ROOT/logs" >&2
fi
exit "$status"
