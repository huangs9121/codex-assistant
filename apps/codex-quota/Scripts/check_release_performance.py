#!/usr/bin/env python3
"""Exercise the exact, extracted release candidate on a logged-in Mac. No replay mode."""

import argparse
import contextlib
import hashlib
import json
import math
import os
from pathlib import Path
import plistlib
import select
import subprocess
import tempfile
import time
import zipfile

import release_metrics as metrics

SECONDS = 72
BASELINE = Path(__file__).with_name("release_baseline.json")
APP = Path("Contents/MacOS/CodexQuotaApp")
HELPER = Path("Contents/Library/LaunchServices/CodexQuotaSleepHelper")


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def digest(path):
    with path.open("rb") as source:
        h = hashlib.sha256()
        for block in iter(lambda: source.read(1024 * 1024), b""):
            h.update(block)
        return h.hexdigest()


def verify_package(archive, app, report):
    with zipfile.ZipFile(archive) as package:
        files = [f.filename for f in package.infolist() if not f.is_dir()]
        actual = sorted(str(p.relative_to(app.parent)) for p in app.rglob("*") if p.is_file())
        require(sorted(files) == actual, "Candidate files differ from archive")
        for name in files:
            path = app.parent / name
            require(not path.is_symlink() and path.read_bytes() == package.read(name), "Binary mismatch: " + name)
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    require(info["CFBundleShortVersionString"] == report["version"] and
            info["CFBundleVersion"] == report["build"], "Candidate version/build mismatch")
    report.update(archive_sha256=digest(archive), app_sha256=digest(app / APP), helper_sha256=digest(app / HELPER))


def power():
    state = plistlib.loads(subprocess.check_output(["/usr/sbin/ioreg", "-n", "Root", "-d1", "-a"]))
    require(state.get("IOConsoleLocked") is False and any(
        u.get("kCGSSessionOnConsoleKey") and u.get("kCGSSessionUserIDKey") == os.getuid()
        for u in state["IOConsoleUsers"]), "Unlock the Mac and run in the active desktop session")
    line = subprocess.check_output(["/usr/bin/pmset", "-g", "batt"], text=True).splitlines()[0]
    for mode in ("AC Power", "Battery Power"):
        if mode in line:
            return mode
    raise RuntimeError("Cannot identify power source")


@contextlib.contextmanager
def process(path, root, phase):
    helper = phase == "idle"
    env = dict(os.environ)
    if helper:
        env["TMPDIR"] = str(root)
    with subprocess.Popen([path, "--check-release-" + phase], cwd=root, env=env,
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE, bufsize=0) as proc:
        try:
            expect(proc, "idle-tick" if helper else "launched")
            require(Path(metrics.path_for(proc.pid)).resolve() == path.resolve(), "Wrong running executable")
            yield proc
        finally:
            if proc.poll() is None:
                if helper:
                    proc.terminate()
                else:
                    proc.stdin.write(b"stop\n")
                try:
                    proc.wait(timeout=6)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    raise RuntimeError("Probe did not stop")
            require(proc.returncode == 0, f"{phase} exited {proc.returncode}")


def event(proc, timeout=32):
    require(select.select([proc.stdout], [], [], timeout)[0], "Missing probe event")
    line = proc.stdout.readline(128).decode().strip()
    require(line and not line.startswith("failed-"), "Probe stopped or failed: " + line)
    return line


def expect(proc, name):
    received = event(proc)
    require(received == name, f"Expected {name}, got {received}")


def drain(proc):
    events = []
    while select.select([proc.stdout], [], [], 0)[0]:
        events.append(event(proc))
        require(len(events) <= 100, "Excessive refreshes")
    return events


def scan(proc, index):
    start = time.monotonic()
    proc.stdin.write(f"scan-{index}\n".encode())
    expect(proc, f"scanned-{index}")
    return (time.monotonic() - start) * 1000


