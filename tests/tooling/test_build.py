"""Failed compilation/signing must leave an existing local build intact."""

import shutil
import subprocess
from unittest.mock import Mock

import pytest

from tools import build, bundles


@pytest.fixture
def project(tmp_path, monkeypatch):
    root = tmp_path / "project"
    resources = root / "resources/macos"
    shutil.copytree(build.ROOT / "resources/macos", resources)
    bundle = root / "dist/ScreenQuickSplit.app"
    bundle.mkdir(parents=True)
    (bundle / "old-build").write_bytes(b"retain previous local build")
    binaries = root / "build/swift/arm64-apple-macosx/release"
    binaries.mkdir(parents=True)
    for name in (bundles.APP_NAME, bundles.HELPER_NAME):
        (binaries / name).write_bytes(b"new native product")
    signer = Mock()
    monkeypatch.setattr(build, "ROOT", root)
    monkeypatch.setattr(build, "resolve_signing_identity", lambda: signer)
    monkeypatch.setattr(build, "require_bundle_idle", Mock())
    monkeypatch.setattr(build, "validate_bundle", Mock())
    commands = []

    def run(command, **kwargs):
        commands.append(command)
        return subprocess.CompletedProcess(command, 0, stdout=str(binaries) + "\n")

    monkeypatch.setattr(build.subprocess, "run", run)
    return bundle, signer, commands


def test_signing_failure_preserves_previous_build(project):
    bundle, signer, _ = project
    signer.sign.side_effect = RuntimeError("signing unavailable")
    with pytest.raises(RuntimeError, match="signing unavailable"):
        build.build()
    assert (bundle / "old-build").read_bytes() == b"retain previous local build"
    assert list(bundle.parent.iterdir()) == [bundle]


def test_build_inside_out_and_uses_clt_backend(project):
    bundle, signer, commands = project
    assert build.build() == bundle
    signed = [call.args[0] for call in signer.sign.call_args_list]
    assert signed[0] == bundles.helper_path(signed[1])
    assert commands[0][-2:] == ["--build-system", "native"]
    assert not (bundle / "old-build").exists()
    assert (bundle / "Contents/MacOS/ScreenQuickSplit").read_bytes() == b"new native product"


def test_compilation_failure_preserves_previous_build(project, monkeypatch):
    bundle, signer, _ = project
    monkeypatch.setattr(
        build.subprocess,
        "run",
        Mock(
            side_effect=subprocess.CalledProcessError(
                1,
                ["swift", "build"],
            )
        ),
    )
    with pytest.raises(subprocess.CalledProcessError):
        build.build()
    assert (bundle / "old-build").read_bytes() == b"retain previous local build"
    signer.sign.assert_not_called()
