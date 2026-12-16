#!/usr/bin/env python3
"""Reads the performance measurements out of an .xcresult and writes them where a night can be compared with the one before.

    scripts/ci/perf-summary.py RESULT.xcresult --out DIR [--previous PREVIOUS/metrics.json] [--meta key=value ...]

Writes DIR/metrics.json (every measurement of every test, keyed by test and metric identifier, plus the run's metadata; the
file a later night is compared with) and DIR/summary.md (a headline table of launch, scroll duration, memory and CPU per
test, then every metric; with --previous a change-against-that-night column). Nothing here judges a number: a simulator's
timings are noisy, so there is no threshold and the exit status says only whether any measurement was found (1: none, the
tests did not run or measured nothing). The values come from `xcrun xcresulttool get test-results metrics`.
"""
import argparse
import datetime
import json
import math
import re
import subprocess
import sys
from pathlib import Path

# The headline columns: (title, regex on the metric's identifier and display name, lower-cased). The first metric of a test
# that matches fills the cell; a test without one shows a dash.
HEADLINE = [
    ("Launch", re.compile(r"launch")),
    # The signpost duration of the flicks (a simulator reports no hitch metrics; a runner that does shows them in the full table).
    ("Scroll", re.compile(r"scroll")),
    ("Memory peak", re.compile(r"physical_peak|peak physical")),
    ("CPU time", re.compile(r"cpu time")),
]


def load_metrics(result):
    """The tests with metrics, from `xcresulttool` (a JSON array of {testIdentifier, testRuns: [{device, metrics: [...]}]})."""
    try:
        raw = subprocess.run(
            ["xcrun", "xcresulttool", "get", "test-results", "metrics", "--path", str(result)],
            check=True, capture_output=True, text=True,
        ).stdout
    except subprocess.CalledProcessError as error:
        sys.exit("xcresulttool failed: %s" % error.stderr.strip())
    tests = {}
    for entry in json.loads(raw):
        # A test that was run again after a failure has several runs on the device: the last one is the one that counts.
        runs = [run for run in entry.get("testRuns", []) if run.get("metrics")]
        if not runs:
            continue
        name = re.sub(r"\(\)$", "", entry["testIdentifier"])
        metrics = {}
        for metric in runs[-1]["metrics"]:
            values = [float(v) for v in metric.get("measurements", [])]
            if not values:
                continue
            mean = sum(values) / len(values)
            deviation = math.sqrt(sum((v - mean) ** 2 for v in values) / (len(values) - 1)) if len(values) > 1 else 0.0
            metrics[metric.get("identifier") or metric["displayName"]] = {
                "name": metric["displayName"],
                "unit": metric["unitOfMeasurement"],
                "measurements": values,
                "mean": mean,
                "min": min(values),
                "max": max(values),
                "rsd_percent": (deviation / abs(mean) * 100) if mean else 0.0,
            }
        if metrics:
            tests[name] = {"device": runs[-1].get("device", {}).get("deviceName", ""), "metrics": metrics}
    return tests


def scaled(value, unit):
    """A value in a unit a reader takes in at a glance: kB as MB, kI/kC (thousands) as millions."""
    if unit == "kB":
        return value / 1000, "MB"
    if unit in ("kI", "kC"):
        return value / 1000, "M" + unit[1:]
    return value, unit


def number(value):
    if value == 0:
        return "0"
    digits = 3 - int(math.floor(math.log10(abs(value)))) - 1
    return f"{value:.{max(digits, 0)}f}"


def cell(metric, previous):
    value, unit = scaled(metric["mean"], metric["unit"])
    text = f"{number(value)} {unit}"
    if previous and previous["mean"]:
        change = (metric["mean"] - previous["mean"]) / abs(previous["mean"]) * 100
        text += f" ({change:+.0f}%)"
    return text


def find(metrics, pattern):
    for identifier, metric in metrics.items():
        if pattern.search((identifier + " " + metric["name"]).lower()):
            return identifier, metric
    return None, None


def summary(tests, meta, previous):
    before = (previous or {}).get("tests", {})
    lines = ["### Performance baselines", ""]
    lines.append(
        "%s simulator, iOS %s, %s build, commit `%s`. Simulator timings are noisy: read the trend over nights, not one value." % (
            meta.get("device", "?"), meta.get("ios", "?"), meta.get("configuration", "?"), meta.get("commit", "?")[:9]))
    if previous:
        lines.append("")
        lines.append("Percentages are the change of the mean against `%s` (%s)." % (
            previous.get("meta", {}).get("commit", "?")[:9], previous.get("meta", {}).get("date", "?")))
    lines += ["", "| Test | " + " | ".join(title for title, _ in HEADLINE) + " |", "| --- |" + " --- |" * len(HEADLINE)]
    for name in sorted(tests):
        cells = []
        for _, pattern in HEADLINE:
            identifier, metric = find(tests[name]["metrics"], pattern)
            cells.append(cell(metric, before.get(name, {}).get("metrics", {}).get(identifier)) if metric else "–")
        lines.append("| `%s` | %s |" % (name.split("/")[-1], " | ".join(cells)))
    lines += ["", "<details><summary>Every metric (mean, min–max, relative standard deviation over the iterations)</summary>", "",
              "| Test | Metric | Mean | Min–max | RSD | n |", "| --- | --- | ---: | ---: | ---: | ---: |"]
    for name in sorted(tests):
        for identifier, metric in sorted(tests[name]["metrics"].items(), key=lambda item: item[1]["name"]):
            old = before.get(name, {}).get("metrics", {}).get(identifier)
            low, unit = scaled(metric["min"], metric["unit"])
            high, _ = scaled(metric["max"], metric["unit"])
            lines.append("| `%s` | %s | %s | %s–%s %s | %.0f%% | %d |" % (
                name.split("/")[-1], metric["name"], cell(metric, old), number(low), number(high), unit,
                metric["rsd_percent"], len(metric["measurements"])))
    lines += ["", "</details>", ""]
    return "\n".join(lines)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("result", type=Path)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--previous", type=Path)
    parser.add_argument("--meta", action="append", default=[], metavar="KEY=VALUE")
    args = parser.parse_args()

    meta = {"date": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")}
    for item in args.meta:
        key, _, value = item.partition("=")
        meta[key] = value
    previous = None
    if args.previous and args.previous.is_file():
        try:
            previous = json.loads(args.previous.read_text())
        except json.JSONDecodeError:
            print("ignoring an unreadable %s" % args.previous, file=sys.stderr)

    tests = load_metrics(args.result)
    args.out.mkdir(parents=True, exist_ok=True)
    if not tests:
        (args.out / "summary.md").write_text("### Performance baselines\n\nNo measurement in the result bundle: the tests did not run.\n")
        sys.exit("no performance measurements in %s" % args.result)
    (args.out / "metrics.json").write_text(json.dumps({"schema": 1, "meta": meta, "tests": tests}, indent=2, sort_keys=True) + "\n")
    (args.out / "summary.md").write_text(summary(tests, meta, previous))


if __name__ == "__main__":
    main()
