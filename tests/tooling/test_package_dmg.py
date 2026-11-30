import hashlib
import os
import plistlib
import shutil
import subprocess
from pathlib import Path

import pytest

from tools import package_dmg as dmg


@pytest.fixture
def packaging(tmp_path, monkeypatch):
    source = tmp_path / "source.app"
    source.mkdir()
    (source / "payload").write_text("app")
    output = tmp_path / "dist"
    output.mkdir()
    info = {"version": "1.2.3", "dmg": "ScreenQuickSplit-1.2.3-arm64.dmg"}
    monkeypatch.setattr(dmg, "require_bundle_idle", lambda _: None)
    monkeypatch.setattr(dmg, "verify_application", lambda *args: info)
    monkeypatch.setattr(dmg, "verify_image", lambda *args, **kwargs: None)

    def run(command, **kwargs):
        if command[0] == "/usr/bin/ditto":
            shutil.copytree(command[1], command[2])
        elif command[1] == "create":
            stage = Path(command[command.index("-srcfolder") + 1])
            assert os.readlink(stage / "Applications") == "/Applications"
            assert (stage / "Getting Started.txt").read_text() == dmg.GETTING_STARTED
            assert (stage / "LICENSE.txt").read_bytes() == (dmg.ROOT / "LICENSE").read_bytes()
            assert (stage / dmg.APP_BUNDLE_NAME / "payload").read_text() == "app"
            Path(command[-1]).write_bytes(b"verified image bytes")
        return subprocess.CompletedProcess(command, 0)

    monkeypatch.setattr(dmg.subprocess, "run", run)
    return source, output, info


def test_package_contains_instructions_and_matching_checksum(packaging):
    source, output, info = packaging
    result = dmg.package(source, output)
    assert result.name == info["dmg"]
    digest = hashlib.sha256(result.read_bytes()).hexdigest()
    assert (output / "SHA256SUMS.txt").read_text() == f"{digest}  {result.name}\n"
    assert sorted(p.name for p in output.iterdir()) == ["SHA256SUMS.txt", info["dmg"]]


def test_verification_failure_preserves_previous_outputs(packaging, monkeypatch):
    source, output, info = packaging
    image = output / info["dmg"]
    checksum = output / "SHA256SUMS.txt"
    image.write_bytes(b"previous image")
    checksum.write_bytes(b"previous checksum")

    def fail(*args, **kwargs):
        raise RuntimeError("image validation failed")

    monkeypatch.setattr(dmg, "verify_image", fail)
    with pytest.raises(RuntimeError, match="validation failed"):
        dmg.package(source, output)
    assert image.read_bytes() == b"previous image"
    assert checksum.read_bytes() == b"previous checksum"
    assert len(list(output.iterdir())) == 2


def test_partial_output_publication_rolls_back_both_files(packaging, monkeypatch):
    source, output, info = packaging
    image = output / info["dmg"]
    sums = output / "SHA256SUMS.txt"
    image.write_bytes(b"old image")
    sums.write_bytes(b"old checksum")
    original = Path.replace

    def replace(path, destination):
        if path.name == "SHA256SUMS.txt":
            raise OSError("publication failed")
        return original(path, destination)

    monkeypatch.setattr(Path, "replace", replace)
    with pytest.raises(OSError, match="publication failed"):
        dmg.package(source, output)
    assert image.read_bytes() == b"old image"
    assert sums.read_bytes() == b"old checksum"


def test_wrong_binary_architecture_rejected(tmp_path, monkeypatch):
    monkeypatch.setattr(dmg, "validate_bundle", lambda _: {})
    monkeypatch.setattr(dmg, "metadata", lambda *args, **kwargs: {})
    monkeypatch.setattr(dmg.subprocess, "check_output", lambda *args, **kwargs: "x86_64")
    with pytest.raises(RuntimeError, match="arm64"):
        dmg.verify_application(tmp_path)


@pytest.mark.parametrize("license_state", ["current", "outdated", "missing"])
def test_application_license_must_match_repository(tmp_path, monkeypatch, license_state):
    monkeypatch.setattr(dmg, "validate_bundle", lambda _: {})
    monkeypatch.setattr(dmg, "metadata", lambda *args, **kwargs: {})
    monkeypatch.setattr(dmg.subprocess, "check_output", lambda *args, **kwargs: "arm64")
    license_path = tmp_path / "Contents/Resources/LICENSE.txt"
    license_path.parent.mkdir(parents=True)
    if license_state == "current":
        license_path.write_bytes((dmg.ROOT / "LICENSE").read_bytes())
        assert dmg.verify_application(tmp_path) == {}
    elif license_state == "outdated":
        license_path.write_text("outdated license")
        with pytest.raises(RuntimeError, match="Application license differs"):
            dmg.verify_application(tmp_path)
    else:
        with pytest.raises(FileNotFoundError):
            dmg.verify_application(tmp_path)


def test_mounted_image_detached_after_validation_failure(tmp_path, monkeypatch):
    calls = []
    monkeypatch.setattr(dmg.subprocess, "run", lambda command, **kwargs: calls.append(command))
    monkeypatch.setattr(dmg.os.path, "ismount", lambda _: True)
    with pytest.raises(RuntimeError, match="invalid content"):
        with dmg.mounted(tmp_path / "image.dmg", tmp_path / "mounted"):
            raise RuntimeError("invalid content")
    assert calls[-1][1:3] == ["detach", str(tmp_path / "mounted")]


def test_mounted_content_must_have_exact_manifest(tmp_path, monkeypatch):
    from contextlib import contextmanager

    monkeypatch.setattr(dmg.subprocess, "run", lambda *args, **kwargs: None)
    monkeypatch.setattr(dmg.subprocess, "check_output",
                        lambda *args, **kwargs: plistlib.dumps({"Format": "UDZO"}))

    @contextmanager
    def mount(*args):
        yield tmp_path

    monkeypatch.setattr(dmg, "mounted", mount)
    (tmp_path / "unexpected.txt").touch()
    with pytest.raises(RuntimeError, match="Unexpected image contents"):
        dmg.verify_image(tmp_path / "test.dmg", workspace=tmp_path)


@pytest.mark.parametrize("current_license", [True, False])
def test_mounted_license_must_match_repository(tmp_path, monkeypatch, current_license):
    from contextlib import contextmanager

    monkeypatch.setattr(dmg.subprocess, "run", lambda *args, **kwargs: None)
    monkeypatch.setattr(dmg.subprocess, "check_output",
                        lambda *args, **kwargs: plistlib.dumps({"Format": "UDZO"}))
    monkeypatch.setattr(dmg, "verify_application", lambda *args: {})

    @contextmanager
    def mount(*args):
        yield tmp_path

    monkeypatch.setattr(dmg, "mounted", mount)
    (tmp_path / dmg.APP_BUNDLE_NAME).mkdir()
    (tmp_path / "Applications").symlink_to("/Applications")
    (tmp_path / "Getting Started.txt").write_text(dmg.GETTING_STARTED)
    (tmp_path / "LICENSE.txt").write_bytes(
        (dmg.ROOT / "LICENSE").read_bytes() if current_license else b"outdated license")
    if current_license:
        dmg.verify_image(tmp_path / "test.dmg", workspace=tmp_path)
    else:
        with pytest.raises(RuntimeError, match="DMG license differs"):
            dmg.verify_image(tmp_path / "test.dmg", workspace=tmp_path)
