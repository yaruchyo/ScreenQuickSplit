"""Read-only, bounded process/bundle measurements for before/after comparisons.

Reports per-process RSS and cumulative CPU time, plus on-disk bundle/binary bytes.
Does not launch apps, capture screens or touch display state. Defaults to one sample
on stdout; --duration samples an already-running app and --output explicitly saves
JSON under this worktree's build/performance directory. No percentage gain is inferred.
"""

import argparse
import datetime as dt
import json
import subprocess
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def cpu_seconds(value: str) -> float:
    days = 0
    if "-" in value:
        day, value = value.split("-", 1)
        days = int(day)
    pieces = value.split(":")
    total = 0.0
    for piece in pieces:
        total = total * 60 + float(piece)
    return days * 86400 + total


def processes(bundle: Path, pids: set[int]) -> list[dict]:
    result = subprocess.run(
        ["/bin/ps", "-ww", "-axo", "pid=,ppid=,rss=,time=,comm="],
        check=True,
        capture_output=True,
        text=True,
    )
    prefix = str(bundle) + "/"
    rows = []
    for line in result.stdout.splitlines():
        parts = line.strip().split(None, 4)
        if len(parts) != 5:
            continue
        pid, ppid, rss, elapsed, executable = parts
        if executable.startswith(prefix) or int(pid) in pids:
            rows.append(
                {
                    "pid": int(pid),
                    "parent_pid": int(ppid),
                    "rss_bytes": int(rss) * 1024,
                    "cpu_seconds": cpu_seconds(elapsed),
                    "executable": executable,
                }
            )
    return sorted(rows, key=lambda row: row["pid"])


def bundle_sizes(bundle: Path) -> dict:
    if not bundle.is_dir():
        raise RuntimeError(f"Bundle does not exist: {bundle}")
    files = [path for path in bundle.rglob("*") if path.is_file() and not path.is_symlink()]
    binaries = {
        str(path.relative_to(bundle)): path.stat().st_size
        for path in files
        if path.parent.name == "MacOS"
    }
    return {
        "regular_file_bytes": sum(path.stat().st_size for path in files),
        "file_count": len(files),
        "executables": binaries,
        "note": "Logical bytes; symlink aliases excluded. RSS is not physical footprint.",
    }


def measure(bundle: Path, pids: set[int], duration: float, interval: float) -> dict:
    started = time.monotonic()
    samples = []
    while True:
        rows = processes(bundle, pids)
        samples.append(
            {
                "elapsed_seconds": round(time.monotonic() - started, 4),
                "processes": rows,
                "sum_rss_bytes": sum(row["rss_bytes"] for row in rows),
            }
        )
        remaining = duration - (time.monotonic() - started)
        if remaining <= 0:
            break
        time.sleep(min(interval, remaining))
    return {
        "recorded_at": dt.datetime.now(dt.UTC).isoformat(),
        "bundle": str(bundle),
        "requested_pids": sorted(pids),
        "duration_seconds": duration,
        "interval_seconds": interval,
        "bundle_size": bundle_sizes(bundle),
        "samples": samples,
        "scope": "Already-running processes only; no launch, frame, or physical latency test.",
    }


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bundle", type=Path, default=Path("/Applications/Screen Quick Split.app"))
    parser.add_argument(
        "--pid",
        action="append",
        type=int,
        default=[],
        help="Also sample this existing PID (repeatable)",
    )
    parser.add_argument(
        "--duration", type=float, default=0, help="Seconds, 0–300 (default: snapshot)"
    )
    parser.add_argument("--interval", type=float, default=1, help="Seconds, 0.1–60")
    parser.add_argument("--output", type=Path, help="New JSON file beneath build/performance")
    args = parser.parse_args()
    if not 0 <= args.duration <= 300 or not 0.1 <= args.interval <= 60:
        parser.error("Duration must be 0–300 and interval 0.1–60 seconds")
    if any(pid <= 0 for pid in args.pid):
        parser.error("PIDs must be positive")
    output = args.output.absolute() if args.output else None
    if output and not output.resolve().is_relative_to((ROOT / "build/performance").resolve()):
        parser.error("--output must be beneath this worktree's build/performance directory")
    report = measure(
        args.bundle.expanduser().resolve(), set(args.pid), args.duration, args.interval
    )
    encoded = json.dumps(report, indent=2) + "\n"
    if output:
        output.parent.mkdir(parents=True, exist_ok=True)
        with output.open("x") as stream:
            stream.write(encoded)
    print(encoded, end="")


if __name__ == "__main__":
    main()
