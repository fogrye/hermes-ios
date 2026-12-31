#!/usr/bin/env python3
"""Decides what a CI run tests, from the files a change touches.

    scripts/ci/plan.py --base <rev> [--head <rev>]   # the files changed between the merge base of <base> and <head> (HEAD)
    scripts/ci/plan.py --full                        # everything (no base, a new branch, CI itself changed)

Prints `key=value` lines for $GITHUB_OUTPUT and writes a Markdown summary to --summary (default: stderr):

    lint       true when SwiftLint has anything to look at
    packages   the SwiftPM packages to test: the changed ones and every package that depends on them (space-separated)
    app        HermesTests suites to run: "all", "none" or suite names (space-separated)
    app_shards the same selection split over parallel jobs (JSON list, scripts/ci/app_shards.py)
    ux         UX lab suites and scenarios for recorded evidence (comma-separated, for `scripts/ux-lab.sh --only`), or empty
    ux_shards  the same selection split over parallel jobs (JSON list, scripts/ux/ux_plan.py), without the quarantined ones
    ship       true when the app binary's inputs changed (the TestFlight workflow builds only then)
    watch      true when the Apple Watch app's inputs changed (Watch, WatchWidgets, HermesWatchKit or a package it uses):
               CI builds the HermesWatch scheme (the watch app has no simulator tests or UX lab suites)

A path nothing below knows widens the plan (every package, every HermesTests suite and the UX lab subset) rather than
skipping it. The tables map a feature folder to the HermesTests folders and UX lab suites that cover it; extend them when
a feature or a suite is added.
"""

import argparse
import glob
import json
import os
import re
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.join(ROOT, "scripts", "ux"))
import app_shards  # noqa: E402
import ux_plan  # noqa: E402

# App/Features/<name>: (Tests/HermesTests folders, UX lab suites).
FEATURES = {
    "Agents": (["Agents"], ["UXListTests"]),
    "Artifacts": (["Artifacts"], ["UXContentTests"]),
    "Bots": (["Bots", "Rooms"], ["UXGroupTests", "UXBotChatCacheTests"]),
    "Chat": (["Chat"], ["UXSendTests", "UXNavTests", "UXContentTests", "UXHeaderTests"]),
    "Chats": (["Chats"], ["UXListTests", "UXSearchTests"]),
    "Composer": (["Composer"], ["UXSendTests", "UXAttachmentTests", "UXDictationTests"]),
    "Files": (["Files"], ["UXAttachmentTests"]),
    "Keyboard": (["Composer"], ["UXSendTests"]),
    "LiveActivity": (["LiveActivity"], []),
    "Login": (["Login"], ["UXServerTests"]),
    "Memory": (["Memory"], []),
    "Model": (["Model"], ["UXHeaderTests", "UXNavTests"]),
    "Notifications": (["Notifications"], []),
    "Projects": (["Projects"], ["UXListTests", "UXSearchTests"]),
    "Scheduled": (["Cron"], []),
    "Settings": (["Settings"], ["UXLifecycleTests"]),
    "Share": (["Share"], []),
    "Shell": (["Shell"], ["UXLifecycleTests", "UXNavTests"]),
    "Voice": (["Voice"], ["UXVoiceTests", "UXDictationTests"]),
    # The iPhone's side of the Apple Watch hand-off (WatchConnectivity): no screen and no simulator test.
    "Watch": ([], []),
}

# Packages/<name>: the UX lab suites that exercise it through the app.
PACKAGE_UX = {
    "HermesCore": ["UXSubsetTests"],
    "HermesNetworking": ["UXServerTests", "UXSecondClientTests"],
    "HermesChat": ["UXSendTests", "UXServerTests"],
    "HermesMarkdown": ["UXContentTests"],
    "HermesMedia": ["UXAttachmentTests", "UXVoiceTests", "UXDictationTests"],
    "HermesVoice": ["UXVoiceTests", "UXDictationTests"],
    "HermesShare": [],
    # The iPhone only uses it to hand the account to the Watch; the watch app itself is built (see `watch`).
    "HermesWatchKit": [],
}

# The Apple Watch app and its complications, and the package that holds their logic.
WATCH_PACKAGE = "HermesWatchKit"

# The layout-sensitive scenarios in both orientations: the evidence for a change that reaches every screen.
BROAD_UX = ["UXSubsetTests"]

# Never part of the app or its tests.
INERT = re.compile(r"(^|/)[^/]*\.md$|^LICENSE$|^Design/|^\.githooks/|^\.gitignore$|^Config/ExportOptions\.plist$"
                   r"|^scripts/(release|clean|render-icon)\.sh$")
# The app binary's inputs (what TestFlight ships).
SHIPPED = re.compile(r"^(App|Widgets|ShareExtension|Watch|WatchWidgets|Packages|Config)/|^project\.yml$")
TEST_TYPE = re.compile(r"^(?:@[\w.]+(?:\([^)\n]*\))?\s+)*(?:final\s+)?(?:struct|class)\s+(\w+Tests)\b", re.M)


