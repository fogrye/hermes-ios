#!/bin/sh
# The landscape screenshot audit: every screen of the app in portrait and landscape (left), against an isolated dashboard
# with a no-credentials mock provider and deterministic seed data. UI tests: Tests/HermesAuditUITests (their own target and
# scheme, never part of `scripts/test.sh app` or `ui`).
#
#   scripts/landscape-audit.sh <simulator-udid-or-name> <light|dark> [options]
#
#     --only Class[/testName][,…]   run only these (classes: ListsAuditTests, ChatAuditTests, ArtifactsAuditTests,
#                                   SettingsAuditTests, WorkspaceAuditTests, OfflineAuditTests; the offline class is preceded
#                                   by OfflinePrimeTests, which opens the chats it needs while the dashboard is up); implies no
#                                   contact sheet unless --sheet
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
# Environment: AUDIT_ROOT (/tmp/hermes-ios/audit: pids, token, logs, seed markers), AUDIT_HOME (the isolated HERMES_HOME;
# $AUDIT_ROOT/home), AUDIT_SCRATCH (fixtures, the mock's folder; $AUDIT_ROOT/scratch), AUDIT_SCREENS, AUDIT_DERIVED
# (<repo>/.build/DD-Audit), AUDIT_DASH_PORT (18971), AUDIT_MOCK_PORT (18972), AUDIT_DEVICE (label for the file names; default
# the simulator's name). Two audits run at once when each has its own AUDIT_ROOT (or AUDIT_HOME + AUDIT_SCRATCH), ports,
# DerivedData and simulator. Every run starts with the stack reset: a fresh home is seeded (about 6 minutes).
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
derived=${AUDIT_DERIVED:-"$root/.build/DD-Audit"}
stack="$root/scripts/mock/audit-stack.sh"

usage() {
    sed -n '2,/^set -eu/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//' >&2
    exit 2
}

[ $# -ge 2 ] || usage
target=$1
appearance=$2
shift 2
case "$appearance" in light | dark) ;; *) usage ;; esac
only=""
offline=1
sheet=1
reset=1
while [ $# -gt 0 ]; do
    case "$1" in
    --only) only=${2:?--only needs a value}; sheet=0; shift 2 ;;
    --skip-offline) offline=0; shift ;;
    --sheet) sheet=1; shift ;;
    --keep-home) reset=0; shift ;;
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
tag="$device-$ios-$appearance"
echo "==> audit $tag on $udid"

state=$(xcrun simctl list devices | awk -v u="$udid" 'index($0, u) { print ($0 ~ /Booted/) ? "Booted" : "Shutdown" }')
booted_here=0
if [ "$state" != Booted ]; then
    xcrun simctl boot "$udid"
    booted_here=1
fi
xcrun simctl bootstatus "$udid" -b > /dev/null 2>&1

cleanup() {
    "$stack" stop > /dev/null 2>&1 || true
    if [ "$booted_here" = 1 ]; then xcrun simctl shutdown "$udid" > /dev/null 2>&1 || true; fi
}
trap cleanup EXIT INT TERM

xcrun simctl ui "$udid" appearance "$appearance"
# The swipe-typing introduction would cover the keyboard the first time it shows.
xcrun simctl spawn "$udid" defaults write com.apple.keyboard.preferences DidShowContinuousPathIntroduction -bool true || true

# MARK: Servers and data

