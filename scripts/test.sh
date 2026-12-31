#!/bin/sh
# Runs the test suites.
#
#   scripts/test.sh packages   # every SwiftPM package (macOS, fast, no simulator, never touches a dashboard)
#   scripts/test.sh packages HermesCore HermesChat   # only these packages
#   PACKAGE_JOBS=3 scripts/test.sh packages          # three packages at a time, each one's output printed when all are done
#   scripts/test.sh app        # HermesTests (view models) on the simulator
#   scripts/test.sh app ChatLeakTests ComposerViewModelTests   # only these HermesTests suites
#   SKIP_SUITES="ChatLeakTests" scripts/test.sh app            # every suite but these
#   scripts/test.sh ui         # HermesUITests against a live dashboard (needs HERMES_LIVE_* below)
#   scripts/test.sh live       # package integration tests against a live dashboard (read-only, needs HERMES_LIVE_*)
#   scripts/test.sh            # lint + packages + app
#
# Simulator: SIMULATOR, a name or a UDID (default "iPhone 18 Pro"; a name means the newest runtime that has it, so an older
# runtime's device needs its UDID). RESULT_BUNDLE: where xcodebuild writes its .xcresult (default: none).
# TEST_ATTEMPTS: runs a failed simulator test up to this many times (default 1: a failure is final; per-change CI uses 2).
# XCTESTRUN: the .xctestrun of an earlier `build-for-testing` (scripts/ci/build-tests.sh): the tests run without building.
# COVERAGE=1 (packages, app): collects code coverage, never as a gate. Raw reports land in COVERAGE_DIR (default
# .build/coverage: <package>.json per package, app.json plus HermesTests.xcresult for the app); scripts/ci/coverage-summary.py
# turns them into a table. Without it nothing changes.
# Live dashboard (read-only tests): HERMES_LIVE_URL, HERMES_LIVE_USERNAME, HERMES_LIVE_PASSWORD.
# Mutating UI tests (create/delete agents, cron jobs, chats, run model turns): HERMES_UITEST_MUTATE_URL, the URL of a
# THROWAWAY dashboard that accepts the same username and password; without it those classes skip.
# Optional HERMES_LIVE_TOKEN: the dashboard's deployment session token, used instead of the password sign-in by
# VoiceEndpointsLiveTests (needed against scripts/mock/audit-stack.sh, whose public URL does not resolve on the Mac).
# Optional for `ui`: HERMES_UITEST_MANUAL_APPROVALS=1 (that dashboard runs approvals.mode: manual),
# HERMES_UITEST_SCREENS (host directory for step screenshots).
# The dashboard allows 10 password sign-ins per minute per IP; each UI test signs in once.
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
simulator=${SIMULATOR:-"iPhone 18 Pro"}
case "$simulator" in
????????-????-????-????-????????????) destination="platform=iOS Simulator,id=$simulator" ;;
*) destination="platform=iOS Simulator,name=$simulator" ;;
esac
derived="$root/.build/DerivedData"
coverage_dir=${COVERAGE_DIR:-"$root/.build/coverage"}
packages="HermesCore HermesNetworking HermesChat HermesMarkdown HermesMedia HermesVoice HermesShare HermesWatchKit"

run_packages() {
    if [ "${PACKAGE_JOBS:-1}" -gt 1 ]; then
        run_packages_in_parallel "$@"
        return
    fi
    # shellcheck disable=SC2048,SC2086 # package names, split on purpose
    for package in ${*:-$packages}; do
        echo "==> $package"
        if [ "${COVERAGE:-}" = 1 ]; then
            mkdir -p "$coverage_dir"
            (cd "$root/Packages/$package" && env -u HERMES_LIVE swift test --enable-code-coverage --scratch-path "$root/.build/spm/$package")
            (cd "$root/Packages/$package" && cp "$(swift test --show-codecov-path --scratch-path "$root/.build/spm/$package")" "$coverage_dir/$package.json")
            echo "Coverage report: $coverage_dir/$package.json"
        else
            (cd "$root/Packages/$package" && env -u HERMES_LIVE swift test --scratch-path "$root/.build/spm/$package")
        fi
    done
}

