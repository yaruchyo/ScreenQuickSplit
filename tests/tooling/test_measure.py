import subprocess

import pytest

from tools import measure


@pytest.mark.parametrize(
    "text,expected", [("1:02.50", 62.5), ("1:02:03", 3723), ("1-00:00:01", 86401)]
)
def test_cpu_time_parse(text, expected):
    assert measure.cpu_seconds(text) == expected


def test_bundle_scoped_processes_include_helper_and_explicit_pid(tmp_path, monkeypatch):
    bundle = tmp_path / "ScreenQuickSplit.app"
    output = (
        f"100 1 1024 0:02.00 {bundle}/Contents/MacOS/ScreenQuickSplit\n"
        f"101 1 2048 0:01.00 {bundle}/Contents/Helpers/"
        "Screen Quick Split Helper.app/Contents/MacOS/ScreenQuickSplitHelper\n"
        "102 1 4096 0:03.00 /other/ScreenQuickSplit\n"
        "103 1 4096 0:03.00 /old/python\n"
    )
    monkeypatch.setattr(
        measure.subprocess, "run", lambda *a, **kw: subprocess.CompletedProcess(a, 0, stdout=output)
    )
    rows = measure.processes(bundle, {103})
    assert [row["pid"] for row in rows] == [100, 101, 103]
    assert rows[0]["rss_bytes"] == 1048576
