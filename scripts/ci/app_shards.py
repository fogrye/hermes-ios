#!/usr/bin/env python3
"""HermesTests over parallel jobs: how the suites are split (used by plan.py) and the proof that none was lost.

    scripts/ci/app_shards.py ran <result bundle>...                       # the tests those runs reported, one a line
    scripts/ci/app_shards.py check <enumerated.json> <ran.txt>... [--suites A B]

The split is balanced by `test-durations.json` (seconds per suite on a CI runner). When the whole target runs, the last
shard is "everything the others do not name" (`-skip-testing`), so a new suite, or one the sources are misread about, runs
without being listed anywhere. `check` compares what the built bundle holds (`xcodebuild -enumerate-tests`) with what the
shards' result bundles report, and fails on any test that no shard ran.
"""

import argparse
import json
import math
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
TARGET = "HermesTests"
DEFAULT_SECONDS = 1.0
# A shard costs its runner a few minutes of simulator start, so fewer seconds of tests than this are not worth a second one.
MIN_SECONDS = 240.0


def shards(suites, everything, most=2):
    """The job matrix: [{name, only, skip}], `only` and `skip` being space-separated suite names. `suites` are the ones to
    run; with `everything` the last shard takes all but what the others name."""
    with open(os.path.join(HERE, "test-durations.json")) as handle:
        seconds = json.load(handle)
    cost = {name: seconds.get(name, DEFAULT_SECONDS) for name in suites}
    if not cost:
        return []
    count = max(1, min(most, len(cost), math.ceil(sum(cost.values()) / MIN_SECONDS)))
    bins = [[0.0, []] for _ in range(count)]
    for name in sorted(cost, key=lambda n: (-cost[n], n)):
        target = min(bins, key=lambda b: b[0])
        target[0] += cost[name]
        target[1].append(name)
    matrix = []
    for index, (_, names) in enumerate(bins, 1):
        only, skip = " ".join(sorted(names)), ""
        if everything and index == count:
            only, skip = "", " ".join(sorted(name for _, others in bins[:-1] for name in others))
        matrix.append({"name": "%d-of-%d" % (index, count), "only": only, "skip": skip})
    return matrix


def cases(node):
    if node.get("nodeType") == "Test Case":
        yield node["nodeIdentifier"]
    for child in node.get("children", []):
        yield from cases(child)


def ran(bundles):
    found = set()
    for bundle in bundles:
        out = subprocess.run(["xcrun", "xcresulttool", "get", "test-results", "tests", "--path", bundle, "--compact"],
                             check=True, capture_output=True, text=True).stdout
        for node in json.loads(out)["testNodes"]:
            found.update(cases(node))
    return sorted(found)


def enumerated(path):
    """The `Suite/test()` identifiers the built test bundle holds (disabled ones are not expected to run)."""
    with open(path) as handle:
        data = json.load(handle)
    if data.get("errors"):
        raise SystemExit("test enumeration failed: %s" % data["errors"])
    prefix = TARGET + "/"
    return {test["identifier"][len(prefix):] for value in data["values"] for test in value["enabledTests"]
            if test["identifier"].startswith(prefix)}


def check(listing, ran_files, suites):
    expected = enumerated(listing)
    if suites:
        expected = {name for name in expected if name.split("/")[0] in suites}
    if not expected:
        raise SystemExit("the enumeration holds no test: nothing can be proven")
    seen = set()
    for path in ran_files:
        with open(path) as handle:
            seen.update(line for line in handle.read().splitlines() if line)
    missing = sorted(expected - seen)
    if missing:
        for name in missing:
            print("::error title=Test not run::%s ran in no shard" % name)
        raise SystemExit("%d of %d tests ran in no shard" % (len(missing), len(expected)))
    print("all %d tests ran" % len(expected))


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="cmd", required=True)
    one = sub.add_parser("ran")
    one.add_argument("bundles", nargs="+")
    two = sub.add_parser("check")
    two.add_argument("enumerated")
    two.add_argument("ran", nargs="+")
    two.add_argument("--suites", nargs="*", default=[])
    args = parser.parse_args()
    if args.cmd == "ran":
        print("\n".join(ran(args.bundles)))
    else:
        check(args.enumerated, args.ran, set(args.suites))


if __name__ == "__main__":
    sys.exit(main())
