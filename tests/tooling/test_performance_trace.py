import plistlib
import sys

import pytest

from tools import performance_trace as trace
from tools.performance_trace import SystemLoad, Tail, capture, frames, processes


def test_io_samples_skip_boot_average_and_repeated_headers():
    header = "KB/t tps MB/s us sy id 1m 5m 15m\n"
    text = header + "10 200 2.0 4 4 92 1 2 3\n" + header + "12 210 3.5 6 4 90 1 2 3\n"
    assert list(trace.io_samples(text)) == [{"System CPU %": 10, "disk0 MB/s": 3.5}]


def test_conference_trace_rejects_missing_obs_and_restarted_replayd(monkeypatch, tmp_path):
    monkeypatch.setattr(sys, "argv", ["trace", "--require-zoom-obs", "--duration", "1"])
    monkeypatch.setattr(sys, "platform", "darwin")
    monkeypatch.setattr(trace, "ROOT", tmp_path)
    monkeypatch.setattr(trace, "HELPER", tmp_path / "missing")
    monkeypatch.setattr(trace, "displays", lambda: [])
    monkeypatch.setattr(trace.os, "umask", lambda value: None)
    base = b" 1 12.0 1024 /Applications/Zoom App/zoom.us\n 2 1.0 100 /usr/libexec/replayd\n"
    full = base + b" 3 11.0 2048 /Applications/O.app/Contents/MacOS/OBS\n"
    samples = iter([base, full, full.replace(b" 2 ", b" 4 ")])
    monkeypatch.setattr(trace, "run", lambda cmd, *args: next(samples) if cmd == "ps" else b"")
    with pytest.raises(SystemExit) as missing:
        trace.main()
    assert missing.value.code == 2
    assert not (tmp_path / "build").exists()
    with pytest.raises(SystemExit, match="Invalid trace"):
        trace.main()
    assert list((tmp_path / "build/experiments").glob("*/summary.json"))


def test_load_omits_unavailable_and_charging_samples_and_discards_device_identifiers():
    system_load = SystemLoad().sample

    def reading(count, total, **changes):
        device = {
            "ExternalConnected": True,
            "IsCharging": False,
            "PowerTelemetryData": {
                "SystemLoadAccumulatorCount": count,
                "AccumulatedSystemLoad": total,
                "BatteryPower": 0,
            },
            "Serial": "private",
        }
        return system_load(plistlib.dumps([device | changes]))

    assert reading(1, 2000) == {}
    assert reading(5, 50000) == {}  # First refresh overlaps the preceding workload.
    assert reading(5, 50000) == {}
    assert reading(65, 1010000) == {"SystemLoad estimate W": 16.0}
    assert reading(65, 1010000) == {}
    assert reading(125, 2010000, IsCharging=True) == {}
    assert reading(185, 3010000) == {}
    assert reading(245, 4010000) == {}
    assert reading(1, 2000) == {}  # Counter reset.
    assert reading(2, 3000, ExternalConnected=False) == {}
    assert reading(3, 4000, PowerTelemetryData={}) == {}
    assert system_load(b"") == {}


def test_frame_sequence_survives_filtering_and_preserves_missing_time():
    batch = dict(
        event="frame-trace",
        anchor=10,
        unix=200,
        first_frame=100,
        display_id=8,
        width=2560,
        helper_pid=70,
        samples=[[8, 8, 8, 8], [0, 9, 9.125, 9.25]],
    )
    (row,) = frames(batch, 199)
    assert row["number"] == 101
    assert row["source"] is None
    assert row["unix"] == 199
    assert row["before_layer_ms"] == row["layer_ms"] == 125
    assert "surface_id" not in row
    batch["samples"][1].extend([9.15625, 999, 4294967295, 0])
    (extended,) = frames(batch, 199)
    assert extended["number"] == 101
    assert extended["conversion_ms"] == 31.25
    assert extended["publication_ms"] == 93.75
    assert extended["surface_id"] == 999
    assert extended["surface_seed"] == 4294967295
    assert extended["used_image"] is False


@pytest.mark.parametrize(
    "count,area,state",
    [(-1, 0, "missing"), (-2, 0, "malformed"), (2, 0, "empty"), (1, 64, "changed")],
)
def test_damage_distinguishes_unknown_from_empty_and_preserves_future_time(count, area, state):
    batch = dict(
        event="frame-trace",
        anchor=1,
        unix=100,
        first_frame=1,
        display_id=7,
        width=880,
        helper_pid=15,
        samples=[[1.125, 1, 1, 1, 1, 7, 1, 1, count, area]],
    )
    (row,) = frames(batch, 100)
    assert row["source_delta_ms"] == -125
    assert row["damage"] == state
    assert row.get("dirty_area_sum") == (area if count >= 0 else None)


def test_tail_does_not_replay_previous_session_and_handles_rotation(tmp_path):
    path = tmp_path / "helper"
    path.write_bytes(b"old\n")
    tail = Tail(path)
    with path.open("ab") as f:
        f.write(b"first\nsecond")
    assert list(tail.lines()) == ["first\n"]
    with path.open("ab") as f:
        f.write(b" half\n")
    assert list(tail.lines()) == ["second half\n"]
    path.rename(tmp_path / "old")
    path.write_text("new\n")
    assert list(tail.lines()) == ["new\n"]
    path.write_text("x\n")
    assert list(tail.lines()) == ["x\n"]


def test_trace_aggregates_display_processes_and_drops_unrelated_names():
    sample = "10 /A/ScreenQuickSplitHelper\n22.3 /B/ScreenQuickSplitHelper\n5 /other/app\n"
    assert processes(sample) == {"ScreenQuickSplitHelper": 32.3}
    assert capture("partial") is None
    assert capture('{"event":"capture-timing","title":"secret","display_id":1}') == {
        "display_id": 1
    }
