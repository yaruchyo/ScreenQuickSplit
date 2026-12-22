"""Passive macOS trace. Run python3 -B tools/performance_trace.py --duration 120.

For frame timing, quit the app first, then run:
open --env SQS_TRACE_FRAMES=1 '/Applications/Screen Quick Split.app'
Restart normally afterwards. Default collection excludes pixels and titles. For --power, authorize
sudo separately. Optional Instruments traces may contain sensitive system data.
"""

import argparse
import csv
import json
import os
import plistlib
import secrets
import statistics
import subprocess
import sys
import time
from collections import defaultdict
from datetime import datetime
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SUPPORT = Path.home() / "Library/Application Support"
HELPER = SUPPORT / "ScreenQuickSplit/helper.jsonl"
WATCH = {
    "ScreenQuickSplit",
    "ScreenQuickSplitHelper",
    "WindowServer",
    "Dock",
    "replayd",
    "kernel_task",
    "OBS",
    "zoom.us",
    "CptHost",
    "aomhost",
    "MSTeams",
    "Microsoft Teams ModuleHost",
}


def experiment_root(root: Path) -> Path:
    """Allow a worktree link only to this repository's primary evidence directory."""
    local = root / "build/experiments"
    if local.resolve() == local:
        return local
    if local.is_symlink() and not local.parent.is_symlink() and (root / ".git").is_file():
        common = subprocess.check_output(
            ["git", "-C", root, "rev-parse", "--path-format=absolute", "--git-common-dir"],
            text=True,
        ).strip()
        shared = Path(common).parent / "build/experiments"
        if shared.is_dir() and local.resolve() == shared:
            return shared
    raise ValueError("unexpected experiment root symlink")


def run(*args):
    try:
        return subprocess.check_output(args, stderr=subprocess.DEVNULL, timeout=4)
    except (OSError, subprocess.SubprocessError):
        return b""


def processes(text):
    result = defaultdict(float)
    for line in text.splitlines():
        fields = line.split(None, 1)
        if len(fields) != 2:
            continue
        cpu, path = fields
        name = path.rsplit("/", 1)[-1]
        if name in WATCH:
            result[name] += float(cpu)
    return {name: round(cpu, 2) for name, cpu in result.items()}


def process_sample():
    """Read process CPU and workload identities from the same snapshot."""
    snapshot = run("ps", "-axo", "pid=,%cpu=,rss=,comm=").decode(errors="replace")
    rss = defaultdict(int)
    found = {name: [] for name in ("zoom.us", "OBS", "replayd")}
    rows = []
    for line in snapshot.splitlines():
        fields = line.split(None, 1)
        if len(fields) != 2 or not fields[0].isdigit():
            continue
        pid, row = fields
        cpu, kib, path = row.split(None, 2)
        rows.append(f"{cpu} {path}")
        name = path.rsplit("/", 1)[-1]
        if name in WATCH:
            rss[name] += int(kib)
        if name in found:
            found[name].append(int(pid))
    metrics = processes("\n".join(rows))
    metrics.update({f"{name} RSS MiB": round(kib / 1024, 2) for name, kib in rss.items()})
    metrics.update(
        {
            f"Load average {minutes}m": value
            for minutes, value in zip((1, 5, 15), os.getloadavg(), strict=True)
        }
    )
    return metrics, {name: sorted(pids) for name, pids in found.items()}


class Tail:
    """Ignore earlier history and incomplete lines; handle replace and truncate."""

    def __init__(self, path, existing=True):
        self.path = path
        self.inode = None
        self.offset = 0
        if existing and path and path.exists():
            info = path.stat()
            self.inode, self.offset = info.st_ino, info.st_size

    def lines(self):
        if not self.path:
            return
        try:
            with self.path.open("rb") as f:
                info = os.fstat(f.fileno())
                if info.st_ino != self.inode or info.st_size < self.offset:
                    self.inode, self.offset = info.st_ino, 0
                f.seek(self.offset)
                for line in f:
                    if not line.endswith(b"\n"):
                        break
                    self.offset += len(line)
                    yield line.decode(errors="replace")
        except OSError:
            return


