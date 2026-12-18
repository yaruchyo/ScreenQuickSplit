from tools.performance_trace import Tail, capture, frames, obs_event, processes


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


def test_trace_drops_unrelated_names_and_recording_paths():
    assert processes("10 /A/OBS\n 22.3 /B/OBS\n5 /users/secret\n") == {"OBS": 32.3}
    assert obs_event("Writing Hybrid MP4/MOV file '/secret.mov'") is None
    assert obs_event("12:10:00 ====" + " Recording Start ====") == "Recording Start"
    assert capture("partial") is None
    assert capture('{"event":"capture-timing","title":"secret","display_id":1}') == {
        "display_id": 1
    }
