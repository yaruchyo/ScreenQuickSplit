"""Exercise setup and rollback without changing a display or opening applications."""

import json
from types import SimpleNamespace

import pytest

from tools import performance_trace
from tools.experiments import desktop, obs, zoom


def test_resource_sampling_aggregates_rss_and_cpu(monkeypatch):
    sample = b"3 10.0 2048 /Apps/OBS\n9 3.1 512 /Apps/OBS\n7 8.0 65536 /not/watched\n"
    monkeypatch.setattr(performance_trace, "run", lambda *_: sample)
    metrics, pids = performance_trace.process_sample()
    assert metrics["OBS"] == 13.1 and metrics["OBS RSS MiB"] == 2.5
    assert pids["OBS"] == [3, 9] and "watched RSS MiB" not in metrics


@pytest.mark.parametrize("width,crop", [(2560, 0), (3440, 440)])
def test_collection_targets_one_muted_source(width, crop):
    project = obs.scene("SQS test", dict(width=width, uuid="synthetic"))
    group, video = project["sources"]
    assert video["settings"]["display_uuid"] == "synthetic" and video["muted"]
    (item,) = group["settings"]["items"]
    assert item["source_uuid"] == video["uuid"]
    assert item["crop_left"] == item["crop_right"] == crop
    assert (width - 2 * crop) * item["scale"]["x"] == 1920


def test_collection_restores_on_error(monkeypatch, tmp_path):
    state = ["Original"]
    original = tmp_path / "Original.json"
    original.write_text("preserve")
    monkeypatch.setattr(obs, "SCENES", tmp_path)
    monkeypatch.setattr(obs, "idle", lambda: state[-1])
    monkeypatch.setattr(obs, "ax", lambda *_: "42")
    monkeypatch.setattr(
        obs.subprocess, "check_output", lambda *a, **kw: "/Applications/O.app/Contents/MacOS/OBS"
    )
    monkeypatch.setattr(obs, "quit_idle", lambda n: state.append(None))
    monkeypatch.setattr(obs, "launch", lambda p, n: state.append(n))
    monkeypatch.setattr(
        obs.subprocess, "run", lambda *a, **kw: SimpleNamespace(returncode=int(state[-1] is None))
    )
    with (
        pytest.raises(ValueError, match="test failure"),
        obs.temporary_scene(dict(width=2560, uuid="target")) as name,
    ):
        assert name == state[-1]
        assert json.loads(next(tmp_path.glob("SQS*.json")).read_text())["name"] == name
        raise ValueError("test failure")
    assert state[-1] == "Original" and list(tmp_path.iterdir()) == [original]
    assert original.read_text() == "preserve"


def test_layout_rollback_only_for_owned_transition(monkeypatch):
    actions = []
    monkeypatch.setattr(
        desktop, "layout", lambda _: dict(mode="split" if actions and actions[-1] else "native")
    )
    monkeypatch.setattr(desktop, "settled", lambda split: True)
    monkeypatch.setattr(desktop, "toggle", actions.append)
    with (
        pytest.raises(ValueError, match="bad markers"),
        desktop.target_display(None, "split", lambda: None),
    ):
        raise ValueError("bad markers")
    assert actions == [True, False]
    actions.append(True)
    with desktop.target_display(None, "split", lambda: None):
        pass
    assert actions[-1] is True
    with (
        pytest.raises(RuntimeError, match="Release Split"),
        desktop.target_display(None, "native", lambda: None),
    ):
        pass

    with (
        pytest.raises(ValueError),
        desktop.target_display(None, "native", lambda: None, allow_release=True),
    ):
        raise ValueError("trace failed")
    assert actions[-2:] == [False, True]


def test_zoom_does_not_take_over_active_share(monkeypatch):
    monkeypatch.setattr(zoom, "sharing", lambda: True)
    monkeypatch.setattr(zoom, "ax", lambda *_: pytest.fail("attempted Zoom control"))
    with pytest.raises(RuntimeError, match="idle"), zoom.share(None, {"number": 1}):
        pass


def test_wrong_zoom_border_stops_owned_share(monkeypatch):
    actions = []

    def ax(_, command):
        if command == "get unix id":
            return "42"
        if "click" in command:
            actions.append(command)
        return "false" if "exists" in command else ""

    monkeypatch.setattr(zoom, "ax", ax)
    monkeypatch.setattr(zoom, "require_idle", lambda: None)
    monkeypatch.setattr(zoom, "select_screen", lambda n: None)
    monkeypatch.setattr(zoom, "sharing", lambda: len(actions) == 2)
    monkeypatch.setattr(zoom, "capture_pid", lambda: 55)
    monkeypatch.setattr(zoom, "layout", lambda _: dict(number=1))

    def wait(fn, seconds=12):
        if seconds == 5:
            raise RuntimeError("border mismatch")

    monkeypatch.setattr(zoom, "wait", wait)
    with pytest.raises(RuntimeError, match="border mismatch"), zoom.share(None, dict(number=1)):
        pytest.fail("started recording before checking the border")
    assert "Stop share" in actions[-1]
