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
    shutil.copy2(build.ROOT / "LICENSE", root / "LICENSE")
    bundle = root / "dist" / bundles.APP_BUNDLE_NAME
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
    def run(command, **kwargs):
        return subprocess.CompletedProcess(command, 0, stdout=str(binaries) + "\n")

    monkeypatch.setattr(build.subprocess, "run", run)
    return bundle, signer


@pytest.mark.parametrize("failure", ["compilation", "signing"])
def test_failed_build_preserves_previous_bundle(project, monkeypatch, failure):
    bundle, signer = project
    error = RuntimeError(f"{failure} unavailable")
    if failure == "signing":
        signer.sign.side_effect = error
    else:
        monkeypatch.setattr(build.subprocess, "run", Mock(side_effect=error))
    with pytest.raises(RuntimeError, match=failure):
        build.build()
    assert (bundle / "old-build").read_bytes() == b"retain previous local build"
    assert list(bundle.parent.iterdir()) == [bundle]
    if failure == "compilation":
        signer.sign.assert_not_called()


def test_build_signs_inside_out_and_replaces_previous_bundle(project):
    bundle, signer = project
    assert build.build() == bundle
    signed = [call.args[0] for call in signer.sign.call_args_list]
    assert signed[0] == bundles.helper_path(signed[1])
    assert not (bundle / "old-build").exists()
    assert (bundle / "Contents/MacOS" / bundles.APP_NAME).read_bytes() == b"new native product"
