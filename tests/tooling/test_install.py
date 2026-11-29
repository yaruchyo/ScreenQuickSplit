import shutil
from unittest.mock import Mock

import pytest

from tools import bundles, install


@pytest.fixture
def installation(tmp_path, monkeypatch):
    source = tmp_path / "dist/ScreenQuickSplit.app"
    source.mkdir(parents=True)
    (source / "identity").write_text("new")
    directory = tmp_path / "Applications"
    destination = directory / "ScreenQuickSplit.app"
    destination.mkdir(parents=True)
    (destination / "identity").write_text("old")
    (destination / "precious-original").write_bytes(b"old bundle contents")
    validate = Mock(return_value={})
    signer = Mock()
    verify = Mock()
    idle = Mock()
    monkeypatch.setattr(install, "validate_bundle", validate)
    monkeypatch.setattr(install, "resolve_signing_identity", lambda: signer)
    monkeypatch.setattr(
        install, "requirements", lambda _: ("outer certificate", "helper certificate")
    )
    monkeypatch.setattr(install, "verify_identity", verify)
    monkeypatch.setattr(install, "require_application_idle", idle)
    return source, directory, destination, validate, signer, verify, idle


def test_staged_install_retains_original_backup(installation):
    source, directory, destination, validate, signer, verify, idle = installation
    assert install.install(source, directory) == destination
    assert (destination / "identity").read_text() == "new"
    backups = list(directory.glob(".ScreenQuickSplit-previous-*.app"))
    assert len(backups) == 1
    assert (backups[0] / "precious-original").read_bytes() == b"old bundle contents"
    assert (backups[0] / "identity").read_text() == "old"
    assert validate.call_args_list[0].args == (source,)
    assert any(call.kwargs == {"allow_previous": True} for call in validate.call_args_list)
    assert signer.verify.call_count == 2
    assert signer.verify.call_args_list[1].args == (bundles.helper_path(source),)
    assert verify.call_count >= 4
    assert idle.call_count == 2


def test_post_replacement_failure_restores_untouched_old_bundle(installation):
    source, directory, destination, validate, _, _, _ = installation

    def check(bundle, **kwargs):
        if bundle == destination and (bundle / "identity").read_text() == "new":
            raise RuntimeError("simulated final verification failure")
        return {}

    validate.side_effect = check
    with pytest.raises(RuntimeError, match="simulated final"):
        install.install(source, directory)
    assert (destination / "identity").read_text() == "old"
    assert (destination / "precious-original").read_bytes() == b"old bundle contents"
    assert list(directory.iterdir()) == [destination]


def test_staged_verification_failure_never_moves_original(installation):
    source, directory, destination, validate, _, _, _ = installation

    def check(bundle, **kwargs):
        if bundle not in (source, destination):
            raise RuntimeError("staged invalid")
        return {}

    validate.side_effect = check
    with pytest.raises(RuntimeError, match="staged invalid"):
        install.install(source, directory)
    assert (destination / "precious-original").read_bytes() == b"old bundle contents"
    assert list(directory.iterdir()) == [destination]


def test_identity_mismatch_never_moves_original(installation):
    source, directory, destination, _, _, verify, _ = installation
    verify.side_effect = RuntimeError("certificate mismatch")
    with pytest.raises(RuntimeError, match="certificate mismatch"):
        install.install(source, directory)
    assert (destination / "identity").read_text() == "old"
    assert list(directory.iterdir()) == [destination]


def test_running_process_after_staging_never_moves_original(installation):
    source, directory, destination, _, _, _, idle = installation
    idle.side_effect = [None, RuntimeError("helper started")]
    with pytest.raises(RuntimeError, match="helper started"):
        install.install(source, directory)
    assert (destination / "identity").read_text() == "old"


def test_symlink_destination_refused_before_validation(installation, tmp_path):
    source, directory, destination, validate, _, _, _ = installation
    outside = tmp_path / "outside.app"
    shutil.move(destination, outside)
    destination.symlink_to(outside, target_is_directory=True)
    with pytest.raises(RuntimeError, match="symlink"):
        install.install(source, directory)
    validate.assert_not_called()
    assert (outside / "identity").read_text() == "old"