def exercise(app, root, report):
    log = root / ".codex/sessions/rollout-release.jsonl"
    log.parent.mkdir(parents=True)
    checkpoint = root / "Library/Caches/local.openclaw.codexquota/SessionScan/cursors-v1"
    noise = b'{"type":"response_item","image":"' + b"A" * (1024 * 1024) + b'"}\n'
    with log.open("xb") as f:
        f.write(b'{"type":"session_meta","payload":{"id":"fixture","originator":"codex_work_desktop"}}\n')
        f.write(b'{"payload":{"type":"task_started","turn_id":"one","started_at":1000000}}\n')
        for _ in range(16):
            f.write(noise)
    report["fixture_bytes"] = log.stat().st_size
    start = time.monotonic()
    with process(app / APP, root, "cold") as cold:
        scan(cold, 0)
        report["cold_ms"] = 1000 * (time.monotonic() - start)
        require(0 < checkpoint.stat().st_size < 65536, "Cold scan left no usable cursor")
        stamp = checkpoint.stat()
    start = time.monotonic()
    with process(app / APP, root, "warm") as warm:
        report["warm_scan_ms"] = scan(warm, 0)
        report["warm_ms"] = 1000 * (time.monotonic() - start)
        report["append_ms"] = []
        for index in range(1, 4):
            with log.open("ab") as f:
                f.write(noise)
                if index == 3:
                    f.write(b'{"timestamp":"2026-12-27T00:00:00Z","payload":{"type":"task_complete","turn_id":"one"}}\n')
            report["append_ms"].append(scan(warm, index))
        report["ui_cycle_ms"] = []
        for _ in range(2):
            line = event(warm)
            require(line.startswith("cycle-"), "Incomplete settings/popover cycle")
            report["ui_cycle_ms"].append(int(line[6:]))
        expect(warm, "ready")
        with process(app / HELPER, root, "idle") as helper:
            children = metrics.children(warm.pid)
            require(len(children) == 1 and Path(metrics.path_for(children[0])).name == "codex",
                    "Expected one persistent Codex CLI child")
            pids = {"app": warm.pid, "helper": helper.pid, "codex": children[0]}
            report["paths"] = {role: metrics.path_for(pid) for role, pid in pids.items()}
            print("Measuring 72s of idle time after two settings and menu cycles...", flush=True)
            try:
                report["metrics"] = metrics.sample(pids, SECONDS)
            except RuntimeError:
                if select.select([warm.stdout], [], [], 0)[0]:
                    report["events_before_exit"] = warm.stdout.read(4096).decode().splitlines()
                raise
            events, ticks = drain(warm), drain(helper)
            require(sorted(events) == sorted(["scan-tick", "quota-tick"] * 4),
                    f"Incomplete or excessive refreshes: {events}")
            require(36 <= len(ticks) <= 40 and set(ticks) == {"idle-tick"}, "Abnormal helper cadence")
            report.update(scan_ticks=4, quota_ticks=4, helper_ticks=len(ticks))
            require(metrics.children(warm.pid) == children, "CLI child changed")
        end = checkpoint.stat()
        require((stamp.st_ino, stamp.st_mtime_ns) == (end.st_ino, end.st_mtime_ns),
                "Warm scan or small append rewrote the cursor")


# Strict upper bounds. Disk counters cover the full 72 s, not bytes per second.
# CLI budgets allow periodic SQLite checkpoints. The idle app and helper should
# not touch a log or lease on every refresh, even for writes too small to hit disk.
BUDGETS = {
    "app": dict(cpu_pct=2, power_mw=50, wakeups_per_sec=5, rss_median_bytes=150_000_000,
                footprint_median_bytes=150_000_000, logical_write_bytes=1_000_000,
                disk_read_bytes=8_000_000, disk_write_bytes=2_000_000, write_intervals=4, fork_count=4),
    "codex": dict(cpu_pct=2, power_mw=50, wakeups_per_sec=15, rss_median_bytes=250_000_000,
                  footprint_median_bytes=200_000_000, logical_write_bytes=8_000_000,
                  disk_read_bytes=32_000_000, disk_write_bytes=24_000_000, write_intervals=25, fork_count=4),
    "helper": dict(cpu_pct=0.5, power_mw=8, wakeups_per_sec=2, rss_median_bytes=40_000_000,
                   footprint_median_bytes=25_000_000, logical_write_bytes=64_000,
                   disk_read_bytes=1_000_000, disk_write_bytes=128_000, write_intervals=2, fork_count=1),
}
COMMON = dict(rss_growth_bytes=12_000_000, footprint_growth_bytes=8_000_000, child_cpu_pct=0.5,
              idle_wakeups_per_sec=3, rss_peak_bytes=350_000_000, footprint_peak_bytes=300_000_000)
# Detect large changes well below the absolute budgets. A near-zero reference
# needs an additive noise allowance; comparing percentages alone is misleading.
ALLOWANCE = dict(cpu_pct=0.35, power_mw=10, wakeups_per_sec=1.5, rss_median_bytes=20_000_000,
                 footprint_median_bytes=10_000_000, disk_read_bytes=2_000_000,
                 disk_write_bytes=1_000_000, logical_write_bytes=500_000)


def valid_number(x):
    return type(x) in (int, float) and math.isfinite(x) and x >= 0


