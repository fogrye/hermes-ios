#!/usr/bin/env python3
"""Prints a Markdown line-coverage table from raw reports; informational, never fails on a number.

  coverage-summary.py app <xccov-report.json>        # `xcrun xccov view --report --only-targets --json`
  coverage-summary.py packages <dir of <Package>.json>  # `swift test --show-codecov-path` JSON, one per package

Test targets and third-party code (WebRTC) are left out: they would only dilute or distort the numbers.
"""
import json
import pathlib
import sys


def excluded(name):
    lowered = name.lower()
    return lowered.endswith((".xctest", ".xctest.app")) or "tests" in lowered or "webrtc" in lowered


def table(title, rows):
    print(f"### {title}\n")
    print("| Target | Lines | Covered | Coverage |")
    print("| --- | ---: | ---: | ---: |")
    for name, covered, total in sorted(rows):
        percent = f"{100 * covered / total:.1f}%" if total else "n/a"
        print(f"| {name} | {total} | {covered} | {percent} |")
    print()


def app(path):
    report = json.loads(pathlib.Path(path).read_text())
    # Xcode 27 prints a top-level array; older versions wrapped it in {"targets": [...]}.
    targets = report if isinstance(report, list) else report.get("targets", [])
    # Package targets report 0 executable lines here (their coverage is in the packages table): leave them out.
    rows = [
        (t["name"], t["coveredLines"], t["executableLines"])
        for t in targets
        if t["executableLines"] > 0 and not excluded(t["name"])
    ]
    table("App coverage (HermesTests, iOS 27.2)", rows)


def packages(directory):
    rows = []
    for report in sorted(pathlib.Path(directory).glob("*.json")):
        loaded = json.loads(report.read_text())
        # The directory may also hold app.json (a list): only llvm-cov exports are package reports.
        if not isinstance(loaded, dict) or "data" not in loaded:
            continue
        covered = total = 0
        for data in loaded["data"]:
            for file in data.get("files", []):
                name = file["filename"]
                # Only the package's own sources: not its tests, nor checked-out dependencies under .build.
                if "/Sources/" not in name or "/.build/" in name or "webrtc" in name.lower():
                    continue
                lines = file["summary"]["lines"]
                covered += lines["covered"]
                total += lines["count"]
        rows.append((report.stem, covered, total))
    table("Package coverage", rows)


if __name__ == "__main__":
    if len(sys.argv) != 3 or sys.argv[1] not in ("app", "packages"):
        sys.exit(__doc__)
    {"app": app, "packages": packages}[sys.argv[1]](sys.argv[2])
