#!/bin/sh
# Runs the test suites.
#
#   scripts/test.sh packages   # every SwiftPM package (macOS, fast, no simulator)
#   scripts/test.sh app        # HermesTests (view models) on the simulator
#   scripts/test.sh ui         # HermesUITests against a live dashboard (needs HERMES_UITEST_* below)
#   scripts/test.sh live       # package integration tests against a live dashboard
#   scripts/test.sh            # packages + app
#
# Simulator: SIMULATOR (default "iPhone 18 Pro").
# Live dashboard: HERMES_LIVE_URL, HERMES_LIVE_USERNAME, HERMES_LIVE_PASSWORD.
# The dashboard allows 10 password sign-ins per minute per IP; each live run uses one or two.
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
simulator=${SIMULATOR:-"iPhone 18 Pro"}
derived="$root/.build/DerivedData"
packages="HermesCore HermesNetworking HermesChat HermesMarkdown HermesMedia"

run_packages() {
    for package in $packages; do
        echo "==> $package"
        (cd "$root/Packages/$package" && swift test --scratch-path "$root/.build/spm/$package" "$@")
    done
}

run_xcode_tests() {
    (cd "$root" && xcodegen generate --quiet)
    xcodebuild test \
        -project "$root/Hermes.xcodeproj" -scheme Hermes \
        -destination "platform=iOS Simulator,name=$simulator" \
        -derivedDataPath "$derived" \
        "$@"
}

case "${1:-all}" in
packages) run_packages ;;
app) run_xcode_tests -only-testing:HermesTests ;;
ui)
    : "${HERMES_LIVE_URL:?set HERMES_LIVE_URL}"
    TEST_RUNNER_HERMES_UITEST_SERVER="$HERMES_LIVE_URL" \
    TEST_RUNNER_HERMES_UITEST_USERNAME="${HERMES_LIVE_USERNAME:?}" \
    TEST_RUNNER_HERMES_UITEST_PASSWORD="${HERMES_LIVE_PASSWORD:?}" \
        run_xcode_tests -only-testing:HermesUITests
    ;;
live)
    : "${HERMES_LIVE_URL:?set HERMES_LIVE_URL}"
    (cd "$root/Packages/HermesNetworking" && swift test --scratch-path "$root/.build/spm/HermesNetworking" --filter HermesNetworkingIntegrationTests)
    (cd "$root/Packages/HermesChat" && swift test --scratch-path "$root/.build/spm/HermesChat" --filter LiveGatewayIntegrationTests)
    ;;
all)
    run_packages
    run_xcode_tests -only-testing:HermesTests
    ;;
*)
    echo "usage: $0 [packages|app|ui|live|all]" >&2
    exit 2
    ;;
esac
