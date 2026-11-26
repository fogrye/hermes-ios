#!/usr/bin/env python3
"""Host side of the UX lab (scripts/ux-lab.sh).

The XCUITest runner lives inside the simulator and cannot start processes, so everything that needs the Mac goes through a
file bridge in a control folder: a scenario writes `req-<id>.json` (`{"op": …}`), this daemon runs it and writes
`resp-<id>.json` (`{"ok": bool, "out": str, "code": int}`).

    ux_host.py serve   --ctl DIR --out DIR --udid U --stack scripts/mock/audit-stack.sh --server URL
    ux_host.py report  --out DIR [--run NAME]

Ops:
    stack ARGS…          scripts/mock/audit-stack.sh ARGS (dash-stop, dash-start, dash-restart, server-kill, server-restart,
                         rotate-secret, restore-secret, mock-stop, mock-start, mock-restart, status)
    client ARGS…         scripts/ux/ux_client.py ARGS against the stack's dashboard (the second device); "async": true returns at once
    token                the dashboard's deployment token
    sim ARGS…            xcrun simctl ARGS with the lab's udid substituted for `$UDID` (ui, openurl, push, …)
    mark-start DIR       scenario start: the video starts, the log window opens
    mark-end DIR         scenario end: the video stops, the app log of the window is cut, crash reports of the window are listed
    ping                 liveness

`serve` also streams the app's os_log (`log stream`) for the whole run into <out>/app-stream.log and cuts it per scenario.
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

HERE = os.path.dirname(os.path.abspath(__file__))


class Host:
    def __init__(self, args):
        self.ctl, self.out, self.udid = args.ctl, args.out, args.udid
        self.stack, self.server = args.stack, args.server
        self.videos = {}
        self.current = None
        self.t0 = {}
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

    def mark_start(self, directory, video):
        os.makedirs(directory, exist_ok=True)
        with self.lock:
            self.t0[directory] = time.time()
            self.current = directory
            if video:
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
            t0 = self.t0.pop(directory, t1 - 60)
            proc = self.videos.pop(directory, None)
        if proc:
            proc.send_signal(signal.SIGINT)
            try:
                proc.wait(timeout=20)
            except subprocess.TimeoutExpired:
                proc.kill()
        time.sleep(0.6)  # the log stream lags the app by a moment
        crashes = self.crashes_between(t0, t1)
        lines = self.slice_log(t0, t1 + 0.6)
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

    def slice_log(self, t0, t1):
        path = os.path.join(self.out, "app-stream.log")
        if not os.path.exists(path):
            return []
        lo = datetime.datetime.fromtimestamp(t0).strftime("%Y-%m-%d %H:%M:%S.%f")
        hi = datetime.datetime.fromtimestamp(t1).strftime("%Y-%m-%d %H:%M:%S.%f")
        out, keep = [], False
        with open(path, errors="replace") as handle:
            for line in handle:
                match = self.TIME.match(line)
                if match:
                    stamp = match.group(1).ljust(26, "0")
                    keep = lo <= stamp <= hi
                if keep:
                    out.append(line.rstrip("\n"))
        return out

    # MARK: loop
    def start_stream(self):
        handle = open(os.path.join(self.out, "app-stream.log"), "a", buffering=1)
        self.stream = subprocess.Popen(
            ["xcrun", "simctl", "spawn", self.udid, "log", "stream", "--level", "debug", "--style", "compact",
             "--predicate", 'process == "Hermes"'], stdout=handle, stderr=subprocess.DEVNULL)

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

SEVERITY = {"FAIL": 0, "ERROR": 1, "PASS": 2, "SKIP": 3}


def load_results(run_dir):
    results = []
    for path in sorted(glob.glob(os.path.join(run_dir, "*", "*", "*", "result.json"))):
        try:
            with open(path) as handle:
                result = json.load(handle)
        except (OSError, ValueError):
            continue
        result["_dir"] = os.path.dirname(path)
        results.append(result)
    return results


def rel(run_dir, path):
    return os.path.relpath(path, run_dir)


def report(run_dir):
    results = load_results(run_dir)
    lines = ["# UX lab report: %s" % os.path.basename(run_dir.rstrip("/")), ""]
    tags = sorted({r.get("tag", "?") for r in results})
    lines.append("Generated %s. Devices: %s." % (datetime.datetime.now().strftime("%Y-%m-%d %H:%M"), ", ".join(tags) or "none"))
    lines.append("")
    counts = {}
    for r in results:
        counts[(r.get("tag"), r.get("status"))] = counts.get((r.get("tag"), r.get("status")), 0) + 1
    lines += ["| Device | PASS | FAIL | ERROR | SKIP |", "|---|---|---|---|---|"]
    for tag in tags:
        lines.append("| %s | %d | %d | %d | %d |" % (tag, *[counts.get((tag, s), 0) for s in ("PASS", "FAIL", "ERROR", "SKIP")]))
    lines.append("")
    lines.append("PASS: every invariant held. FAIL: the app broke an invariant (a defect candidate, see Findings). ERROR: the harness "
                 "could not drive the scenario (not an app verdict). SKIP: not applicable on this device.")
    lines.append("")
    for tag in tags:
        lines += ["## %s" % tag, "", "| Scenario | Result | Findings | Evidence |", "|---|---|---|---|"]
        for r in sorted((r for r in results if r.get("tag") == tag), key=lambda r: (SEVERITY.get(r.get("status"), 9), r.get("scenario", ""))):
            d = r["_dir"]
            evidence = []
            for name in ("before.png", "after.png", "video.mp4", "tree.txt", "app.log", "bridge.log", "result.json"):
                if os.path.exists(os.path.join(d, name)):
                    evidence.append("[%s](%s)" % (name.split(".")[0], rel(run_dir, os.path.join(d, name))))
            for shot in sorted(glob.glob(os.path.join(d, "finding-*.png")))[:3]:
                evidence.append("[%s](%s)" % (os.path.basename(shot)[:-4], rel(run_dir, shot)))
            findings = "; ".join("%s: %s" % (f["invariant"], f["detail"].replace("|", "/")) for f in r.get("findings", []))[:700]
            lines.append("| %s | %s | %s | %s |" % (r.get("scenario"), r.get("status"), findings or "-", " ".join(evidence)))
        lines.append("")
    path = os.path.join(run_dir, "report.md")
    with open(path, "w") as handle:
        handle.write("\n".join(lines))
    print(path)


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
    args = parser.parse_args()
    if args.cmd == "serve":
        Host(args).serve()
    else:
        report(args.out)


if __name__ == "__main__":
    main()
