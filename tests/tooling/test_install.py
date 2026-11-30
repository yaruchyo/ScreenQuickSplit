import shutil
from pathlib import Path
from unittest.mock import Mock

import pytest

from tools import bundles, install


@pytest.fixture
def installation(tmp_path, monkeypatch):
    source = tmp_path / "dist" / bundles.APP_BUNDLE_NAME
    source.mkdir(parents=True)
    (source / "identity").write_text("new")
    directory = tmp_path / "Applications"
    destination = directory / bundles.APP_BUNDLE_NAME
    destination.mkdir(parents=True)
    (destination / "identity").write_text("old")
    validate = Mock()
    signer = Mock()
    idle = Mock()
    monkeypatch.setattr(install, "validate_bundle", validate)
    monkeypatch.setattr(install, "resolve_signing_identity", lambda: signer)
    monkeypatch.setattr(install, "require_application_idle", idle)
    monkeypatch.setattr(install, "copy_bundle", shutil.copytree)
    monkeypatch.setattr(install, "register_installation", Mock())
    monkeypatch.setattr(install, "unregister_installation", Mock())
    return source, directory, destination, validate, signer, idle


def test_install_replaces_old_bundle_without_discoverable_backup(installation):
    source, directory, destination, *_ = installation
    assert install.install(source, directory) == destination
    assert (destination / "identity").read_text() == "new"
    assert list(directory.iterdir()) == [destination]


@pytest.mark.parametrize("stage", ["source", "staged", "installed", "registration"])
def test_failure_preserves_original(installation, stage):
    source, directory, destination, validate, *_ = installation

    def check(bundle):
        failed = ((stage == "source" and bundle == source) or
                  (stage == "staged" and bundle not in (source, destination)) or
                  (stage == "installed" and bundle == destination and
                   (bundle / "identity").read_text() == "new"))
        if failed:
            raise RuntimeError("verification failed")

    validate.side_effect = check
    if stage == "registration":
        install.register_installation.side_effect = [RuntimeError("registration failed"), None]
    with pytest.raises(RuntimeError, match="failed"):
        install.install(source, directory)
    assert (destination / "identity").read_text() == "old"
    assert list(directory.iterdir()) == [destination]


def test_running_helper_after_staging_preserves_original(installation):
    source, directory, destination, _, _, idle = installation
    idle.side_effect = [None, RuntimeError("helper started")]
    with pytest.raises(RuntimeError, match="helper started"):
        install.install(source, directory)
    assert (destination / "identity").read_text() == "old"


def test_failed_restoration_retains_original_bytes(installation, monkeypatch):
    source, directory, _, *_ = installation
    rename = Path.rename

    def fail_restore(path, target):
        if path.name == "rollback.app":
            raise OSError("restore refused")
        return rename(path, target)

    install.register_installation.side_effect = RuntimeError("registration failed")
    monkeypatch.setattr(Path, "rename", fail_restore)
    with pytest.raises(OSError, match="restore refused"):
        install.install(source, directory)
    retained = list(directory.glob(".screenquicksplit-install-*/rollback.app"))
    assert len(retained) == 1
    assert (retained[0] / "identity").read_text() == "old"


def test_symlink_destination_refused(installation, tmp_path):
    source, directory, destination, validate, *_ = installation
    outside = tmp_path / "outside.app"
    destination.rename(outside)
    destination.symlink_to(outside, target_is_directory=True)
    with pytest.raises(RuntimeError, match="symlink"):
        install.install(source, directory)
    validate.assert_not_called()
    assert (outside / "identity").read_text() == "old"
