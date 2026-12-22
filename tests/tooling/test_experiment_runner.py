"""Offline checks: never access a user's applications or recordings."""

import json
import subprocess
import sys

import pytest

from tools.experiments import live, run


@pytest.fixture
def runner(tmp_path, monkeypatch):
    monkeypatch.setattr(run, "ROOT", tmp_path)
    monkeypatch.setattr(run, "environment", lambda: {"displays": ["fixture"]})
    monkeypatch.setattr(run.os, "umask", lambda _: None)
    monkeypatch.setattr(sys, "platform", "darwin")

    def invoke(*args):
        monkeypatch.setattr(sys, "argv", ["run", "benchmark", "--experiment", "demo", *args])
        return run.main()

    return invoke


def test_shared_evidence_only_accepts_primary_checkout(tmp_path, monkeypatch):
    primary = tmp_path / "main"
    shared = primary / "build/experiments"
    shared.mkdir(parents=True)
    checkout = tmp_path / "feature"
    (checkout / "build").mkdir(parents=True)
    (checkout / ".git").write_text("gitdir: fixture")
    monkeypatch.setattr(subprocess, "check_output", lambda *a, **kw: str(primary / ".git"))
    link = checkout / "build/experiments"
    link.symlink_to(shared)
    assert run.trace.experiment_root(checkout) == shared
    assert run.trace.experiment_root(primary) == shared
    link.unlink()
    link.symlink_to(tmp_path)
    with pytest.raises(ValueError, match="symlink"):
        run.trace.experiment_root(checkout)


def test_resume_preserves_failure_and_comparison_excludes_it(runner, tmp_path, monkeypatch, capsys):
    def sample(cmd, check):
        path = run.Path(cmd[cmd.index("--output") + 1])
        path.mkdir()
        if path.parent.name == "baseline-001":
            raise subprocess.CalledProcessError(1, cmd)
        data = {
            "metrics": {"Dock": {"mean": 4}},
            "meta": {"displays_start": ["fixture"], "displays_end": ["fixture"]},
        }
        (path / "summary.json").write_text(json.dumps(data))

    monkeypatch.setattr(subprocess, "run", sample)
    options = ["--variant", "baseline", "--build", "A"]
    with pytest.raises(SystemExit):
        runner(*options)
    group = tmp_path / "build/experiments" / run.group("demo")
    receipt = group / "telemetry/baseline-001/run.json"
    before = receipt.read_bytes()
    assert json.loads(before)["status"] == "invalid"
    runner(*options, "--resume", "--runs", "2")
    assert receipt.read_bytes() == before
    runner("--variant", "candidate", "--build", "B")
    runner("--variant", "candidate", "--candidate", "second", "--build", "C")
    run.compare(group)
    text = capsys.readouterr().out
    assert "second: 4.000 [4, 4] (1/1)" in text
    assert "Excluded baseline-001" in text and "candidate: 4.000" in text
    with pytest.raises(SystemExit):
        runner(*options, "--resume", "--duration", "45")
    with pytest.raises(SystemExit):
        runner("--variant", "candidate", "--build", "wrong", "--resume")
    assert not (group / "RESULTS.md").exists()


def test_paired_comparison_keeps_stages_separate(runner, tmp_path, monkeypatch, capsys):
    layouts = []

    def capture(cmd, target, media, args):
        layouts.append(args.layout)
        for value, phase in enumerate(("idle", "zoom", "trace"), 1):
            (target / phase).mkdir()
            data = {
                "metrics": {"CPU": {"mean": value}},
                "meta": {"displays_start": [args.layout], "displays_end": [args.layout]},
            }
            (target / phase / "summary.json").write_text(json.dumps(data))
        return {}

    monkeypatch.setattr(live, "benchmark", capture)
    runner(
        "--scenario",
        "zoom-obs",
        "--live",
        "--auto-setup",
        "--layout",
        "both",
        "--variant",
        "baseline",
        "--build",
        "A",
    )
    assert layouts == ["native", "split"]
    run.compare(tmp_path / "build/experiments" / run.group("demo"))
    output = capsys.readouterr().out
    for i, name in enumerate(("Idle", "Zoom", "Zoom+OBS"), 1):
        assert f"{name} CPU  baseline: {i}.000" in output


def test_requires_live_opt_in_before_creating_evidence(runner, tmp_path):
    with pytest.raises(SystemExit):
        runner(
            "--scenario",
            "zoom-obs",
            "--variant",
            "baseline",
            "--build",
            "A",
            "--collection",
            "SQS Test",
        )
    assert not (tmp_path / "build").exists()


@pytest.mark.parametrize("slug", ["../escape", "/absolute", "2025-02-30-bad", "bad/dir", ""])
def test_group_rejects_unsafe_or_invalid_names(slug):
    with pytest.raises(ValueError):
        run.group(slug)


def test_does_not_interrupt_existing_recording(monkeypatch):
    def ax(_, cmd):
        assert "click" not in cmd
        return (
            "Scenes: SQS Test" if "window 1" in cmd and "buttons" not in cmd else "Stop Recording"
        )

    monkeypatch.setattr(live, "ax", ax)
    with pytest.raises(RuntimeError, match="OBS"), live.recording("SQS Test"):
        pytest.fail("recording was already active")


def test_owned_recording_stops_on_workload_error(monkeypatch):
    clicks = []

    def ax(_, cmd):
        if "click" in cmd:
            clicks.append(cmd)
        if "buttons" in cmd:
            return "Start Streaming, Start Virtual Camera, " + (
                "Stop Recording" if len(clicks) == 1 else "Start Recording"
            )
        if "unix id" in cmd:
            return "23"
        return "Scenes: SQS Test"

    monkeypatch.setattr(live, "ax", ax)
    monkeypatch.setattr(live.time, "sleep", lambda _: None)
    with pytest.raises(ValueError, match="lost share"), live.recording("SQS Test"):
        raise ValueError("lost share")
    assert len(clicks) == 2 and "Stop Recording" in clicks[-1]


@pytest.mark.parametrize(
    "changes", [{"motion_changes": 0}, {"private_hits": 1}, {"correct": 2699}, {"dock": [0, 1]}]
)
def test_bad_video_is_not_a_performance_win(changes):
    good = dict(frames=2700, correct=2700, private_hits=0, motion_changes=2650, dock=[1, 2, 3, 4])
    live.check_video(good)
    with pytest.raises(ValueError):
        live.check_video(good | changes)
