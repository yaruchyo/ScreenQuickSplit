"""Create a disposable OBS 32 scene collection, retaining the user's profile."""

import json
import re
import subprocess
import uuid
from contextlib import contextmanager
from pathlib import Path

from tools.experiments.desktop import ax, wait
from tools.performance_trace import SUPPORT

SCENES = SUPPORT / "obs-studio/basic/scenes"


def idle():
    controls = ax("OBS", "get name of buttons of window 1").split(", ")
    for label in ["Start Recording", "Start Streaming", "Start Virtual Camera"]:
        if label not in controls:
            raise RuntimeError("OBS busy or controls unavailable")
    title = ax("OBS", "get name of window 1")
    match = re.fullmatch(r"OBS 32\..* - Scenes: (.+)", title)
    if not match:
        raise RuntimeError("Expected OBS 32 with English controls")
    return match[1]


def scene(name, screen):
    source_id = str(uuid.uuid4())
    crop = (screen["width"] - 2560) // 2
    item = dict(
        name="Presentation test",
        source_uuid=source_id,
        visible=True,
        id=1,
        align=5,
        pos={"x": 0, "y": 0},
        scale={"x": 0.75, "y": 0.75},
        crop_left=crop,
        crop_right=crop,
    )
    video = dict(
        name=item["name"],
        id="screen_capture",
        versioned_id="screen_capture",
        uuid=source_id,
        settings={"display_uuid": screen["uuid"], "type": 0},
        enabled=True,
        muted=True,
    )
    group = dict(
        name=name,
        id="scene",
        versioned_id="scene",
        uuid=str(uuid.uuid4()),
        settings={"items": [item], "id_counter": 1},
        enabled=True,
        muted=True,
    )
    return dict(
        name=name,
        version=2,
        resolution={"x": 1920, "y": 1080},
        sources=[group, video],
        scene_order=[{"name": name}],
        current_scene=name,
        current_program_scene=name,
    )


def quit_idle(expected):
    if idle() != expected:
        raise RuntimeError("OBS collection changed; check OBS manually")
    ax(
        "OBS",
        'click (first menu item of menu 1 of menu bar item "OBS" '
        'of menu bar 1 whose name starts with "Quit")',
    )
    wait(lambda: subprocess.run(["pgrep", "-x", "OBS"], stdout=subprocess.DEVNULL).returncode == 1)


def launch(bundle, name):
    subprocess.run(["open", bundle, "--args", "--collection", name], check=True, timeout=8)

    def ready():
        try:
            return idle() == name
        except (RuntimeError, subprocess.CalledProcessError):
            return False

    wait(ready, 20)


@contextmanager
def temporary_scene(screen):
    original = idle()
    executable = subprocess.check_output(
        ["ps", "-p", ax("OBS", "get unix id"), "-o", "comm="], text=True
    ).strip()
    if not executable.endswith(".app/Contents/MacOS/OBS"):
        raise RuntimeError("Unknown OBS bundle")
    bundle = Path(executable).parents[2]
    token = uuid.uuid4().hex
    name = "SQS " + token
    path = SCENES / ("SQS_" + token + ".json")
    project = scene(name, screen)
    with path.open("x") as f:
        json.dump(project, f)
    try:
        quit_idle(original)
        launch(bundle, name)
        yield name
    finally:
        if subprocess.run(["pgrep", "-x", "OBS"], stdout=subprocess.DEVNULL).returncode == 0:
            if idle() == name:
                quit_idle(name)
            elif idle() != original:
                raise RuntimeError("Unexpected OBS state; check collection")
        if subprocess.run(["pgrep", "-x", "OBS"], stdout=subprocess.DEVNULL).returncode == 1:
            launch(bundle, original)
        for item in [path, path.with_suffix(".json.bak")]:
            if (
                item.is_file()
                and not item.is_symlink()
                and json.loads(item.read_text()).get("name") == name
            ):
                item.unlink()
