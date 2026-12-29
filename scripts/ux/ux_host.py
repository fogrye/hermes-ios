#!/usr/bin/env python3
"""Host side of the UX lab (scripts/ux-lab.sh).

The XCUITest runner lives inside the simulator and cannot start processes, so everything that needs the Mac goes through a
file bridge in a control folder: a scenario writes `req-<id>.json` (`{"op": …}`), this daemon runs it and writes
`resp-<id>.json` (`{"ok": bool, "out": str, "code": int}`).

    ux_host.py serve   --ctl DIR --out DIR --udid U --stack scripts/mock/audit-stack.sh --server URL
    ux_host.py report  --out DIR                    # writes report.md; exit 1 when the run is red (see `verdict_of`)
    ux_host.py again   --out DIR --tag TAG          # sets the scenarios without a PASS aside as first attempts and prints them

Ops:
    stack ARGS…          scripts/mock/audit-stack.sh ARGS (dash-stop, dash-start, dash-restart, server-kill, server-restart,
                         rotate-secret, restore-secret, mock-stop, mock-start, mock-restart, status)
    client ARGS…         scripts/ux/ux_client.py ARGS against the stack's dashboard (the second device); "async": true returns at once
    token                the dashboard's deployment token
    sim ARGS…            xcrun simctl ARGS with the lab's udid substituted for `$UDID` (ui, openurl, push, …)
    mark-start DIR       scenario start: the video starts, the log window opens
    mark-end DIR         scenario end: the video stops, the app log of the window is cut, crash reports of the window are listed
    ping                 liveness

`serve` also streams the app's os_log (`log stream`) for the whole run into <out>/app-stream.log and cuts it per scenario: the
app's own subsystem at every level, and errors and faults of everything else in the process. UX_LOG=all streams every system
framework's debug lines too: 1.5 GB in a CI run, 90 % of it UserDefaults, XCTest and CFBundle chatter. UX_VIDEO=off records no videos,
UX_VIDEO=again only those of second attempts.
"""
import argparse
import datetime
import glob
import json
import os
import re
import signal
import subprocess
import sys
import threading
import time

import ux_plan

HERE = os.path.dirname(os.path.abspath(__file__))


