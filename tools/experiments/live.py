"""Compose the optional live tools. Each context restores only what it started."""

import json
import re
import shutil
import subprocess
import time
from contextlib import ExitStack, contextmanager
from pathlib import Path

from tools import performance_trace as trace
from tools.experiments import obs, zoom
from tools.experiments.desktop import ax, layout, target_display, wait

HERE = Path(__file__).parent
OBS_LOGS = trace.SUPPORT / "obs-studio/logs"


def check_obs(collection, recording=False):
    title = ax("OBS", "get name of window 1")
    controls = ax("OBS", "get name of buttons of window 1").split(", ")
    expected = "Stop Recording" if recording else "Start Recording"
    if not title.endswith("Scenes: " + collection) or not all(
        label in controls for label in (expected, "Start Streaming", "Start Virtual Camera")
    ):
        raise RuntimeError("Check OBS collection, recording, streaming and virtual camera state")


def ensure_idle():
    zoom.require_idle()
    obs.idle()


@contextmanager
def markers(tool):
    ready = tool.parent / "markers-ready"
    with subprocess.Popen([tool, "markers", "0", ready]) as process:
        try:
            wait(lambda: ready.exists() or process.poll() is not None)
            if process.poll() is not None:
                raise RuntimeError("Could not prepare markers")
            time.sleep(1)
            yield process
        finally:
            if process.poll() is None:
                process.terminate()


@contextmanager
def recording(collection):
    check_obs(collection)
    pid = ax("OBS", "get unix id")
    ax("OBS", 'click button "Start Recording" of window 1')
    try:
        time.sleep(1)
        check_obs(collection, recording=True)
        yield
    finally:
        if ax("OBS", "get unix id") != pid:
            raise RuntimeError("OBS restarted; check recording manually")
        if "Stop Recording" in ax("OBS", "get name of buttons of window 1").split(", "):
            ax("OBS", 'click button "Stop Recording" of window 1')
        time.sleep(1)
        check_obs(collection)


def recording_path(text, started):
    matches = re.findall(r"Writing Hybrid MP4/MOV file '([^'\n]+\.mov)'", text)
    if len(matches) != 1 or "Recording Stop" not in text:
        raise ValueError("No unique completed OBS hybrid MOV in this run")
    movie = Path(matches[0])
    info = movie.stat()
    if (
        not movie.is_absolute()
        or movie.is_symlink()
        or not movie.is_file()
        or getattr(info, "st_birthtime", info.st_ctime) < started - 1
    ):
        raise ValueError("Expected a new regular recording")
    return movie


def check_video(video):
    if (
        video["frames"] < 2400
        or video["correct"] != video["frames"]
        or video["private_hits"]
        or video["motion_changes"] < 1500
        or len(video["dock"]) != 4
    ):
        raise ValueError("Missing or incorrect markers, motion, or Dock sweeps")


def measure(cmd, tool, host, fixture, collection, duration):
    with subprocess.Popen(cmd) as proc:
        try:
            wait(lambda: (tool.parent / "trace/events.jsonl").exists() or proc.poll() is not None)
            if proc.poll() is not None:
                raise RuntimeError("Tracer failed to start")
            deadline = time.monotonic() + duration + 15
            with subprocess.Popen([tool, "sweep", str(host), tool.parent / "motion.json"]) as sweep:
                try:
                    while proc.poll() is None:
                        if fixture.poll() is not None or sweep.poll() not in (None, 0):
                            raise RuntimeError("Lost markers or sweep")
                        if time.monotonic() > deadline or zoom.capture_pid() != host:
                            raise RuntimeError("Lost Zoom capture or exceeded duration")
                        check_obs(collection, recording=True)
                        time.sleep(1)
                    if proc.returncode or sweep.poll() != 0 or fixture.poll() is not None:
                        raise RuntimeError("Incomplete workload trace")
                finally:
                    if sweep.poll() is None:
                        sweep.terminate()
            subprocess.run([tool, "preflight", str(host)], check=True, timeout=8)
            check_obs(collection, recording=True)
        finally:
            if proc.poll() is None:
                proc.terminate()


def benchmark(cmd, target, media, args):
    if not args.live:
        raise ValueError("Live authorization required")
    if args.auto_setup:
        ensure_idle()
    elif not args.collection.startswith("SQS "):
        raise ValueError("Use an isolated SQS collection")
    tool = target / "workload"
    subprocess.run(
        ["xcrun", "swiftc", "-O", HERE / "workload.swift", "-o", tool], check=True, timeout=90
    )
    with ExitStack() as stack:
        if args.auto_setup:
            screen = stack.enter_context(
                target_display(tool, args.layout, ensure_idle, allow_release=args.paired)
            )
            collection = stack.enter_context(obs.temporary_scene(screen))
        else:
            screen = layout(tool)
            collection = args.collection

        def phase(name):
            print(screen["mode"], name, flush=True)
            time.sleep(5)
            check_obs(collection)
            stage = cmd.copy()
            stage[stage.index("--output") + 1] = str(target / name)
            subprocess.run(stage, check=True, timeout=args.duration + 45)
            check_obs(collection)

        check_obs(collection)
        if args.paired:
            phase("idle")
            zoom.require_idle()
        fixture = stack.enter_context(markers(tool))
        host = (
            stack.enter_context(zoom.share(tool, screen)) if args.auto_setup else zoom.capture_pid()
        )
        subprocess.run([tool, "preflight", str(host)], check=True, timeout=8)
        if args.paired:
            phase("zoom")
            if zoom.capture_pid() != host or fixture.poll() is not None:
                raise RuntimeError("Lost Zoom capture or markers")
            subprocess.run([tool, "preflight", str(host)], check=True, timeout=8)
        log = max(OBS_LOGS.glob("*.txt"), key=lambda p: p.stat().st_mtime, default=None)
        if not log:
            raise ValueError("OBS log unavailable")
        tail = trace.Tail(log)
        started = time.time()
        with recording(collection):
            measure(cmd, tool, host, fixture, collection, args.duration)
        text = "".join(tail.lines())
        movie = recording_path(text, started)
        media.mkdir(parents=True, exist_ok=False)
        copy = media / "test.mov"
        shutil.copyfile(movie, copy)
    video = json.loads(subprocess.check_output([tool, "inspect", copy], text=True, timeout=180))
    misses = re.findall(r"Number of lagged frames due to rendering lag/stalls: (\d+)", text)
    video["reported_render_misses"] = int(misses[-1]) if misses else None
    video["layout"] = screen["mode"]
    (target / "media.json").write_text(json.dumps(video, indent=2))
    check_video(video)
    return video