def frames(obj, start):
    """Rebase mach ticks (converted to seconds by the helper) to wall time."""
    if obj.get("event") != "frame-trace":
        return
    for number, sample in enumerate(obj["samples"], obj["first_frame"]):
        source, received, assigning, submitted, *extra = sample
        wall = obj["unix"] + (received - obj["anchor"])
        if wall >= start:
            row = {
                "unix": wall,
                "number": number,
                "display_id": obj["display_id"],
                "width": obj["width"],
                "helper_pid": obj["helper_pid"],
                "received": received,
                "source": source or None,
                # WindowServer display time can be later than callback receipt.
                "source_delta_ms": (received - source) * 1000 if source else None,
                "before_layer_ms": (assigning - received) * 1000,
                "layer_ms": (submitted - assigning) * 1000,
            }
            if extra:
                converted, surface_id, seed, used_image, *damage = extra
                if damage:
                    count, area = damage
                    row["damage"] = (
                        ("missing" if count == -1 else "malformed")
                        if count < 0
                        else ("empty" if area == 0 else "changed")
                    )
                    if count >= 0:
                        row.update(dirty_rects=int(count), dirty_area_sum=area)
                row.update(
                    conversion_ms=(converted - assigning) * 1000,
                    publication_ms=(submitted - converted) * 1000,
                    surface_id=int(surface_id),
                    surface_seed=int(seed),
                    used_image=bool(used_image),
                )
            yield row


def capture(line):
    try:
        obj = json.loads(line)
    except ValueError:
        return None
    if not isinstance(obj, dict) or obj.get("event") != "capture-timing":
        return None
    return {k: v for k, v in obj.items() if isinstance(v, (int, float)) or k == "time"}


def displays():
    raw = run(
        "osascript",
        "-l",
        "JavaScript",
        "-e",
        """ObjC.import('AppKit');
    var a=$.NSScreen.screens,r=[];for(var i=0;i<a.count;i++){
    var s=a.objectAtIndex(i),n=ObjC.unwrap(s.localizedName);
    r.push({role:n.startsWith('Screen Quick Split ')?n:'physical',frame:s.frame,
    maxHz:Number(s.maximumFramesPerSecond),scale:Number(s.backingScaleFactor)})}
    JSON.stringify(r)""",
    )
    return json.loads(raw or b"null")


def gpu():
    raw = run("ioreg", "-arc", "IOAccelerator")
    if not raw:
        return {}
    try:
        data = plistlib.loads(raw)
    except plistlib.InvalidFileException:
        return {}
    keys = ["Device Utilization %", "Renderer Utilization %", "Tiler Utilization %"]
    return {
        f"gpu{i} {k}": v
        for i, dev in enumerate(data)
        for k, v in dev.get("PerformanceStatistics", {}).items()
        if k in keys
    }


class SystemLoad:
    """Count only fresh noncharging AC readings. IORegistry can cache one for a minute."""

    def __init__(self):
        self.previous = None

    def sample(self, raw):
        previous, self.previous = self.previous, None
        try:
            device = plistlib.loads(raw)[0]
            data = device["PowerTelemetryData"]
            count = data["SystemLoadAccumulatorCount"]
            total = data["AccumulatedSystemLoad"]
            if device["ExternalConnected"] is not True or device["IsCharging"] is not False:
                return {}
            if data["BatteryPower"] != 0:
                return {}
            if any(type(x) is not int or x < 0 for x in (count, total)):
                return {}
        except (plistlib.InvalidFileException, IndexError, KeyError, TypeError):
            return {}
        # The initial cached interval can predate this workload. Only average
        # between two observed refreshes within the same uninterrupted AC run.
        self.previous = count, total, False
        if previous is None:
            return {}
        old_count, old_total, anchored = previous
        if (count, total) == (old_count, old_total):
            self.previous = previous
            return {}
        if count <= old_count or total <= old_total:
            return {}
        watts = (total - old_total) / (count - old_count) / 1000
        self.previous = count, total, True
        if not anchored or not 0 < watts < 500:
            return {}
        return {"SystemLoad estimate W": round(watts, 3)}


def io_samples(text):
    # The first numeric row is the average since boot, not this workload.
    first = True
    for line in text.splitlines():
        fields = line.split()
        if len(fields) != 9 or not fields[5].isdigit():
            continue
        if first:
            first = False
            continue
        yield {"System CPU %": 100 - int(fields[5]), "disk0 MB/s": float(fields[2])}