mkdir -p "$screens" "$AUDIT_ROOT"
started=$(date +%s)
if [ "$reset" = 1 ]; then "$stack" reset; fi
"$stack" start
scratch=$AUDIT_SCRATCH
if [ ! -e "$AUDIT_ROOT/.seeded-chats" ]; then
    echo "==> seeding chats and files"
    export HERMES_HOME="$AUDIT_HOME"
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
        if [ -z "$id" ] || ! hermes sessions rename "$id" "$1" > /dev/null 2>&1; then echo "title '$1' failed" >&2; fi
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
        --use > /dev/null 2>&1 || echo "seed project failed" >&2
    # A chat of the project, for its chip in the chat list. The project tree leaves `oneshot` chats (what -q makes) out.
    (cd "$project" && hermes chat -Q -q "short hello" --yolo --source cli > /dev/null 2>&1) || echo "seed project chat failed" >&2
    # The note testMemoryConflict edits, and changes on disk while the editor is open.
    mkdir -p "$AUDIT_HOME/memories"
    printf '%s\n§\n%s\n' "The Hermes iOS app lives in ~/Projects/hermes-ios. Run scripts/test.sh before every commit." \
        "Prefers short answers." > "$AUDIT_HOME/memories/MEMORY.md"
    # A one-shot that has run: it completes only when its time passes and the scheduler ticks.
    hermes cron create --name "Renew homelab.dev domain" --deliver local "$(date -v+5S +%Y-%m-%dT%H:%M:%S)" \
        "Renew the domain" > /dev/null 2>&1 || echo "seed one-shot failed" >&2
    sleep 8
    hermes cron tick > /dev/null 2>&1 || echo "cron tick failed" >&2
    # Every screen the audit looks at is a screenshot of these chats: with some missing the run would spend hours on an empty
    # home and report each screen as a defect.
    if [ "$seed_failed" != 0 ]; then
        echo "==> $seed_failed chats could not be seeded: stopping before the tests (the logs are above)" >&2
        exit 1
    fi
    touch "$AUDIT_ROOT/.seeded-chats"
fi
if [ ! -e "$AUDIT_ROOT/.seeded-run" ]; then
    # A schedule that has run once (the run shows on its page).
    token=$("$stack" token)
    job=$(curl -s -H "Authorization: Bearer $token" "http://127.0.0.1:$AUDIT_DASH_PORT/api/cron/jobs" \
        | sed -n 's/.*"id":"\([0-9a-f]*\)","name":"Audit daily summary".*/\1/p')
    if [ -n "$job" ]; then
        curl -s -o /dev/null -X POST -H "Authorization: Bearer $token" "http://127.0.0.1:$AUDIT_DASH_PORT/api/cron/jobs/$job/trigger"
        sleep 20
        touch "$AUDIT_ROOT/.seeded-run"
    fi
fi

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
    echo "no On My iPhone folder on the simulator: the Files picker test will find no spec.pdf" >&2
fi

# MARK: Build

cd "$root"
# Two audits of one checkout generate the project at the same time: the loser of the race tries again.
for attempt in 1 2 3 4 5; do xcodegen generate --quiet && break; [ "$attempt" = 5 ] && exit 1; sleep $((attempt * 3)); done
mkdir -p "$AUDIT_ROOT/logs"
echo "==> building the UI tests"
xcodebuild build-for-testing -project Hermes.xcodeproj -scheme HermesAuditUITests -destination "id=$udid" \
    -derivedDataPath "$derived" > "$AUDIT_ROOT/logs/build-$tag.log" 2>&1 || { echo "build failed: $AUDIT_ROOT/logs/build-$tag.log" >&2; exit 1; }

# MARK: Run

online="ListsAuditTests ChatAuditTests ArtifactsAuditTests SettingsAuditTests WorkspaceAuditTests"
# Runs the tests, then the failed ones again, each round in a run of its own, up to three rounds. (xcodebuild's
# -retry-tests-on-failure never repeated one here: a failing test ends the runner process and xcodebuild goes on with the next.)
# What failed first and passed later is named, so a test that needs its retries every night is seen.
run_tests() {
    name=$1
    shift
    selection=$*
    failed_before=""
    for round in 1 2 3; do
        log="$AUDIT_ROOT/logs/$name-$tag-$round.log"
        bundle="$AUDIT_ROOT/logs/$name-$tag-$round.xcresult"
        # The result bundle must not exist already.
        "$root/scripts/clean.sh" path "$bundle" > /dev/null 2>&1 || true
        arguments=""
        for item in $selection; do arguments="$arguments -only-testing:HermesAuditUITests/$item"; done
        code=0
        # shellcheck disable=SC2086
        TEST_RUNNER_HERMES_AUDIT_SERVER="http://127.0.0.1:$AUDIT_DASH_PORT" \
        TEST_RUNNER_HERMES_AUDIT_TOKEN=$("$stack" token) \
        TEST_RUNNER_HERMES_AUDIT_TAG="$tag" \
        TEST_RUNNER_HERMES_AUDIT_SCREENS="$screens" \
        TEST_RUNNER_HERMES_AUDIT_HOME="$AUDIT_HOME" \
            xcodebuild test-without-building -project Hermes.xcodeproj -scheme HermesAuditUITests -destination "id=$udid" \
            -derivedDataPath "$derived" $arguments -resultBundlePath "$bundle" > "$log" 2>&1 || code=$?
        failed=$(sed -n "s/.*Test Case '-\[HermesAuditUITests\.\([A-Za-z0-9_]*\) \([A-Za-z0-9_]*\)\]' failed.*/\1\/\2/p" "$log" \
            | sort -u | paste -sd' ' -)
        echo "==> $name, round $round: exit $code${failed:+, failed: $failed} ($log)"
        if [ "$code" = 0 ]; then
            if [ -n "$failed_before" ]; then echo "==> $name: passed only on a later round:$failed_before"; fi
            return 0
        fi
        failed_before="$failed_before $failed"
        # No test failed and the run did: the runner never got to them, so the same selection goes again.
        selection=${failed:-$selection}
    done
    return "$code"
}