class Plan:
    def __init__(self):
        self.lint = False
        self.packages = set()
        self.app_all = False
        self.app_dirs = set()
        self.app_files = set()
        self.ux = set()
        self.ship = False
        self.watch = False
        self.reasons = []

    def full(self, why):
        self.lint = self.app_all = self.watch = True
        self.packages.update(packages())
        self.ux.update(BROAD_UX)
        self.reasons.append("everything: %s" % why)


def packages():
    return sorted(os.path.basename(os.path.dirname(p)) for p in glob.glob(os.path.join(ROOT, "Packages/*/Package.swift")))


def dependents():
    """package -> the packages that depend on it, directly or not."""
    direct = {}
    for name in packages():
        with open(os.path.join(ROOT, "Packages", name, "Package.swift")) as handle:
            for dep in re.findall(r'\.package\(\s*path:\s*"\.\./(\w+)"', handle.read()):
                direct.setdefault(dep, set()).add(name)
    closure = {}
    for name in packages():
        seen, todo = set(), [name]
        while todo:
            for parent in direct.get(todo.pop(), ()):
                if parent not in seen:
                    seen.add(parent)
                    todo.append(parent)
        closure[name] = seen
    return closure


def suites_in(paths):
    names = set()
    for path in paths:
        if not path.endswith(".swift") or not os.path.isfile(path):
            continue
        with open(path) as handle:
            text = handle.read()
        if "@Test" in text or "XCTestCase" in text:
            names.update(TEST_TYPE.findall(text))
    return names


def app_suites(plan):
    files = set(os.path.join(ROOT, f) for f in plan.app_files)
    for folder in plan.app_dirs:
        files.update(glob.glob(os.path.join(ROOT, "Tests/HermesTests", folder, "**/*.swift"), recursive=True))
    return sorted(suites_in(files))


def changed_scenarios(path, base, head):
    """The scenarios of a UX lab suite a change touches: the edited `test…` methods, or the whole suite when anything outside
    them (a helper) changed. A deleted suite: none."""
    suite = os.path.basename(path)[:-len(".swift")]
    if not os.path.isfile(os.path.join(ROOT, path)):
        return []
    with open(os.path.join(ROOT, path)) as handle:
        lines = handle.read().splitlines()
    owner, current = {}, None  # line number -> the scenario whose body holds it
    for number, line in enumerate(lines, 1):
        start = re.match(r"    func (\w+)\s*\(", line)
        if start:
            current = start.group(1) if start.group(1).startswith("test") else None
        owner[number] = current
        if line == "    }":
            current = None
    diff = subprocess.run(["git", "diff", "-U0", "--no-renames", base, head, "--", path], cwd=ROOT, check=True, capture_output=True,
                          text=True).stdout
    touched = set()
    for start, count in re.findall(r"^@@ -\S+ \+(\d+)(?:,(\d+))? @@", diff, re.M):
        first, length = int(start), int(count or 1)
        for number in range(first, first + max(length, 1)):
            if length and not lines[number - 1].strip():
                continue  # a blank line between two methods belongs to neither
            touched.add(owner.get(number))
    return [suite] if None in touched else ["%s/%s" % (suite, name) for name in sorted(touched)]


def classify(plan, path, closure, base, head):
    parts = path.split("/")
    if INERT.search(path):
        return
    if path.endswith(".swift") or path in (".swiftlint.yml", "scripts/lint.sh"):
        plan.lint = True
    if SHIPPED.search(path):
        plan.ship = True
    if path in (".swiftlint.yml", "scripts/lint.sh"):
        return
    if path.startswith(".github/") or path.startswith("scripts/ci/") or path == "scripts/test.sh":
        plan.full("CI changed (%s)" % path)
        return
    if parts[0] == "Packages" and len(parts) > 2:
        name = parts[1]
        plan.packages.add(name)
        plan.packages.update(closure.get(name, ()))
        if name == WATCH_PACKAGE or WATCH_PACKAGE in closure.get(name, ()):
            plan.watch = True
        plan.app_all = True
        plan.ux.update(PACKAGE_UX.get(name, BROAD_UX))
        return
    if parts[:2] == ["App", "Features"] and len(parts) > 3:
        if parts[2] in FEATURES:
            folders, ux = FEATURES[parts[2]]
            plan.app_dirs.update(folders)
            plan.ux.update(ux)
            return
        plan.app_all = True
        plan.ux.update(BROAD_UX)
        plan.reasons.append("unmapped feature %s: every HermesTests suite" % parts[2])
        return
    if parts[0] == "App" or path == "project.yml" or parts[0] == "Config":
        plan.app_all = True
        plan.watch = plan.watch or parts[0] != "App"
        plan.ux.update(BROAD_UX)
        return
    if parts[0] in ("Watch", "WatchWidgets"):
        plan.watch = True
        return
    if parts[0] == "Widgets":
        plan.app_dirs.add("LiveActivity")
        return
    if parts[0] == "ShareExtension":
        plan.app_dirs.add("Share")
        return
    if parts[:2] == ["Tests", "HermesTests"]:
        if len(parts) == 3:
            plan.app_files.add(path)
        elif parts[2] in ("Support", "Fixtures"):
            plan.app_all = True
        else:
            plan.app_dirs.add(parts[2])
        return
    if parts[:2] == ["Tests", "HermesUXLabTests"]:
        plan.ux.update(changed_scenarios(path, base, head) if path.endswith("Tests.swift") else BROAD_UX)
        return
    if path in ("Tests/HermesAuditUITests/AuditCase.swift", "Tests/HermesAuditUITests/AuditChatHelpers.swift",
                "Tests/HermesUITests/Support/UITestSupport.swift") or parts[0] == "scripts" and (
                    path == "scripts/ux-lab.sh" or parts[1] in ("ux", "mock")):
        plan.ux.update(BROAD_UX)
        return
    if parts[:2] in (["Tests", "HermesAuditUITests"], ["Tests", "HermesUITests"], ["Tests", "HermesPerfTests"]) or path in (
            "scripts/landscape-audit.sh", "scripts/landscape-contact-sheet.py", "scripts/perf.sh"):
        # The audit and the performance baselines run nightly, the live UI flows against a live dashboard: not per change.
        # Not every audit class is in the nightly (nightly.yml names the ones that are).
        plan.reasons.append("%s: not run per change (nightly at most)" % path)
        return
    plan.full("unknown path %s" % path)


