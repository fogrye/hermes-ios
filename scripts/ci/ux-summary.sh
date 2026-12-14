#!/bin/sh
# Turns a UX lab report into a pull request comment / run summary: the report's tables with their links (relative paths
# inside the evidence artifact) reduced to plain names, and a link to the artifact that holds the files.
#
#   scripts/ci/ux-summary.sh <report.md> <artifact url> <outcome of the lab step>
set -eu

report=${1:?usage: $0 <report.md> <artifact url> <outcome>}
url=${2:-}
outcome=${3:-unknown}

echo "<!-- hermes-ux-evidence -->"
echo "## UX lab evidence"
echo
if [ -f "$report" ]; then
    # A comment holds at most 65536 characters. The backticks are Markdown.
    # shellcheck disable=SC2016
    sed -E -e 's/\[([^]]+)\]\([^)]+\)/\1/g' -e 's/^# UX lab report: (.*)$/Run `\1`, lab step: '"$outcome"'./' "$report" | head -c 60000
else
    echo "The lab wrote no report (lab step: $outcome); see the job log."
fi
echo
echo
if [ -n "$url" ]; then
    echo "Before/after screenshots, video, accessibility tree and app log of every scenario: [evidence artifact]($url)."
fi