class Host:
    def __init__(self, args):
        self.ctl, self.out, self.udid = args.ctl, args.out, args.udid
        self.stack, self.server = args.stack, args.server
        self.videos = {}
        self.current = None
        self.t0 = {}
        self.log_path = os.path.join(self.out, "app-stream.log")
        self.lock = threading.Lock()
        self.stream = None

    # MARK: helpers
    def run(self, argv, timeout=120, env=None):
        try:
            done = subprocess.run(argv, capture_output=True, text=True, timeout=timeout, env=env)
            return {"ok": done.returncode == 0, "out": (done.stdout + done.stderr).strip(), "code": done.returncode}
        except subprocess.TimeoutExpired as error:
            return {"ok": False, "out": "timed out after %ss: %s" % (timeout, (error.stdout or b"")[:2000]), "code": -9}

    def token(self):
        return subprocess.run([self.stack, "token"], capture_output=True, text=True).stdout.strip()

    # MARK: ops
    def op(self, req):
        kind = req.get("op")
        args = req.get("args", [])
        if kind == "ping":
            return {"ok": True, "out": "pong", "code": 0}
        if kind == "token":
            return {"ok": True, "out": self.token(), "code": 0}
        if kind == "stack":
            return self.run([self.stack] + args, timeout=req.get("timeout", 180))
        if kind == "client":
            env = dict(os.environ, UX_SERVER=self.server, UX_TOKEN=self.token())
            argv = [sys.executable, os.path.join(HERE, "ux_client.py")] + args
            if req.get("async"):
                subprocess.Popen(argv, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                return {"ok": True, "out": "started", "code": 0}
            return self.run(argv, timeout=req.get("timeout", 150), env=env)
        if kind == "sim":
            scratch = os.environ.get("AUDIT_SCRATCH", "")
            fixed = [self.udid if a == "$UDID" else a.replace("$SCRATCH", scratch) for a in args]
            return self.run(["xcrun", "simctl"] + fixed, timeout=req.get("timeout", 60))
        if kind == "mark-start":
            return self.mark_start(req["dir"], req.get("video", True))
        if kind == "mark-end":
            return self.mark_end(req["dir"])
        return {"ok": False, "out": "unknown op %r" % kind, "code": 2}

    @staticmethod
    def records(directory):
        mode = os.environ.get("UX_VIDEO", "on")
        return mode == "on" or (mode == "again" and os.path.isdir(directory + FIRST))

    def mark_start(self, directory, video):
        os.makedirs(directory, exist_ok=True)
        with self.lock:
            self.t0[directory] = (time.time(), self.log_size())
            self.current = directory
            if video and self.records(directory):
                path = os.path.join(directory, "video.mp4")
                if os.path.exists(path):
                    os.remove(path)
                self.videos[directory] = subprocess.Popen(
                    ["xcrun", "simctl", "io", self.udid, "recordVideo", "--codec=h264", "--force", path],
                    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        return {"ok": True, "out": "started", "code": 0}

    def mark_end(self, directory):
        t1 = time.time()
        with self.lock:
            t0, offset = self.t0.pop(directory, (t1 - 60, 0))
            proc = self.videos.pop(directory, None)
        if proc:
            proc.send_signal(signal.SIGINT)
            try:
                proc.wait(timeout=20)
            except subprocess.TimeoutExpired:
                proc.kill()
        time.sleep(0.6)  # the log stream lags the app by a moment
        crashes = self.crashes_between(t0, t1)
        lines = self.slice_log(offset, t0, t1 + 0.6)
        with open(os.path.join(directory, "app.log"), "w") as handle:
            handle.write("\n".join(lines) + "\n")
        interesting = [l for l in lines if re.search(r"\b(E|F)f?\s+Hermes|\[(error|fault)\]|Fatal|fault", l, re.I)]
        with open(os.path.join(directory, "app-errors.log"), "w") as handle:
            handle.write("\n".join(interesting) + "\n")
        return {"ok": True, "out": json.dumps({"crashes": crashes, "log_lines": len(lines), "error_lines": len(interesting)}), "code": 0}

    def crashes_between(self, t0, t1):
        found = []
        for pattern in ("~/Library/Logs/DiagnosticReports/Hermes*.ips", "~/Library/Logs/DiagnosticReports/Hermes*.crash",
                        "~/Library/Logs/DiagnosticReports/Retired/Hermes*.ips"):
            for path in glob.glob(os.path.expanduser(pattern)):
                if t0 - 2 <= os.path.getmtime(path) <= t1 + 30:
                    found.append(path)
        return found

    TIME = re.compile(r"^(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\.\d+)")

    def log_size(self):
        return os.path.getsize(self.log_path) if os.path.exists(self.log_path) else 0

    def slice_log(self, offset, t0, t1):
        """The stream's lines between two times, read from where the stream ended when the scenario started (not from its
        beginning: the stream only grows, so that made every scenario slower than the one before it)."""
        if not os.path.exists(self.log_path):
            return []
        lo = datetime.datetime.fromtimestamp(t0).strftime("%Y-%m-%d %H:%M:%S.%f")
        hi = datetime.datetime.fromtimestamp(t1).strftime("%Y-%m-%d %H:%M:%S.%f")
        out, keep = [], False
        with open(self.log_path, "rb") as handle:
            handle.seek(offset)
            for raw in handle:
                line = raw.decode(errors="replace")
                match = self.TIME.match(line)
                if match:
                    stamp = match.group(1).ljust(26, "0")
                    keep = lo <= stamp <= hi
                if keep:
                    out.append(line.rstrip("\n"))
        return out

    # MARK: loop
    def start_stream(self):
        handle = open(self.log_path, "a", buffering=1)
        predicate = 'process == "Hermes"'
        # At the debug level the system's log daemon handles every debug line of every process, whatever the predicate drops later.
        level = "debug" if os.environ.get("UX_LOG") in ("all", "debug") else "info"
        if os.environ.get("UX_LOG") != "all":
            predicate += ' AND (subsystem BEGINSWITH "xyz.kuvshynov" OR messageType == error OR messageType == fault)'
        self.stream = subprocess.Popen(
            ["xcrun", "simctl", "spawn", self.udid, "log", "stream", "--level", level, "--style", "compact",
             "--predicate", predicate], stdout=handle, stderr=subprocess.DEVNULL)

    def handle(self, path):
        try:
            with open(path) as handle:
                req = json.load(handle)
        except (OSError, ValueError):
            return False  # half written: next sweep
        os.remove(path)
        ident = os.path.basename(path)[len("req-"):-len(".json")]

        def work():
            try:
                reply = self.op(req)
            except Exception as error:  # noqa: BLE001 - the bridge must answer whatever happened
                reply = {"ok": False, "out": "host error: %r" % error, "code": 1}
            if req.get("op") not in ("ping", "mark-start", "mark-end") and self.current:
                with open(os.path.join(self.current, "bridge.log"), "a") as log:
                    log.write("%s %s -> %s\n" % (time.strftime("%H:%M:%S"), json.dumps({k: v for k, v in req.items() if k != "timeout"})[:300], json.dumps(reply)[:600]))
            tmp = os.path.join(self.ctl, "resp-%s.tmp" % ident)
            with open(tmp, "w") as handle:
                json.dump(reply, handle)
            os.replace(tmp, os.path.join(self.ctl, "resp-%s.json" % ident))

        threading.Thread(target=work, daemon=True).start()
        return True

    def serve(self):
        os.makedirs(self.ctl, exist_ok=True)
        self.start_stream()
        stop = {"flag": False}
        signal.signal(signal.SIGTERM, lambda *_: stop.update(flag=True))
        signal.signal(signal.SIGINT, lambda *_: stop.update(flag=True))
        print("ux_host: serving", self.ctl, flush=True)
        try:
            while not stop["flag"]:
                for path in sorted(glob.glob(os.path.join(self.ctl, "req-*.json"))):
                    self.handle(path)
                time.sleep(0.1)
        finally:
            if self.stream:
                self.stream.terminate()
            for proc in self.videos.values():
                proc.send_signal(signal.SIGINT)


# MARK: report

FIRST = ".attempt-1"  # the folder suffix of a scenario's first attempt, once it has been given a second one
SEVERITY = {"FAIL": 0, "ERROR": 1, "MISSING": 1, "QUARANTINED": 2, "FLAKY": 3, "PASS": 4, "SKIP": 5}


def verdict_of(first, last, quarantined):
    """One verdict for a scenario from its attempts (`first` is None when it ran once).

    A FAIL is the app breaking an invariant: one is enough, whatever another attempt says. An ERROR is the harness failing to
    drive the scenario, which gets one more attempt: FLAKY when that one passes (reported, not red), ERROR when it does not
    (red: nobody checked the app). A quarantined scenario is reported with what it did and never turns the run red."""
    attempts = [status for status in (first, last) if status]
    if "FAIL" in attempts:
        status = "FAIL"
    elif last == "PASS" and first:
        status = "FLAKY"
    else:
        status = last or "MISSING"
    return "QUARANTINED" if quarantined and status not in ("PASS", "SKIP") else status


def load_results(run_dir):
    """The scenarios of a run: each one's last result, with its first attempt and its verdict; a scenario that was asked for
    (`expected-*.txt`) and left no result (the runner died, the job ran out of time) is MISSING."""
    quarantine = ux_plan.load("quarantine.json")
    found = {}
    for path in sorted(glob.glob(os.path.join(run_dir, "*", "*", "*", "result.json"))):
        try:
            with open(path) as handle:
                result = json.load(handle)
        except (OSError, ValueError):
            continue
        result["_dir"] = os.path.dirname(path)
        name = ux_plan.key(result["suite"], result["scenario"])
        slot = "first" if result["_dir"].endswith(FIRST) else "last"
        found.setdefault((result["tag"], name), {})[slot] = result
    for path in sorted(glob.glob(os.path.join(run_dir, "*", "expected-*.txt"))):
        with open(path) as handle:
            for name in handle.read().split():
                found.setdefault((os.path.basename(os.path.dirname(path)), name), {})
    results = []
    for (tag, name), slots in sorted(found.items()):
        first, last = slots.get("first"), slots.get("last")
        shown = last or first or {"scenario": name.split("/test")[-1], "findings": [], "_dir": ""}
        status = verdict_of((first or {}).get("status"), (last or {}).get("status"), name in quarantine)
        results.append(dict(shown, tag=tag, name=name, status=status, first=first, last=last, quarantine=quarantine.get(name)))
    return results


def again(run_dir, tag):
    """Sets aside every scenario of `tag` that did not pass (or never reported) and prints them for a second attempt."""
    for r in load_results(run_dir):
        if r["tag"] != tag or r["first"] or (r["last"] or {}).get("status") in ("PASS", "SKIP"):
            continue
        suite, test = r["name"].split("/")
        scenario = test[len("test"):]
        first = os.path.join(run_dir, tag, suite, scenario[:1].lower() + scenario[1:]) + FIRST
        if r["last"]:
            os.rename(r["_dir"], first)
        else:
            os.makedirs(first, exist_ok=True)
            with open(os.path.join(first, "result.json"), "w") as handle:
                json.dump({"suite": suite, "scenario": scenario[:1].lower() + scenario[1:], "tag": tag, "status": "MISSING",
                           "findings": [], "seconds": 0}, handle)
        print(r["name"])


def rel(run_dir, path):
    return os.path.relpath(path, run_dir)


def findings_of(result):
    return "; ".join("%s: %s" % (f["invariant"], f["detail"].replace("|", "/")) for f in (result or {}).get("findings", []))


def remarks(r):
    """What the reader has to know about a verdict: the findings, what the first attempt did, why it is quarantined."""
    parts = [findings_of(r["last"])]
    if r["first"]:
        parts.append("first attempt %s%s" % (r["first"]["status"], ": " + findings_of(r["first"]) if r["first"].get("findings") else ""))
        parts.append("second attempt %s" % (r["last"]["status"] if r["last"] else "left no result"))
    if r["status"] == "MISSING":
        parts.append("the scenario left no result (the runner died or ran out of time)")
    if r["status"] == "QUARANTINED":
        parts.append("quarantined since %(since)s: %(reason)s" % r["quarantine"])
    return "; ".join(part for part in parts if part)[:900]


def report(run_dir):
    """Writes report.md; True when nothing in the run is red."""
    results = load_results(run_dir)
    lines = ["# UX lab report: %s" % os.path.basename(run_dir.rstrip("/")), ""]
    tags = sorted({r["tag"] for r in results})
    lines.append("Generated %s. Devices: %s." % (datetime.datetime.now().strftime("%Y-%m-%d %H:%M"), ", ".join(tags) or "none"))
    lines.append("")
    columns = ("PASS", "FLAKY", "FAIL", "ERROR", "MISSING", "QUARANTINED", "SKIP")
    lines += ["| Device | %s |" % " | ".join(columns), "|---" * (len(columns) + 1) + "|"]
    for tag in tags:
        lines.append("| %s | %s |" % (tag, " | ".join(str(sum(r["tag"] == tag and r["status"] == c for r in results)) for c in columns)))
    lines.append("")
    lines.append("PASS: every invariant held. FLAKY: the harness could not drive the first attempt, the second passed. FAIL (red): the app "
                 "broke an invariant in at least one attempt. ERROR (red): the harness could not drive the scenario twice, so nobody checked "
                 "the app. MISSING (red): no result. QUARANTINED: known not to be drivable on this runner, see the reason. SKIP: not "
                 "applicable on this device.")
    lines.append("")
    for tag in tags:
        lines += ["## %s" % tag, "", "| Scenario | Result | Seconds | Remarks | Evidence |", "|---|---|---|---|---|"]
        for r in sorted((r for r in results if r["tag"] == tag), key=lambda r: (SEVERITY.get(r["status"], 9), r["name"])):
            d = r["_dir"]
            evidence = []
            for name in ("before.png", "after.png", "video.mp4", "tree.txt", "app.log", "bridge.log", "result.json"):
                if d and os.path.exists(os.path.join(d, name)):
                    evidence.append("[%s](%s)" % (name.split(".")[0], rel(run_dir, os.path.join(d, name))))
            for shot in sorted(glob.glob(os.path.join(d, "finding-*.png")))[:3] if d else []:
                evidence.append("[%s](%s)" % (os.path.basename(shot)[:-4], rel(run_dir, shot)))
            lines.append("| %s | %s | %d | %s | %s |" % (r["name"], r["status"], r.get("seconds", 0), remarks(r) or "-", " ".join(evidence)))
        lines.append("")
    path = os.path.join(run_dir, "report.md")
    with open(path, "w") as handle:
        handle.write("\n".join(lines))
    print(path)
    red = [r for r in results if r["status"] in ("FAIL", "ERROR", "MISSING")]
    for r in red:
        print("%s %s: %s" % (r["status"], r["name"], remarks(r)))
    return bool(results) and not red


def main():
    parser = argparse.ArgumentParser()
    sub = parser.add_subparsers(dest="cmd", required=True)
    serve = sub.add_parser("serve")
    serve.add_argument("--ctl", required=True)
    serve.add_argument("--out", required=True)
    serve.add_argument("--udid", required=True)
    serve.add_argument("--stack", required=True)
    serve.add_argument("--server", required=True)
    rep = sub.add_parser("report")
    rep.add_argument("--out", required=True)
    second = sub.add_parser("again")
    second.add_argument("--out", required=True)
    second.add_argument("--tag", required=True)
    args = parser.parse_args()
    if args.cmd == "serve":
        Host(args).serve()
    elif args.cmd == "again":
        again(args.out, args.tag)
    elif not report(args.out):
        sys.exit(1)


if __name__ == "__main__":
    main()