def changed(base, head):
    """The merge base of the two revisions and the files changed since; `None` when they share no history here."""
    merge_base = subprocess.run(["git", "merge-base", base, head], cwd=ROOT, capture_output=True, text=True)
    if merge_base.returncode != 0:
        return None
    since = merge_base.stdout.strip()
    out = subprocess.run(["git", "diff", "--name-only", "--no-renames", since, head], cwd=ROOT, check=True, capture_output=True,
                         text=True).stdout
    return since, [line for line in out.splitlines() if line]


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--base")
    parser.add_argument("--head", default="HEAD")
    parser.add_argument("--full", action="store_true")
    parser.add_argument("--summary")
    args = parser.parse_args()

    plan = Plan()
    files = []
    if args.full or not args.base or set(args.base) == {"0"}:
        plan.full("requested" if args.full else "no base revision")
        plan.ship = True
    else:
        found = changed(args.base, args.head)
        if found is None:
            plan.full("%s is not in this clone's history" % args.base)
            plan.ship = True
        else:
            since, files = found
            closure = dependents()
            for path in files:
                classify(plan, path, closure, since, args.head)

    if plan.app_all:
        app = "all"
    elif plan.app_dirs or plan.app_files:
        app = " ".join(app_suites(plan)) or "all"
    else:
        app = "none"

    if app == "all":
        selected = sorted(suites_in(glob.glob(os.path.join(ROOT, "Tests/HermesTests", "**/*.swift"), recursive=True)))
    else:
        selected = [] if app == "none" else app.split()
    scenarios = ux_plan.expand(sorted(plan.ux), ux_plan.load("quarantine.json")) if plan.ux else []
    shards = ux_plan.shards(scenarios) if scenarios else []
    outputs = {
        "lint": str(plan.lint).lower(),
        "packages": " ".join(sorted(plan.packages)),
        "app": app,
        "app_shards": json.dumps(app_shards.shards(selected, everything=app == "all")),
        "ux": ",".join(sorted(plan.ux)) if scenarios else "",
        "ux_shards": json.dumps(shards),
        "ship": str(plan.ship).lower(),
        "watch": str(plan.watch).lower(),
    }
    for key, value in outputs.items():
        print("%s=%s" % (key, value))

    lines = ["### Test plan", "", "%d changed file(s)." % len(files), "", "| What | Runs |", "|---|---|"]
    lines.append("| SwiftLint | %s |" % ("yes" if plan.lint else "no"))
    lines.append("| Packages | %s |" % (outputs["packages"] or "none"))
    lines.append("| HermesTests | %s, in %d job(s) |" % (app, len(json.loads(outputs["app_shards"]))))
    lines.append("| UX lab evidence | %s |" % (outputs["ux"].replace(",", " ") or "none"))
    if shards:
        lines.append("| UX lab scenarios | %d in %d job(s), about %d min each |" % (len(scenarios), len(shards), max(s["minutes"] for s in shards)))
    lines.append("| Watch app build | %s |" % ("yes" if plan.watch else "no"))
    lines.append("| TestFlight inputs changed | %s |" % ("yes" if plan.ship else "no"))
    if plan.reasons:
        lines += [""] + ["- %s" % reason for reason in plan.reasons]
    text = "\n".join(lines) + "\n"
    if args.summary:
        with open(args.summary, "a") as handle:
            handle.write(text)
    else:
        sys.stderr.write(text)


if __name__ == "__main__":
    main()