def start_optional(args, folder, meta):
    children = {}
    if args.system_load:
        with (folder / "iostat.txt").open("w") as output:
            children["iostat"] = subprocess.Popen(
                ["iostat", "-w", "1", "-c", str(args.duration + 1), "disk0"], stdout=output
            )
    if args.power:
        cmd = [
            "sudo",
            "-n",
            "/usr/bin/powermetrics",
            "--samplers",
            "cpu_power,gpu_power",
            "-i",
            "1000",
            "-n",
            str(args.duration),
            "-o",
            str(folder / "power.txt"),
        ]
        children["power"] = subprocess.Popen(cmd, stdout=subprocess.DEVNULL)
    if args.system_trace:
        if run("xcrun", "--find", "xctrace"):
            cmd = [
                "xcrun",
                "xctrace",
                "record",
                "--template",
                "System Trace",
                "--all-processes",
                "--time-limit",
                f"{args.duration}s",
                "--output",
                str(folder / "system.trace"),
            ]
            children["system_trace"] = subprocess.Popen(cmd, stdout=subprocess.DEVNULL)
        else:
            meta["system_trace"] = "unavailable: full Xcode required"
    return children


def report(folder, rows, events, meta):
    fields = sorted(set().union(*rows) - {"elapsed", "unix"})
    with (folder / "timeline.csv").open("w", newline="") as f:
        writer = csv.DictWriter(f, fieldnames=["elapsed", "unix", *fields])
        writer.writeheader()
        writer.writerows(rows)
    summary = {}
    for key in fields:
        values = [r[key] for r in rows if key in r]
        summary[key] = {
            "samples": len(values),
            "mean": round(statistics.mean(values), 3),
            "max": max(values),
        }
    lines = [
        "# Performance trace",
        f"{len(rows)} samples; {len(events)} helper intervals.",
        "Process CPU: % of one core, sampled while present. GPU utilization is device-wide.",
        "Gaps include idle time. Callback and layer timings do not measure panel latency.",
        "",
        "Metric | Samples | Mean | Maximum",
        "---|---:|---:|---:",
    ]
    lines.extend(f"{k}|{v['samples']}|{v['mean']}|{v['max']}" for k, v in summary.items())
    if any(key.startswith("gpu") and metric["max"] == 0 for key, metric in summary.items()):
        lines.extend(["", "All-zero GPU counters may be unavailable; do not infer zero load."])
    lines.extend(["", "## Capture intervals (may straddle trace boundaries)"])
    for did in sorted({e["display_id"] for e in events if "display_id" in e}):
        samples = [e for e in events if e.get("display_id") == did]
        frames = sum(e.get("complete_frames", 0) for e in samples)
        timed = sum(e.get("source_timestamp_samples", 0) for e in samples)
        peak = max(e.get("callback_maximum_ms", 0) for e in samples)
        lines.append(
            f"- Display {did}: {frames} complete, {timed} timed, peak callback {peak:.2f} ms"
        )
    lines.extend(
        [
            "",
            f"Detailed frames (PID:display): {meta['frame_counts']}. "
            f"Sequence breaks: {meta['sequence_breaks']}. Gaps spanning breaks excluded.",
        ]
    )
    lines.extend(["", "## Optional collectors", str(meta["collectors"])])
    if not meta.get("raw_only"):
        (folder / "REPORT.md").write_text("\n".join(lines) + "\n")
    (folder / "summary.json").write_text(json.dumps(dict(meta=meta, metrics=summary), indent=2))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--duration", type=int, default=120)
    parser.add_argument("--power", action="store_true", help="use preauthorized powermetrics")
    parser.add_argument(
        "--system-load",
        action="store_true",
        help="estimate MacBook system watts on noncharging AC between counter updates; "
        "allow at least 180 seconds for slow sensors",
    )
    parser.add_argument("--system-trace", action="store_true", help="Instruments system trace")
    parser.add_argument(
        "--require-zoom-obs",
        action="store_true",
        help="check Zoom, OBS and replayd PIDs; verify media separately",
    )
    parser.add_argument("--output", type=Path, help="new folder under build/experiments")
    parser.add_argument(
        "--report", action="store_true", help="also write an approved Markdown report"
    )
    args = parser.parse_args()
    if sys.platform != "darwin" or not 1 <= args.duration <= 3600:
        parser.error("requires macOS and a duration of 1–3600 seconds")
    required = None
    if args.require_zoom_obs:
        _, required = process_sample()
        missing = [name for name, pids in required.items() if not pids]
        if missing:
            parser.error("missing required processes: " + ", ".join(missing))
    os.umask(0o077)
    root = experiment_root(ROOT)
    root.mkdir(parents=True, exist_ok=True)
    if args.output:
        folder = args.output.resolve()
        if not folder.is_relative_to(root.resolve()) or folder.exists():
            parser.error("output must be a new folder under build/experiments")
        folder.mkdir(parents=True)
    else:
        folder = root / (datetime.now().strftime("%Y-%m-%d-trace-") + secrets.token_hex(4))
        folder.mkdir()
    meta = {
        "raw_only": not args.report,
        "displays_start": displays(),
        "thermal_start": run("pmset", "-g", "therm").decode(),
        "revision": run("git", "-C", str(ROOT), "rev-parse", "HEAD").decode().strip(),
        "collectors": {},
    }
    if required:
        meta["required_pids"] = required
    helper = Tail(HELPER)
    system_load = SystemLoad()
    rows, events = [], []
    previous = {}
    meta["frame_counts"] = {}
    meta["sequence_breaks"] = 0
    children = start_optional(args, folder, meta["collectors"])
    start = time.monotonic()
    meta["start"] = time.time()
    print(folder, flush=True)
    try:
        with (folder / "events.jsonl").open("w", buffering=1) as stream:
            while (elapsed := time.monotonic() - start) < args.duration:
                row = {"elapsed": round(elapsed, 4), "unix": time.time()}
                cpu, current = process_sample()
                if required and current != required:
                    meta["invalid_workload"] = {"elapsed": elapsed, "observed": current}
                    break
                row.update(cpu)
                row.update(gpu())
                if args.system_load:
                    row.update(system_load.sample(run("ioreg", "-arn", "AppleSmartBattery")))
                rows.append(row)
                print(json.dumps({"sample": row}), file=stream)
                for line in helper.lines():
                    if '"frame-trace"' in line:
                        try:
                            for frame in frames(json.loads(line), meta["start"]):
                                key = f"{frame['helper_pid']}:{frame['display_id']}"
                                counts = meta["frame_counts"]
                                counts[key] = counts.get(key, 0) + 1
                                prior = previous.get(key)
                                if prior:
                                    if prior["number"] + 1 == frame["number"]:
                                        frame["gap_ms"] = 1000 * (
                                            frame["received"] - prior["received"]
                                        )
                                    else:
                                        meta["sequence_breaks"] += 1
                                previous[key] = frame
                                print(json.dumps({"frame": frame}), file=stream)
                        except (KeyError, TypeError, ValueError, AttributeError):
                            meta["malformed_batches"] = meta.get("malformed_batches", 0) + 1
                    elif event := capture(line):
                        events.append(event)
                        print(json.dumps({"unix": time.time(), "capture": event}), file=stream)
                time.sleep(max(0, start + min(int(elapsed) + 1, args.duration) - time.monotonic()))
    except KeyboardInterrupt:
        meta["interrupted"] = True
    finally:
        meta["end"] = time.time()
        if args.system_load:
            count = sum("SystemLoad estimate W" in row for row in rows)
            meta["collectors"]["system_load"] = (
                f"{count} fresh readings in {len(rows)} polls; AC estimate, not CPU+GPU power"
            )
        if required and ("invalid_workload" in meta or meta.get("interrupted")):
            for child in children.values():
                if child.poll() is None:
                    child.terminate()
        for name, p in children.items():
            try:
                code = p.wait(timeout=10)
                meta["collectors"][name] = (
                    "completed" if code == 0 else f"unavailable (exit {code})"
                )
            except subprocess.TimeoutExpired:
                p.terminate()
                meta["collectors"][name] = "timed out"
        if args.system_load:
            samples = io_samples((folder / "iostat.txt").read_text())
            for row, metrics in zip(rows, samples, strict=False):
                row.update(metrics)
        meta.update(displays_end=displays(), thermal_end=run("pmset", "-g", "therm").decode())
        report(folder, rows, events, meta)
    if required and ("invalid_workload" in meta or meta.get("interrupted")):
        raise SystemExit("Invalid trace: interrupted or required process changed; repeat the pair.")


if __name__ == "__main__":
    main()
