#!/usr/bin/env python3
"""Decides what a CI run tests, from the files a change touches.

    scripts/ci/plan.py --base <rev> [--head <rev>]   # the files changed between the merge base of <base> and <head> (HEAD)
    scripts/ci/plan.py --full                        # everything (no base, a new branch, CI itself changed)

Prints `key=value` lines for $GITHUB_OUTPUT and writes a Markdown summary to --summary (default: stderr):

    lint       true when SwiftLint has anything to look at
    packages   the SwiftPM packages to test: the changed ones and every package that depends on them (space-separated)
    app        HermesTests suites to run: "all", "none" or suite names (space-separated)
    ux         UX lab suites for recorded evidence (comma-separated, for `scripts/ux-lab.sh --only`), or empty
    ship       true when the app binary's inputs changed (the TestFlight workflow builds only then)
    watch      true when the Apple Watch app's inputs changed (Watch, WatchWidgets, HermesWatchKit or a package it uses):
               CI builds the HermesWatch scheme (the watch app has no simulator tests or UX lab suites)

A path nothing below knows widens the plan (every package, every HermesTests suite and the UX lab subset) rather than
skipping it. The tables map a feature folder to the HermesTests folders and UX lab suites that cover it; extend them when
a feature or a suite is added.
"""

import argparse
import glob
import os
import re
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

# App/Features/<name>: (Tests/HermesTests folders, UX lab suites).
FEATURES = {
    "Agents": (["Agents"], ["UXListTests"]),
    "Artifacts": (["Artifacts"], ["UXContentTests"]),
    "Bots": (["Bots", "Rooms"], ["UXGroupTests", "UXBotChatCacheTests"]),
    "Chat": (["Chat"], ["UXSendTests", "UXNavTests", "UXContentTests", "UXHeaderTests"]),
    "Chats": (["Chats"], ["UXListTests", "UXSearchTests"]),
    "Composer": (["Composer"], ["UXSendTests", "UXAttachmentTests"]),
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
    "Voice": (["Voice"], ["UXVoiceTests"]),
    # The iPhone's side of the Apple Watch hand-off (WatchConnectivity): no screen and no simulator test.
    "Watch": ([], []),
}

# Packages/<name>: the UX lab suites that exercise it through the app.
PACKAGE_UX = {
    "HermesCore": ["UXSubsetTests"],
    "HermesNetworking": ["UXServerTests", "UXSecondClientTests"],
    "HermesChat": ["UXSendTests", "UXServerTests"],
    "HermesMarkdown": ["UXContentTests"],
    "HermesMedia": ["UXAttachmentTests", "UXVoiceTests"],
    "HermesVoice": ["UXVoiceTests"],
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


def classify(plan, path, closure):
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
        suite = parts[-1][:-len(".swift")] if path.endswith(".swift") else ""
        plan.ux.add(suite if suite.endswith("Tests") else BROAD_UX[0])
        return
    if path in ("Tests/HermesAuditUITests/AuditCase.swift", "Tests/HermesAuditUITests/AuditChatHelpers.swift",
                "Tests/HermesUITests/Support/UITestSupport.swift") or parts[0] == "scripts" and (
                    path == "scripts/ux-lab.sh" or parts[1] in ("ux", "mock")):
        plan.ux.update(BROAD_UX)
        return
    if parts[:2] in (["Tests", "HermesAuditUITests"], ["Tests", "HermesUITests"], ["Tests", "HermesPerfTests"]) or path in (
            "scripts/landscape-audit.sh", "scripts/landscape-contact-sheet.py", "scripts/perf.sh"):
        # The audit and the performance baselines run nightly, the live UI flows against a live dashboard: not per change.
        plan.reasons.append("%s: covered by the nightly run only" % path)
        return
    plan.full("unknown path %s" % path)


def changed(base, head):
    merge_base = subprocess.run(["git", "merge-base", base, head], cwd=ROOT, capture_output=True, text=True)
    if merge_base.returncode != 0:
        return None
    out = subprocess.run(["git", "diff", "--name-only", "--no-renames", merge_base.stdout.strip(), head], cwd=ROOT,
                         check=True, capture_output=True, text=True).stdout
    return [line for line in out.splitlines() if line]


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
            files = found
            closure = dependents()
            for path in files:
                classify(plan, path, closure)

    if plan.app_all:
        app = "all"
    elif plan.app_dirs or plan.app_files:
        app = " ".join(app_suites(plan)) or "all"
    else:
        app = "none"

    outputs = {
        "lint": str(plan.lint).lower(),
        "packages": " ".join(sorted(plan.packages)),
        "app": app,
        "ux": ",".join(sorted(plan.ux)),
        "ship": str(plan.ship).lower(),
        "watch": str(plan.watch).lower(),
    }
    for key, value in outputs.items():
        print("%s=%s" % (key, value))

    lines = ["### Test plan", "", "%d changed file(s)." % len(files), "", "| What | Runs |", "|---|---|"]
    lines.append("| SwiftLint | %s |" % ("yes" if plan.lint else "no"))
    lines.append("| Packages | %s |" % (outputs["packages"] or "none"))
    lines.append("| HermesTests | %s |" % app)
    lines.append("| UX lab evidence | %s |" % (outputs["ux"].replace(",", " ") or "none"))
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
