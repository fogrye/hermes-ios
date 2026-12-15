#!/bin/sh
# The pull request verdict of a UX lab run: fails on a FAIL (the app broke an invariant) or when the lab wrote no report
# (it could not build or run), and only warns about an ERROR (the harness could not drive the scenario, not an app
# verdict; on the runner's slower simulator a gesture sometimes lands differently). The nightly run keeps ux-lab.sh's own
# exit status, which fails on both.
#
#   scripts/ci/ux-verdict.sh <run dir> <ux-lab.sh exit status>
set -eu

out=${1:?usage: $0 <run dir> <ux-lab.sh exit status>}
code=${2:-?}

if [ ! -f "$out/report.md" ]; then
    echo "::error title=UX lab::the lab wrote no report (ux-lab.sh exit $code); see the step log and the logs in the evidence"
    exit 1
fi
count() { find "$out" -name result.json -exec grep -l "\"status\" *: *\"$1\"" {} + 2> /dev/null | wc -l | tr -d ' '; }
fails=$(count FAIL)
errors=$(count ERROR)
if [ "$errors" != 0 ]; then
    echo "::warning title=UX lab::$errors scenario(s) could not be driven (ERROR, not an app verdict); see the report"
fi
if [ "$fails" != 0 ]; then
    echo "::error title=UX lab::$fails scenario(s) broke an invariant (FAIL); see the report and the evidence"
    exit 1
fi
echo "no scenario failed ($errors could not be driven)"
