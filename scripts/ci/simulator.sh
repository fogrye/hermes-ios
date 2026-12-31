#!/bin/sh
# Creates the simulator one CI job runs on and prints its UDID: a new device named "CI <device type>" on an installed iOS
# runtime. Runner images ship the same device name on several runtimes, so a bare name would pick one of them at random,
# and some runtimes serve only one device (the iPhone Duo's iOS 27.2), so the runtime must list the device type.
#
#   scripts/ci/simulator.sh "<device type>" [iOS version]   # default version: the selected Xcode's simulator SDK
#
# The version matches a runtime exactly or by prefix ("26" takes the newest installed iOS 26.x).
#
# The device never starts the services in simulator-services-off.txt: written to its launchd store before its first boot.
# SIMULATOR_STOCK=1 leaves them on.
set -eu

type=${1:?usage: $0 "<device type>" [iOS version]}
version=${2:-$(xcrun --sdk iphonesimulator --show-sdk-version)}

runtime=$(xcrun simctl list runtimes --json | python3 -c '
import json, sys
want, device = sys.argv[1], sys.argv[2]
found = [r for r in json.load(sys.stdin)["runtimes"]
         if r.get("platform") == "iOS" and r.get("isAvailable") and (r["version"] == want or r["version"].startswith(want + "."))
         and any(t.get("name") == device for t in r.get("supportedDeviceTypes", []))]
found.sort(key=lambda r: [int(p) for p in r["version"].split(".")])
print(found[-1]["identifier"] if found else "")
' "$version" "$type")
[ -n "$runtime" ] || { echo "no installed iOS $version runtime runs $type" >&2; xcrun simctl list runtimes >&2; exit 1; }

udid=$(xcrun simctl create "CI $type" "$type" "$runtime")
if [ "${SIMULATOR_STOCK:-}" != 1 ]; then
    # launchd_sim is a host process: it reads its disabled services from this folder, keyed by the UDID, when it starts.
    python3 - "$(dirname "$0")/simulator-services-off.txt" "/private/var/tmp/com.apple.CoreSimulator.SimDevice.$udid" << 'EOF'
import os, plistlib, sys
with open(sys.argv[1]) as handle:
    labels = [line.strip() for line in handle if line.strip() and not line.startswith("#")]
os.makedirs(sys.argv[2], mode=0o700, exist_ok=True)
with open(os.path.join(sys.argv[2], "disabled.plist"), "wb") as handle:
    plistlib.dump({label: True for label in labels}, handle)
EOF
fi
echo "$udid"