rm -f "$screens"/audit-"$tag"-FAILED-*.txt
if [ -z "$only" ]; then rm -f "$screens"/audit-"$tag"-*.png "$screens"/audit-"$tag"-defects.txt; fi

# The offline screens open from what the last launch left in the caches: every online test launches the app with its state
# reset, so what is cached when the dashboard stops is whatever the last test happened to open. `OfflinePrimeTests` opens the
# chats the offline set needs, with the dashboard up, and gives the cache time to reach the disk.
prime_offline() {
    run_tests prime OfflinePrimeTests || status=1
}

status=0
if [ -n "$only" ]; then
    # The offline class needs the dashboard stopped, so it runs on its own after the others.
    online_only=$(echo "$only" | tr ',' '\n' | awk '!/^OfflineAuditTests/' | paste -sd' ' -)
    offline_only=$(echo "$only" | tr ',' '\n' | awk '/^OfflineAuditTests/' | paste -sd' ' -)
    # shellcheck disable=SC2086
    if [ -n "$online_only" ]; then run_tests only $online_only || status=1; fi
    if [ -n "$offline_only" ]; then
        prime_offline
        "$stack" dash-stop
        # shellcheck disable=SC2086
        run_tests offline $offline_only || status=1
        "$stack" dash-start
    fi
else
    # shellcheck disable=SC2086
    run_tests online $online || status=1
    if [ "$offline" = 1 ]; then
        prime_offline
        "$stack" dash-stop
        run_tests offline OfflineAuditTests || status=1
        "$stack" dash-start
    fi
fi

# MARK: Turn landscape upright, contact sheets

for file in "$screens"/audit-"$tag"-*-landscape.png; do
    [ -e "$file" ] || continue
    width=$(sips -g pixelWidth "$file" | awk '/pixelWidth/ { print $2 }')
    height=$(sips -g pixelHeight "$file" | awk '/pixelHeight/ { print $2 }')
    # The device's buffer is portrait: the phone turned left, so the picture turns a quarter turn the other way.
    if [ "$height" -gt "$width" ]; then sips -r 270 "$file" > /dev/null; fi
done
if [ "$sheet" = 1 ]; then
    python3 "$root/scripts/landscape-contact-sheet.py" "$screens" "audit-$tag" || echo "contact sheet failed" >&2
fi

shots=$(find "$screens" -name "audit-$tag-*.png" ! -name "audit-$tag-contact-*" | wc -l | tr -d ' ')
echo "==> $shots screenshots, $(( $(date +%s) - started )) s, appearance $appearance, $tag"
if [ -s "$screens/audit-$tag-defects.txt" ]; then
    echo "==> findings about the app:"
    sed 's/^/    /' "$screens/audit-$tag-defects.txt"
fi
if [ "$status" != 0 ]; then
    echo "==> HARNESS FAILURES (after retries): see $AUDIT_ROOT/logs" >&2
fi
exit "$status"
