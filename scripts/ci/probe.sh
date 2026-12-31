#!/bin/sh
# Temporary (sim-probe.yml): load, top processes, free memory and app launch times for 15 minutes after a new simulator boots.
set -eu
temp=$1
log="$temp/probe.log"
mkdir -p "$temp/dd"
tar -C "$temp/dd" -xzf "$temp/tests-build.tgz"
app="$temp/dd/Build/Products/Debug-iphonesimulator/Hermes.app"
say() { echo "$*" | tee -a "$log"; }
say "image ${ImageVersion:-unknown}"
start=$(date +%s)
udid=$(scripts/ci/simulator.sh "iPhone 18 Pro")
sample() {
    free=$(memory_pressure 2> /dev/null | awk -F': ' '/free percentage/ { print $2 }')
    say "t=$(($(date +%s) - start)) load=$(sysctl -n vm.loadavg | awk '{ print $2 }') free=$free procs=$(ps -A | wc -l | tr -d ' ')"
    ps -Ao pcpu=,rss=,time=,comm= -r | head -8 | awk '{ n = split($4, f, "/"); name = f[n]; for (i = 5; i <= NF; i++) name = name " " $i; printf "    %6s%% %6dMB %9s %s\n", $1, $2 / 1024, $3, name }' | tee -a "$log"
}
sample
(while :; do sleep 15; sample; done) &
sampler=$!
trap 'kill $sampler 2> /dev/null || true' EXIT
xcrun simctl boot "$udid"
xcrun simctl bootstatus "$udid" -b > /dev/null
boot=$(date +%s)
say "BOOTED after $((boot - start)) s; disabled services: $(xcrun simctl spawn "$udid" launchctl print-disabled system | grep -cE '=> (true|disabled)' || true)"
xcrun simctl install "$udid" "$app"
say "INSTALLED after $(($(date +%s) - boot)) s"
for minute in 0 3 6 10; do
    wait=$((boot + minute * 60 - $(date +%s)))
    [ "$wait" -le 0 ] || sleep "$wait"
    for n in 1 2 3 4 5; do
        python3 - "$udid" "$minute" "$n" << 'EOF' | tee -a "$log"
import subprocess, sys, time
udid, minute, n = sys.argv[1:]
began = time.monotonic()
subprocess.run(["xcrun", "simctl", "launch", "--terminate-running-process", udid, "xyz.kuvshynov.hermes"], check=True, capture_output=True, timeout=300)
print("LAUNCH minute=%s n=%s seconds=%.1f" % (minute, n, time.monotonic() - began))
EOF
        xcrun simctl terminate "$udid" xyz.kuvshynov.hermes > /dev/null 2>&1 || true
    done
done
wait=$((boot + 900 - $(date +%s)))
[ "$wait" -le 0 ] || sleep "$wait"