# Each package has its own build folder (--scratch-path), so they can build and test side by side.
run_packages_in_parallel() {
    logs=$(mktemp -d)
    # shellcheck disable=SC2048,SC2086 # package names, split on purpose
    printf '%s\n' ${*:-$packages} | xargs -P "$PACKAGE_JOBS" -I NAME \
        sh -c 'PACKAGE_JOBS=1 "$1" packages "$2" > "$3/$2.log" 2>&1 || echo "$2" >> "$3/failed"' sh "$root/scripts/test.sh" NAME "$logs"
    # shellcheck disable=SC2048,SC2086
    for package in ${*:-$packages}; do cat "$logs/$package.log"; done
    if [ -s "$logs/failed" ]; then
        echo "==> failed packages: $(tr '\n' ' ' < "$logs/failed")" >&2
        exit 1
    fi
}

# macOS can unmount a simulator runtime that was downloaded in the same CI job while tests run on it (it mounts it again as a
# cryptex; https://github.com/actions/runner-images/issues/15374). The simulator shuts down and the running test is reported
# as "Test crashed with signal term". Prints the killed tests, one a line, only when that is all that failed and the simulator
# service's own log says so, in what it wrote after line $2; otherwise nothing, and the failure stands.
killed_by_unmount() {
    tail -n "+$(($2 + 1))" "$simulator_log" 2> /dev/null | grep -q "Shutting down .* because a path is on an unmounting volume" || return 0
    xcrun xcresulttool get test-results summary --path "$1" 2> /dev/null | python3 -c '
import json, sys
failures = json.load(sys.stdin).get("testFailures") or []
if failures and all(f["failureText"].startswith("Test crashed with signal term") for f in failures):
    print("\n".join(sorted({f["targetName"] + "/" + f["testIdentifierString"] for f in failures})))
' || return 0
}
simulator_log=${SIMULATOR_LOG:-"$HOME/Library/Logs/CoreSimulator/CoreSimulator.log"}

# xcodebuild on the destination: builds and tests `$scheme`, or only runs what XCTESTRUN describes.
run_xcodebuild() {
    if [ -n "${XCTESTRUN:-}" ]; then
        xcodebuild test-without-building -xctestrun "$XCTESTRUN" -destination "$destination" "$@"
    else
        xcodebuild test \
            -project "$root/Hermes.xcodeproj" -scheme "$scheme" \
            -destination "$destination" \
            -derivedDataPath "$derived" \
            "$@"
    fi
}

run_xcode_tests() {
    scheme=$1
    shift
    if [ "${COVERAGE:-}" = 1 ]; then
        mkdir -p "$coverage_dir"
        RESULT_BUNDLE=${RESULT_BUNDLE:-"$coverage_dir/HermesTests.xcresult"}
        # xcodebuild refuses to write over an existing result bundle.
        rm -rf "$RESULT_BUNDLE"
        set -- "$@" -enableCodeCoverage YES
    fi
    [ -z "${RESULT_BUNDLE:-}" ] || set -- "$@" -resultBundlePath "$RESULT_BUNDLE"
    [ "${TEST_ATTEMPTS:-1}" -le 1 ] || set -- "$@" -retry-tests-on-failure -test-iterations "$TEST_ATTEMPTS"
    [ -n "${XCTESTRUN:-}" ] || (cd "$root" && xcodegen generate --quiet)
    # A run in which the simulator never connected to the test host ("Failed to establish communication with the test runner",
    # seen on a freshly downloaded iOS 26.5 runtime, 23 s in), or whose simulator service died while it launched the host ("Mach
    # error -308", same runtime, 11 s in), ran no test, so nothing was judged: it is run once more. A host that fails to launch
    # for another reason, and any run that got as far as a test, is final.
    log=$(mktemp)
    status_file=$(mktemp)
    log_start=$(wc -l < "$simulator_log" 2> /dev/null || echo 0)
    attempt=1
    while :; do
        { code=0
            run_xcodebuild "$@" 2>&1 || code=$?
            echo "$code" > "$status_file"; } | tee "$log"
        status=$(cat "$status_file")
        [ "$status" -ne 0 ] || break
        [ "$attempt" -lt 2 ] || break
        grep -qE "Failed to establish communication with the test runner|Failed to install or launch the test runner.*Mach error -308" \
            "$log" || break
        # "started" too: a host that died inside its first test is a crash to look at, not a connection that never was.
        ! grep -qE "Test [Cc]ase '.*' (started|passed|failed)|Test .* (started|passed after|failed after)" "$log" || break
        echo "==> the test host never started; running the tests once more" >&2
        attempt=$((attempt + 1))
        # xcodebuild refuses to write over an existing result bundle; the first one is kept as evidence.
        [ -z "${RESULT_BUNDLE:-}" ] || mv "$RESULT_BUNDLE" "${RESULT_BUNDLE%.xcresult}-attempt-1.xcresult"
    done
    rm -f "$log" "$status_file"
    if [ "$status" -ne 0 ] && [ -n "${RESULT_BUNDLE:-}" ]; then
        killed=$(killed_by_unmount "$RESULT_BUNDLE" "$log_start")
        if [ -n "$killed" ]; then
            echo "==> macOS unmounted the simulator's runtime under these tests; running them again:" >&2
            echo "$killed" >&2
            set --
            while IFS= read -r test; do set -- "$@" "-only-testing:$test"; done <<EOF
$killed
EOF
            status=0
            run_xcodebuild -resultBundlePath "${RESULT_BUNDLE%.xcresult}-after-unmount.xcresult" "$@" || status=$?
        fi
    fi
    [ "$status" -eq 0 ] || exit "$status"
    if [ "${COVERAGE:-}" = 1 ]; then
        xcrun xccov view --report --only-targets --json "$RESULT_BUNDLE" > "$coverage_dir/app.json"
        echo "Coverage report: $coverage_dir/app.json (result bundle: $RESULT_BUNDLE)"
    fi
}

