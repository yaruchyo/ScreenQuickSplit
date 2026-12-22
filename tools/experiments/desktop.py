"""Shared macOS Accessibility helpers and reversible Split activation."""

import json
import subprocess
import time
from contextlib import contextmanager

from tools.performance_trace import SUPPORT


def ax(process, command):
    return subprocess.check_output(
        [
            "osascript",
            "-e",
            f'tell application "System Events" to tell process "{process}" to {command}',
        ],
        text=True,
        timeout=5,
    ).strip()


def wait(check, seconds=12):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        if check():
            return
        time.sleep(0.25)
    raise RuntimeError("Timed out waiting for macOS application state")


def layout(tool):
    return json.loads(subprocess.check_output([tool, "layout"], text=True, timeout=6))


def toggle(enable):
    label = "Enable" if enable else "Disable"
    ax(
        "ScreenQuickSplit",
        f'click menu item "{label} Presentation mode" '
        'of menu 1 of menu bar item "Quick Split" of menu bar 1',
    )


def settled(split):
    try:
        state = json.loads((SUPPORT / "ScreenQuickSplit/session-status.json").read_text())
    except (OSError, ValueError):
        return False
    return (
        not state["busy"]
        and state["can_toggle"]
        and state["ready"] == split
        and (not split or state["mode"] == "split")
    )


@contextmanager
def target_display(tool, requested, ensure_idle, *, allow_release=False):
    original = layout(tool)
    if requested == "current" or original["mode"] == requested:
        yield original
        return
    enable = requested == "split"
    if not enable and not allow_release:
        raise RuntimeError("Release Split first; automatic release would move Private windows")
    ensure_idle()
    if not settled(not enable):
        raise RuntimeError("Check Screen Quick Split state before changing displays")
    toggle(enable)
    try:
        wait(lambda: settled(enable), 35)
        current = layout(tool)
        if current["mode"] != requested:
            raise RuntimeError("Display change not verified")
        yield current
    finally:
        ensure_idle()
        if settled(enable):
            toggle(not enable)
        wait(lambda: settled(not enable), 35)
        restored = layout(tool)
        # Recreated virtual displays can have a new CoreGraphics display ID.
        if not enable:
            original.pop("id", None)
            restored.pop("id", None)
        if restored != original:
            raise RuntimeError("Check display restoration")