def assess(report, previous):
    require(report["power"] == previous["power"] and report["fixture_bytes"] == previous["fixture_bytes"],
            "Baseline power source or scenario differs")
    for name in ("cold_ms", "warm_ms", "warm_scan_ms"):
        require(valid_number(report[name]) and 0 < report[name] < (250 if name == "warm_scan_ms" else 3000),
                f"Slow or missing stage: {name}")
    for key, length, maximum in (("ui_cycle_ms", 2, 5000), ("append_ms", 3, 250)):
        require(len(report[key]) == length and all(valid_number(t) and 0 < t < maximum for t in report[key]),
                f"Missing or stalled {key}")
    require(report["scan_ticks"] == report["quota_ticks"] == 4 and 36 <= report["helper_ticks"] <= 40,
            "Missing or excessive refreshes")
    failures = []
    report["baseline_changes"] = {}
    for role, caps in BUDGETS.items():
        row = report["metrics"][role]
        limits = {**COMMON, **caps}
        for key in [*limits, "seconds", "samples", "forks_per_sec", "pid"]:
            require(valid_number(row[key]), f"Missing or invalid {role}.{key}")
        require(SECONDS <= row["seconds"] < SECONDS + 0.5 and row["samples"] == SECONDS + 1,
                f"Incomplete measurements for {role}")
        require(0 < row["rss_median_bytes"] <= row["rss_peak_bytes"] and
                0 < row["footprint_median_bytes"] <= row["footprint_peak_bytes"], "Missing memory counters")
        changes = report["baseline_changes"][role] = {}
        for key, maximum in limits.items():
            value = row[key]
            if value >= maximum:
                failures.append(f"{role}.{key} {value:.3f} >= {maximum}")
            if key in ALLOWANCE:
                old = previous["metrics"][role][key]
                require(valid_number(old), "Invalid baseline " + key)
                changes[key] = round(value - old, 4)
                tolerance = ALLOWANCE[key]
                if role == "codex" and key in ("disk_read_bytes", "disk_write_bytes", "logical_write_bytes"):
                    tolerance = 20_000_000 if key != "logical_write_bytes" else 3_000_000
                if value > old + max(old * 0.5, tolerance):
                    failures.append(f"{role}.{key} regression {old:.3f} -> {value:.3f}")
    require(not failures, " | ".join(failures))


def latest_release():
    for i in range(3):
        try:
            response = subprocess.check_output(
                ["gh", "api", "repos/huangs9121/codex-assistant/releases/latest"], timeout=30)
            release = json.loads(response)
            archive, = [a for a in release["assets"] if a["name"] == "Codex.Quota-arm64.zip"]
            return release["tag_name"], archive["digest"]
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired):
            if i == 2:
                raise
            time.sleep(2 ** i)


def baseline(output, version):
    tag, checksum = latest_release()
    # The last pre-gate release had no measurement entry point. Use the same
    # scenarios on its local, energy-fixed build once, never for a later version.
    if tag == "v1.6.2" and version == "1.6.3":
        reference = json.loads(BASELINE.read_text())
        require(reference["public_digest"] == checksum, "Unexpected bootstrap release")
    else:
        require(tag.startswith("v") and all(part.isdecimal() for part in tag[1:].split(".")),
                "Invalid previous release")
        path = output / f"release-performance-{tag}.json"
        reference = json.loads(path.read_text())
        require("sha256:" + reference["archive_sha256"] == checksum, "Wrong previous release archive")
    require("v" + reference["version"] == tag and reference["status"] == "PASS",
            "Need the last published version's passing report")
    return reference


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("archive", "app", "report"):
        parser.add_argument("--" + name, type=Path, required=True)
    for name in ("version", "build", "commit"):
        parser.add_argument("--" + name, required=True)
    args = parser.parse_args()
    report = dict(status="FAIL", version=args.version, build=args.build, commit=args.commit,
                  started=time.strftime("%Y-%m-%dT%H:%M:%S%z"))
    try:
        app = args.app.resolve(strict=True)
        verify_package(args.archive, app, report)
        previous = baseline(args.archive.resolve().parent, args.version)
        report["reference"] = {k: previous[k] for k in ("version", "build", "archive_sha256")}
        report["power"] = power()
        require(report["power"] == previous["power"], "Use the same power source as the reference run")
        with tempfile.TemporaryDirectory(prefix="quota-release-") as root:
            exercise(app, Path(root), report)
        require(report["power"] == power(), "Power source changed")
        require(digest(args.archive) == report["archive_sha256"] and digest(app / APP) == report["app_sha256"]
                and digest(app / HELPER) == report["helper_sha256"], "Candidate changed during test")
        assess(report, previous)
        report["status"] = "PASS"
    except Exception as error:
        report["error"] = str(error)
        print("Release blocked:", error, flush=True)
    finally:
        args.report.write_text(json.dumps(report, indent=2, ensure_ascii=False, allow_nan=False) + "\n")
    return int(report["status"] != "PASS")


if __name__ == "__main__":
    raise SystemExit(main())
