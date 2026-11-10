#!/bin/sh
# Removes build output and agent scratch. Only ever touches paths under the two roots below, so it cannot delete
# anything else even with a wrong argument.
#
#   scripts/clean.sh agent <Name>   # one agent's leftovers: .build/DD-<Name>*, /tmp/hermes-ios/<name>* (any case)
#   scripts/clean.sh build          # all DerivedData and SwiftPM scratch under hermes-ios/.build and Packages/*/.build
#   scripts/clean.sh scratch        # everything under /tmp/hermes-ios except screens/
#   scripts/clean.sh screens        # /tmp/hermes-ios/screens
#   scripts/clean.sh all            # build + scratch + screens
#   scripts/clean.sh path <path>    # one path, only if it is inside one of the two roots
#
# Simulators, servers and processes are not touched (stop your own by PID; delete your own clones with simctl).
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
scratch=/tmp/hermes-ios

inside() {
    case "$1" in
    "$root"/.build/* | "$root"/Packages/*/.build | "$root"/Packages/*/.build/* | "$root"/Packages/*/.swiftpm) return 0 ;;
    "$scratch"/*) return 0 ;;
    *) return 1 ;;
    esac
}

remove() {
    for target in "$@"; do
        [ -e "$target" ] || continue
        resolved=$(cd "$(dirname "$target")" && pwd)/$(basename "$target")
        if ! inside "$resolved"; then
            echo "refusing: $resolved is outside $root/.build, Packages/*/.build and $scratch" >&2
            continue
        fi
        rm -rf -- "$resolved"
        echo "removed $resolved"
    done
}

case "${1:-}" in
agent)
    name=${2:?usage: $0 agent <Name>}
    lower=$(printf '%s' "$name" | tr '[:upper:]' '[:lower:]')
    remove "$root"/.build/DD-"$name"* "$root"/.build/spm-"$name"* "$root"/.build/spm-"$lower"* \
        "$scratch"/"$name"* "$scratch"/"$lower"* "$scratch"/home-"$name"* "$scratch"/home-"$lower"*
    ;;
build)
    remove "$root"/.build/* "$root"/Packages/*/.build "$root"/Packages/*/.swiftpm
    ;;
scratch)
    for entry in "$scratch"/*; do
        [ "$(basename "$entry")" = screens ] || remove "$entry"
    done
    ;;
screens)
    remove "$scratch"/screens
    ;;
all)
    "$0" build
    "$0" scratch
    "$0" screens
    ;;
path)
    remove "${2:?usage: $0 path <path>}"
    ;;
*)
    echo "usage: $0 agent <Name> | build | scratch | screens | all | path <path>" >&2
    exit 2
    ;;
esac