require_live() {
    : "${HERMES_LIVE_URL:?set HERMES_LIVE_URL}"
    : "${HERMES_LIVE_USERNAME:?set HERMES_LIVE_USERNAME}"
    : "${HERMES_LIVE_PASSWORD:?set HERMES_LIVE_PASSWORD}"
}

case "${1:-all}" in
packages)
    shift
    run_packages "$@"
    ;;
app)
    shift
    selection=-only-testing:HermesTests
    if [ $# -gt 0 ]; then
        selection=""
        for suite in "$@"; do selection="$selection -only-testing:HermesTests/$suite"; done
    fi
    for suite in ${SKIP_SUITES:-}; do selection="$selection -skip-testing:HermesTests/$suite"; done
    # shellcheck disable=SC2086
    run_xcode_tests Hermes $selection
    ;;
ui)
    require_live
    # The test runner only sees TEST_RUNNER_-prefixed variables.
    TEST_RUNNER_HERMES_UITEST_SERVER="$HERMES_LIVE_URL" \
    TEST_RUNNER_HERMES_UITEST_USERNAME="$HERMES_LIVE_USERNAME" \
    TEST_RUNNER_HERMES_UITEST_PASSWORD="$HERMES_LIVE_PASSWORD" \
    TEST_RUNNER_HERMES_UITEST_MUTATE_URL="${HERMES_UITEST_MUTATE_URL:-}" \
    TEST_RUNNER_HERMES_UITEST_MANUAL_APPROVALS="${HERMES_UITEST_MANUAL_APPROVALS:-}" \
    TEST_RUNNER_HERMES_UITEST_SCREENS="${HERMES_UITEST_SCREENS:-/tmp/hermes-ios/screens}" \
        run_xcode_tests HermesUITests
    ;;
live)
    require_live
    export HERMES_LIVE=1
    # Read-only suite against HERMES_LIVE_URL. HERMES_LIVE_TURN is unset for it: the filter below leaves LiveGatewayTests out,
    # and a stray export must never be what lets one spend a model turn on the read-only dashboard.
    (cd "$root/Packages/HermesNetworking" && env -u HERMES_LIVE_TURN \
        swift test --scratch-path "$root/.build/spm/HermesNetworking" --filter HermesNetworkingIntegrationTests)
    # The gateway turn creates (and deletes) a session and spends a model turn: only on the throwaway dashboard.
    if [ -n "${HERMES_UITEST_MUTATE_URL:-}" ]; then
        (cd "$root/Packages/HermesNetworking" && HERMES_LIVE_TURN=1 HERMES_LIVE_URL="$HERMES_UITEST_MUTATE_URL" \
            swift test --scratch-path "$root/.build/spm/HermesNetworking" --filter LiveGatewayTests)
        (cd "$root/Packages/HermesNetworking" && HERMES_LIVE_TURN=1 HERMES_LIVE_URL="$HERMES_UITEST_MUTATE_URL" \
            swift test --scratch-path "$root/.build/spm/HermesNetworking" --filter VoiceEndpointsLiveTests)
    fi
    ;;
all)
    "$root/scripts/lint.sh"
    run_packages
    run_xcode_tests Hermes -only-testing:HermesTests
    ;;
*)
    echo "usage: $0 [packages|app|ui|live|all]" >&2
    exit 2
    ;;
esac
