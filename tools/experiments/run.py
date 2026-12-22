"""Collect one repeatable workload or compare existing raw attempts."""

import argparse
import fcntl
import hashlib
import json
import os
import platform
import re
import statistics
import subprocess
import sys
import time
from datetime import date
from pathlib import Path

from tools import performance_trace as trace
from tools.experiments import live

ROOT = trace.ROOT
HERE = Path(__file__).parent
SLUG = r"[a-z0-9]+(?:-[a-z0-9]+)*"


def group(topic):
    if not re.fullmatch(SLUG, topic):
        raise ValueError("use a lowercase hyphenated topic")
    if re.match(r"^\d{4}-\d\d-\d\d-", topic):
        date.fromisoformat(topic[:10])
        return topic
    return f"{date.today()}-{topic}"


def fingerprint():
    digest = hashlib.sha256()
    for path in sorted([*HERE.glob("*.py"), *HERE.glob("*.swift"), Path(trace.__file__)]):
        digest.update(path.name.encode())
        digest.update(path.read_bytes())
    return digest.hexdigest()


def environment():
    return {
        "macOS": platform.mac_ver()[0],
        "os_build": trace.run("sw_vers", "-buildVersion").decode().strip(),
        "model": trace.run("sysctl", "-n", "hw.model").decode().strip(),
        "displays": trace.displays(),
    }


def collect(args, folder, index):
    arm = args.candidate or args.variant
    run_id = f"{arm}-{index:03d}"
    target = folder / "telemetry" / run_id
    if target.exists():
        if not args.resume:
            raise ValueError(f"{run_id} exists; use --resume or a fresh topic")
        print("Preserved", run_id)
        return
    target.mkdir(parents=True)
    receipt = dict(
        id=run_id,
        variant=args.variant,
        arm=arm,
        requested_layout=args.layout,
        status="invalid",
        reason="interrupted",
        start=time.time(),
        build=args.build,
        environment=environment(),
    )
    path = target / "run.json"
    path.write_text(json.dumps(receipt, indent=2))
    cmd = [
        sys.executable,
        "-B",
        str(ROOT / "tools/performance_trace.py"),
        "--output",
        str(target / "trace"),
        "--duration",
        str(args.duration),
    ]
    if args.system_load:
        cmd.append("--system-load")
    if args.power:
        cmd.append("--power")
    try:
        if args.scenario == "zoom-obs":
            cmd.append("--require-zoom-obs")
            receipt["media"] = live.benchmark(cmd, target, folder / "recordings" / run_id, args)
        else:
            subprocess.run(cmd, check=True)
        displays = None if args.auto_setup else receipt["environment"]["displays"]
        for phase in ("idle", "zoom", "trace") if args.paired else ("trace",):
            data = json.loads((target / phase / "summary.json").read_text())
            meta = data["meta"]
            if displays is None:
                displays = meta["displays_start"]
            if (
                meta.get("interrupted")
                or meta.get("invalid_workload")
                or not data["metrics"]
                or not displays
                or not displays == meta["displays_start"] == meta["displays_end"]
            ):
                raise ValueError(f"{phase}: incomplete trace or changed layout")
            if args.power and meta["collectors"].get("power") != "completed":
                raise ValueError(f"{phase}: power collection failed")
        receipt["environment"]["displays"] = displays
        receipt.update(status="valid")
        receipt.pop("reason")
    except Exception as exc:
        receipt["reason"] = str(exc)
        raise
    finally:
        receipt["end"] = time.time()
        tmp = path.with_suffix(".tmp")
        tmp.write_text(json.dumps(receipt, indent=2))
        tmp.replace(path)
        print(run_id, receipt["status"], path)


