"""Exercise the experiment validator against local, synthetic evidence only."""

import json
import subprocess
import sys
from pathlib import Path

import pytest

SKILL = Path(__file__).resolve().parents[2] / ".agents/skills/screenquicksplit-experiments"


def check(folder):
    return subprocess.run(
        [sys.executable, "-B", SKILL / "scripts/validate_experiment.py", folder],
        capture_output=True,
        text=True,
        check=False,
    )


@pytest.fixture
def trial(tmp_path):
    folder = tmp_path / "2026-12-18-synthetic"
    folder.mkdir()
    runs = []
    for i, variant in enumerate(["baseline", "candidate", "candidate", "baseline"]):
        path = folder / f"run-{i}.json"
        path.write_text(json.dumps({"callback_ms": i + 1}))
        runs.append(
            dict(id=str(i), variant=variant, build="fixture", status="valid", evidence=path.name)
        )
    data = dict(
        version=1,
        kind="functional",
        revision="fixture",
        environment="offline",
        decision="keep",
        runs=runs,
    )
    (folder / "manifest.json").write_text(json.dumps(data))
    (folder / "RESULTS.md").write_text(
        "## Question\nDid every callback arrive?\n## Method\nABBA simulation.\n"
        "## Results\n4 of 4.\n## Decision\nKeep: all callbacks arrived.\n"
        "## Limitations\nNo hardware.\n"
    )
    return folder, data


def test_invalid_attempt_is_preserved_but_not_counted(trial):
    folder, data = trial
    assert check(folder).returncode == 0
    data["runs"][1].update(status="invalid", reason="Wrong display")
    (folder / "manifest.json").write_text(json.dumps(data))
    result = check(folder)
    assert result.returncode == 1 and "valid candidate" in result.stderr
    data["decision"] = "inconclusive"
    (folder / "manifest.json").write_text(json.dumps(data))
    report = folder / "RESULTS.md"
    report.write_text(
        report.read_text().replace("Keep: all callbacks arrived.", "Inconclusive: wrong display.")
    )
    assert check(folder).returncode == 0


def test_distinct_candidates_cannot_pool_runs(trial):
    folder, data = trial
    data["selected_candidate"] = "pacing"
    data["runs"][1]["arm"] = "pacing"
    data["runs"][2]["arm"] = "headroom"
    (folder / "manifest.json").write_text(json.dumps(data))
    result = check(folder)
    assert result.returncode == 1 and "valid pacing" in result.stderr
    data["runs"][2]["arm"] = "pacing"
    (folder / "manifest.json").write_text(json.dumps(data))
    assert check(folder).returncode == 0


def test_manifest_cannot_promote_interrupted_receipt(trial):
    folder, data = trial
    (folder / "workload.json").write_text("{}")
    run = data["runs"][1]
    run["evidence"] = "run.json"
    (folder / "run.json").write_text(json.dumps(dict(run, arm="candidate", status="invalid")))
    (folder / "manifest.json").write_text(json.dumps(data))
    result = check(folder)
    assert result.returncode == 1 and "runner receipt" in result.stderr


def test_performance_needs_more_than_a_screening_block(trial):
    folder, data = trial
    data["kind"] = "performance"
    (folder / "manifest.json").write_text(json.dumps(data))
    result = check(folder)
    assert result.returncode == 1 and "5 valid baseline" in result.stderr


@pytest.mark.parametrize("path", ["absent", "../outside", "link", "empty", "run-1.json"])
def test_missing_escaped_and_reused_evidence_cannot_substantiate_a_run(trial, path):
    folder, data = trial
    outside = folder.parent / "outside"
    outside.write_text("unrelated")
    (folder / "link").symlink_to(outside)
    (folder / "empty").touch()
    data["runs"][0]["evidence"] = path
    (folder / "manifest.json").write_text(json.dumps(data))
    result = check(folder)
    assert result.returncode == 1 and "evidence" in result.stderr


def test_rejection_cannot_be_mistaken_for_approval(trial):
    folder, _ = trial
    report = folder / "RESULTS.md"
    report.write_text(report.read_text().replace("Keep:", "Do not keep:"))
    result = check(folder)
    assert result.returncode == 1 and "start Decision" in result.stderr


def test_unedited_report_template_is_not_a_result(trial):
    folder, _ = trial
    template = SKILL / "references/results-template.md"
    (folder / "RESULTS.md").write_text(template.read_text())
    result = check(folder)
    assert result.returncode == 1 and "empty section" in result.stderr
