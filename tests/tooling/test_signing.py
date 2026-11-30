import json
import subprocess
from unittest.mock import Mock

import pytest

from tools import setup_signing, signing

FINGERPRINT = "A" * 40


def test_configured_certificate_survives_and_adhoc_requires_explicit_environment(
    tmp_path, monkeypatch
):
    config = tmp_path / "signing.json"
    monkeypatch.setattr(signing, "configuration_path", lambda: config)
    monkeypatch.setattr(signing, "identities", lambda: {FINGERPRINT: signing.LOCAL_IDENTITY_NAME})
    monkeypatch.delenv("CODE_SIGN_IDENTITY", raising=False)
    with pytest.raises(RuntimeError, match="not configured"):
        signing.resolve_signing_identity()
    config.write_text(
        json.dumps({"version": 1, "fingerprint": FINGERPRINT, "pin_certificate": True})
    )
    assert signing.resolve_signing_identity() == signing.SigningIdentity(FINGERPRINT, True)
    config.unlink()
    monkeypatch.setenv("CODE_SIGN_IDENTITY", "-")
    assert signing.resolve_signing_identity() == signing.SigningIdentity("-")


def test_missing_configured_key_does_not_fallback(tmp_path, monkeypatch):
    config = tmp_path / "signing.json"
    config.write_text(
        json.dumps({"version": 1, "fingerprint": FINGERPRINT, "pin_certificate": True})
    )
    monkeypatch.setattr(signing, "configuration_path", lambda: config)
    monkeypatch.setattr(signing, "identities", dict)
    monkeypatch.delenv("CODE_SIGN_IDENTITY", raising=False)
    with pytest.raises(RuntimeError, match="missing, invalid, or ambiguous"):
        signing.resolve_signing_identity()


def test_local_requirement_uses_stable_certificate_not_code_hash():
    requirement = signing.SigningIdentity(FINGERPRINT, True).requirement(
        "local.screenquicksplit.app")
    assert (
        requirement
        == f'identifier "local.screenquicksplit.app" and certificate leaf = H"{FINGERPRINT}"'
    )
    assert "cdhash" not in requirement


def test_designated_requirement_parses_both_codesign_streams(monkeypatch, tmp_path):
    for stream in ("stdout", "stderr"):
        output = {"stdout": "", "stderr": ""}
        output[stream] = 'Executable=example\ndesignated => identifier "example"\n'
        monkeypatch.setattr(
            signing.subprocess,
            "run",
            lambda *a, _out=output, **kw: subprocess.CompletedProcess(a, 0, **_out),
        )
        assert signing.designated_requirement(tmp_path) == 'identifier "example"'


def test_setup_is_idempotent_and_refuses_identity_rotation(tmp_path, monkeypatch):
    path = tmp_path / "signing.json"
    monkeypatch.setattr(setup_signing, "configuration_path", lambda: path)
    setup_signing.save_configuration(FINGERPRINT, signing.LOCAL_IDENTITY_NAME, local=True)
    original = path.read_bytes()
    setup_signing.save_configuration(FINGERPRINT, signing.LOCAL_IDENTITY_NAME, local=True)
    assert path.read_bytes() == original
    with pytest.raises(RuntimeError, match="different identity"):
        setup_signing.save_configuration("B" * 40, signing.LOCAL_IDENTITY_NAME, local=True)
    assert path.read_bytes() == original


def test_explicit_create_keeps_configured_key_even_with_environment_override(tmp_path, monkeypatch):
    path = tmp_path / "signing.json"
    path.write_text(json.dumps({"version": 1, "fingerprint": FINGERPRINT, "pin_certificate": True}))
    monkeypatch.setattr(setup_signing, "configuration_path", lambda: path)
    monkeypatch.setattr(
        setup_signing, "identities", lambda: {FINGERPRINT: signing.LOCAL_IDENTITY_NAME}
    )
    monkeypatch.setenv("CODE_SIGN_IDENTITY", "-")
    commands = Mock(side_effect=AssertionError("Setup should not write Keychain"))
    monkeypatch.setattr(setup_signing.subprocess, "run", commands)
    setup_signing.create_local()
    commands.assert_not_called()