def benchmark(args):
    if not 1 <= args.runs <= 50 or not 1 <= args.duration <= 3600 or not args.build.strip():
        raise ValueError("specify 1–50 runs, 1–3600 seconds and a build identity")
    if args.candidate is not None and (
        args.variant != "candidate"
        or not re.fullmatch(SLUG, args.candidate)
        or args.candidate == "baseline"
    ):
        raise ValueError("use a distinct lowercase slug with --variant candidate")
    if args.scenario == "zoom-obs":
        if not args.live or bool(args.collection) == args.auto_setup or args.duration < 45:
            raise ValueError(
                "zoom-obs requires --live, --auto-setup or --collection, and at least 45 seconds"
            )
    elif args.auto_setup or args.live or args.collection:
        raise ValueError("live options require --scenario zoom-obs")
    if args.layout != "current" and not args.auto_setup:
        raise ValueError("--layout requires --auto-setup")
    args.paired = args.layout == "both"
    arms = [args]
    if args.paired:
        if args.variant != "baseline":
            raise ValueError(
                "--layout both uses --variant baseline for native and creates a Split candidate"
            )
        arms = [argparse.Namespace(**vars(args)), argparse.Namespace(**vars(args))]
        arms[0].layout = "native"
        arms[1].layout, arms[1].variant, arms[1].candidate = "split", "candidate", "split"
    if sys.platform != "darwin":
        raise ValueError("capture requires macOS")
    base = trace.experiment_root(ROOT)
    folder = base / group(args.experiment)
    if any((folder / sub).resolve() != folder / sub for sub in ("telemetry", "recordings")):
        raise ValueError("unexpected output symlink")
    plan = dict(
        benchmark=fingerprint(),
        question=args.question,
        scenario=args.scenario,
        auto_setup=args.auto_setup,
        paired=args.paired,
        duration=args.duration,
        system_load=args.system_load,
        power=args.power,
    )
    base.mkdir(parents=True, exist_ok=True)
    with (base / ".benchmark.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        config = folder / "workload.json"
        if folder.exists():
            if not config.is_file() or json.loads(config.read_text()) != plan:
                raise ValueError("existing folder or workload differs; choose a new topic")
        else:
            folder.mkdir()
            config.write_text(json.dumps(plan, indent=2))
        print(folder, flush=True)
        for p in folder.glob("telemetry/*/run.json"):
            prior = json.loads(p.read_text())
            for arm in arms:
                if prior["arm"] == (arm.candidate or arm.variant) and (
                    prior["build"] != arm.build or prior["requested_layout"] != arm.layout
                ):
                    raise ValueError("build or layout changed within variant")
        for index in range(1, args.runs + 1):
            for arm in arms:
                collect(arm, folder, index)


def compare(folder):
    plan = json.loads((folder / "workload.json").read_text())
    print("Workload", plan)
    arms = {"baseline": []}
    for d in sorted((folder / "telemetry").iterdir()):
        receipt = d / "run.json"
        if not receipt.is_file():
            print("Excluded", d.name, "no receipt")
            continue
        run = json.loads(receipt.read_text())
        if run["status"] != "valid":
            print("Excluded", d.name, run.get("reason"))
            continue
        print(run["id"], run["build"], run["environment"], run.get("media", {}))
        metrics = {}
        phases = (
            {"idle": "Idle", "zoom": "Zoom", "trace": "Zoom+OBS"}
            if plan.get("paired")
            else {"trace": ""}
        )
        for phase, label in phases.items():
            summary = json.loads((d / phase / "summary.json").read_text())
            for key, value in summary["metrics"].items():
                metrics[f"{label} {key}".strip()] = value
            if plan["system_load"] and "SystemLoad estimate W" not in summary["metrics"]:
                print(run["id"], label, "power estimate unavailable")
        arms.setdefault(run.get("arm", run["variant"]), []).append(metrics)
    if len(arms) < 2 or not all(arms.values()):
        raise ValueError("need valid runs in each variant")
    print("Run means: median [min, max], coverage; check environment and controls before deciding.")
    for key in sorted({k for records in arms.values() for row in records for k in row}):
        print(key, end="")
        for name, records in arms.items():
            v = [r[key]["mean"] for r in records if key in r]
            text = f"{statistics.median(v):.3f} [{min(v)}, {max(v)}]" if v else "unavailable"
            print(f"  {name}: {text} ({len(v)}/{len(records)})", end="")
        print()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="action", required=True)
    commands.add_parser("doctor", help="passive environment and process check")
    p = commands.add_parser("benchmark", help="collect raw evidence; one variant per invocation")
    p.add_argument("--experiment", required=True, help="topic or exact dated group")
    p.add_argument("--question")
    p.add_argument("--variant", choices=["baseline", "candidate"], required=True)
    p.add_argument(
        "--build", required=True, help="verified running build hash or native control label"
    )
    p.add_argument("--scenario", choices=["passive", "zoom-obs"], default="passive")
    p.add_argument("--runs", type=int, default=1)
    p.add_argument("--resume", action="store_true")
    p.add_argument("--duration", type=int, default=60)
    p.add_argument("--system-load", action="store_true")
    p.add_argument("--power", action="store_true")
    p.add_argument(
        "--live",
        action="store_true",
        help="allow recording and pointer motion in an authorized test meeting",
    )
    p.add_argument("--candidate", help="candidate name when testing several ideas in one group")
    p.add_argument(
        "--auto-setup",
        action="store_true",
        help="control Zoom and restart idle OBS with a temporary scene",
    )
    p.add_argument(
        "--layout",
        choices=["current", "native", "split", "both"],
        default="current",
        help="both releases Split (moves windows) and runs idle, Zoom and Zoom+OBS per layout",
    )
    p.add_argument("--collection", help="isolated OBS test collection")
    commands.add_parser("compare").add_argument("folder", type=Path)
    commands.add_parser("validate").add_argument("folder", type=Path)
    args = parser.parse_args()
    os.umask(0o077)
    try:
        if args.action == "doctor":
            _, pids = trace.process_sample()
            print(
                json.dumps(
                    dict(environment=environment(), pids=pids, benchmark=fingerprint()), indent=2
                )
            )
        elif args.action == "benchmark":
            benchmark(args)
        elif args.action == "compare":
            compare(args.folder)
        else:
            checker = (
                ROOT / ".agents/skills/screenquicksplit-experiments/scripts/validate_experiment.py"
            )
            return subprocess.call([sys.executable, "-B", checker, args.folder])
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as exc:
        parser.error(str(exc))
    return 0


if __name__ == "__main__":
    sys.exit(main())
