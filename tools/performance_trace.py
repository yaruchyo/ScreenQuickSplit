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
import re
import statistics
import subprocess
import sys
import tempfile
import time
from collections import defaultdict
from datetime import datetime
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SUPPORT = Path.home() / "Library/Application Support"
HELPER = SUPPORT / "ScreenQuickSplit/helper.jsonl"
OBS = SUPPORT / "obs-studio/logs"
WATCH = {
    "ScreenQuickSplit",
    "ScreenQuickSplitHelper",
    "WindowServer",
    "Dock",
    "replayd",
    "zoom.us",
    "CptHost",
    "aomhost",
    "OBS",
    "Microsoft Teams",
    "Microsoft Teams ModuleHost",
    "com.apple.Virtualization.VirtualMachine",
    "Herdr",
    "kernel_task",
    "coreaudiod",
}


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


def latest_obs():
    return max(OBS.glob("*.txt"), key=lambda f: f.stat().st_mtime, default=None)


def frames(obj, start):
    """Rebase mach ticks (converted to seconds by the helper) to wall time."""
    if obj.get("event") != "frame-trace":
        return
    for number, (source, received, assigning, submitted) in enumerate(
        obj["samples"], obj["first_frame"]
    ):
        wall = obj["unix"] + (received - obj["anchor"])
        if wall >= start:
            yield {
                "unix": wall,
                "number": number,
                "display_id": obj["display_id"],
                "width": obj["width"],
                "helper_pid": obj["helper_pid"],
                "received": received,
                "source": source or None,
                "before_layer_ms": (assigning - received) * 1000,
                "layer_ms": (submitted - assigning) * 1000,
            }


def capture(line):
    try:
        obj = json.loads(line)
    except ValueError:
        return None
    if not isinstance(obj, dict) or obj.get("event") != "capture-timing":
        return None
    return {k: v for k, v in obj.items() if isinstance(v, (int, float)) or k == "time"}


def obs_event(line):
    match = re.search(
        r"==== (Recording|Streaming) (Start|Stop)|"
        r"(Total drawn frames|Total frames output|Number of lagged frames due to "
        r"rendering lag/stalls|number of skipped frames due to encoding lag): (\d+)",
        line,
        re.I,
    )
    if match:
        return match.group(0).lstrip("= ")
    return None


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


def start_optional(args, folder, meta):
    children = {}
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
    (folder / "REPORT.md").write_text("\n".join(lines) + "\n")
    (folder / "summary.json").write_text(json.dumps(dict(meta=meta, metrics=summary), indent=2))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--duration", type=int, default=120)
    parser.add_argument("--power", action="store_true", help="use preauthorized powermetrics")
    parser.add_argument("--system-trace", action="store_true", help="Instruments system trace")
    args = parser.parse_args()
    if sys.platform != "darwin" or not 1 <= args.duration <= 3600:
        parser.error("requires macOS and a duration of 1–3600 seconds")
    os.umask(0o077)
    root = ROOT / "build/experiments"
    root.mkdir(parents=True, exist_ok=True)
    folder = Path(
        tempfile.mkdtemp(prefix=datetime.now().strftime("trace-%Y%m%d-%H%M%S-"), dir=root)
    )
    meta = {
        "displays_start": displays(),
        "thermal_start": run("pmset", "-g", "therm").decode(),
        "revision": run("git", "-C", str(ROOT), "rev-parse", "HEAD").decode().strip(),
        "collectors": {},
    }
    helper, obs = Tail(HELPER), Tail(latest_obs())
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
                row.update(processes(run("ps", "-axo", "%cpu=,comm=").decode(errors="replace")))
                row.update(gpu())
                rows.append(row)
                print(json.dumps({"sample": row}), file=stream)
                latest = latest_obs()
                if latest != obs.path:
                    obs = Tail(latest, existing=False)
                for line in obs.lines():
                    if event := obs_event(line):
                        print(json.dumps({"unix": time.time(), "obs": event}), file=stream)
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
        for name, p in children.items():
            try:
                code = p.wait(timeout=10)
                meta["collectors"][name] = (
                    "completed" if code == 0 else f"unavailable (exit {code})"
                )
            except subprocess.TimeoutExpired:
                p.terminate()
                meta["collectors"][name] = "timed out"
        meta.update(displays_end=displays(), thermal_end=run("pmset", "-g", "therm").decode())
        report(folder, rows, events, meta)


if __name__ == "__main__":
    main()
