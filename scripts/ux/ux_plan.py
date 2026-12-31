#!/usr/bin/env python3
"""The UX lab's scenarios, how long each takes on a CI runner, and how a selection is split over parallel jobs.

    scripts/ux/ux_plan.py list [--only A,B/testC]               # the scenarios (Suite/testName), one per line; default all
    scripts/ux/ux_plan.py shards --only A,B/testC [--exclude D] [--minutes 12] [--max 4]
                                                                # the job matrix ("include" list) as one line of JSON

The scenarios are read from the test sources, so a new suite or scenario runs without being listed anywhere. The durations
(`durations.json` next to this file, seconds, medians of CI runs) only balance the shards: a scenario without one counts as
an average one. `quarantine.json` names the scenarios a CI runner cannot drive reliably, each with a reason: they are never
deleted, a pull request leaves them out, and the nightly run still runs them, reported apart and without failing it.
`pull_request.json` is the small set a pull request that can change the app runs, one per main path; everything else is nightly.
"""
import argparse
import glob
import json
import math
import os
import re

HERE = os.path.dirname(os.path.abspath(__file__))
TESTS = os.path.join(os.path.dirname(os.path.dirname(HERE)), "Tests", "HermesUXLabTests")
SUITE = re.compile(r"^(?:final\s+)?class\s+(UX\w+Tests)\b", re.M)
TEST = re.compile(r"^\s*func\s+(test\w+)\s*\(", re.M)
DEFAULT_SECONDS = 130


def load(name):
    with open(os.path.join(HERE, name)) as handle:
        return json.load(handle)


def scenarios():
    """Every `Suite/testName`, in source order."""
    found = []
    for path in sorted(glob.glob(os.path.join(TESTS, "*.swift"))):
        with open(path) as handle:
            text = handle.read()
        suite = SUITE.search(text)
        if suite:
            found += ["%s/%s" % (suite.group(1), test) for test in TEST.findall(text)]
    return found


def key(suite, scenario):
    """The `Suite/testName` of a result (`result.json` holds the scenario without `test`, first letter lower-cased)."""
    return "%s/test%s" % (suite, scenario[:1].upper() + scenario[1:])


def expand(only, exclude=()):
    """The scenarios `only` names (suites or `Suite/testName`; empty: all), without the excluded ones."""
    every = scenarios()
    chosen = []
    for item in only or sorted({name.split("/")[0] for name in every}):
        matches = [name for name in every if name == item or name.split("/")[0] == item]
        if not matches:
            raise SystemExit("no UX lab suite or scenario is called %s" % item)
        chosen += [name for name in matches if name not in chosen]
    return [name for name in chosen if name not in exclude]


def pull_request(edited=(), most_edited=5):
    """The scenarios a pull request runs: the small set, and the ones it edits itself (`Suite/testName`). A change that edits
    more than `most_edited` runs the small set only. Returns them and the edited ones that were left to the nightly run."""
    chosen = expand(load("pull_request.json"), load("quarantine.json"))
    extra = [name for name in expand(sorted(edited), load("quarantine.json")) if name not in chosen] if edited else []
    return (chosen, extra) if len(extra) > most_edited else (chosen + extra, [])


def shards(names, minutes=12, most=4):
    """Splits `names` into as many shards as keep each near `minutes`, at most `most`: longest first, to the emptiest one."""
    seconds = load("durations.json")
    cost = {name: seconds.get(name, DEFAULT_SECONDS) for name in names}
    count = max(1, min(most, len(names), math.ceil(sum(cost.values()) / (minutes * 60.0))))
    bins = [[0, []] for _ in range(count)]
    for name in sorted(names, key=lambda n: (-cost[n], n)):
        target = min(bins, key=lambda b: b[0])
        target[0] += cost[name]
        target[1].append(name)
    return [{"name": "%d-of-%d" % (index, count), "only": ",".join(sorted(names_)), "minutes": round(total / 60.0)}
            for index, (total, names_) in enumerate(bins, 1) if names_]


def split(text):
    return [item for item in (text or "").split(",") if item]


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="cmd", required=True)
    names = sub.add_parser("list")
    names.add_argument("--only", default="")
    cut = sub.add_parser("shards")
    cut.add_argument("--only", default="")
    cut.add_argument("--exclude", default="")
    cut.add_argument("--minutes", type=float, default=12)
    cut.add_argument("--max", type=int, default=4)
    args = parser.parse_args()
    if args.cmd == "list":
        print("\n".join(expand(split(args.only))))
    else:
        print(json.dumps(shards(expand(split(args.only), set(split(args.exclude))), args.minutes, args.max)))


if __name__ == "__main__":
    main()
