"""Exercise rollback/migration on temporary files; never authorize system changes."""

import json
import plistlib
import shlex
import shutil

import pytest

from tools import display_role as role


@pytest.fixture
def sandbox(tmp_path, monkeypatch):
    target = tmp_path / "override" / "DisplayProductID-a243"
    target.parent.mkdir()
    state = tmp_path / "support" / "setup" / "display-role"
    monkeypatch.setattr(role, "TARGET", target)
    monkeypatch.setattr(role, "STATE", state)
    monkeypatch.setattr(role, "live", lambda: ({"displays": []}, {"is_tv": True}))
    calls = []

    def privilege(command):
        calls.append(command)
        if "/bin/rm " in command:
            target.unlink()
        elif "original.plist" in command:
            target.write_bytes((state / "original.plist").read_bytes())
        else:
            target.write_bytes((state / "television.plist").read_bytes())

    monkeypatch.setattr(role, "privilege", privilege)
    return target, state, calls


def test_original_bytes_preserved_through_prepare_install_restore(sandbox):
    target, state_dir, calls = sandbox
    original = plistlib.dumps(
        {"custom": "retain me", "DisplayIsTV": False}, fmt=plistlib.FMT_BINARY
    )
    target.write_bytes(original)
    state = role.prepare()
    assert (state_dir / "original.plist").read_bytes() == original
    assert role.prepare() == state
    role.install(state)
    assert plistlib.loads(target.read_bytes())["custom"] == "retain me"
    assert plistlib.loads(target.read_bytes())["DisplayIsTV"] is True
    role.restore(state)
    assert target.read_bytes() == original
    assert state["phase"] == "restored"
    assert len(calls) == 2
    assert role.unchanged_guard(state["proposed_sha256"]) in calls[1]
    assert role.unchanged_guard(state["original_sha256"], state_dir / "original.plist") in calls[1]
    role.restore(state)
    assert len(calls) == 2  # Already-restored is idempotent.


def test_absent_original_restores_absence(sandbox):
    target, state_dir, calls = sandbox
    state = role.prepare()
    assert not state["original_exists"]
    assert not (state_dir / "original.plist").exists()
    role.install(state)
    assert target.exists()
    role.restore(state)
    assert not target.exists()
    assert "/bin/rm " + shlex.quote(str(target)) in calls[-1]


@pytest.mark.parametrize("operation", ["install", "restore"])
def test_other_tools_changes_are_never_overwritten(sandbox, operation):
    target, _, calls = sandbox
    state = role.prepare()
    if operation == "restore":
        role.install(state)
    target.write_bytes(b"later edit from another tool")
    before = len(calls)
    with pytest.raises(RuntimeError, match="changed"):
        getattr(role, operation)(state)
    assert target.read_bytes() == b"later edit from another tool"
    assert len(calls) == before


def test_corrupt_original_blocks_restoration(sandbox):
    target, state_dir, calls = sandbox
    target.write_bytes(plistlib.dumps({"before": True}))
    state = role.prepare()
    role.install(state)
    (state_dir / "original.plist").write_bytes(b"corrupt")
    with pytest.raises(RuntimeError, match="Original backup verification"):
        role.restore(state)
    assert len(calls) == 1


def test_migration_preserves_all_receipt_bytes_without_system_change(sandbox, tmp_path):
    target, state_dir, calls = sandbox
    original = plistlib.dumps({"retained": 123}, fmt=plistlib.FMT_BINARY)
    target.write_bytes(original)
    state = role.prepare()
    role.install(state)
    source = tmp_path / "old-build-receipt"
    state_dir.rename(source)
    (source / "latest-status.json").write_text('{"historical":true}\n')
    before = {path.name: path.read_bytes() for path in source.iterdir()}
    count = len(calls)
    assert role.migrate_from(source) == state
    assert {path.name: path.read_bytes() for path in state_dir.iterdir()} == before
    assert {path.name: path.read_bytes() for path in source.iterdir()} == before
    assert len(calls) == count
    assert role.digest(target.read_bytes()) == state["proposed_sha256"]
    role.restore(role.validate_receipt(state_dir))
    assert target.read_bytes() == original


def test_migration_never_overwrites_existing_receipt(sandbox, tmp_path):
    _, state_dir, calls = sandbox
    role.prepare()
    source = tmp_path / "copy"
    shutil.copytree(state_dir, source)
    original = (state_dir / "state.json").read_bytes()
    with pytest.raises(RuntimeError, match="already exists"):
        role.migrate_from(source)
    assert (state_dir / "state.json").read_bytes() == original
    assert calls == []


def test_migration_rejects_corrupt_backup_without_creating_receipt(sandbox, tmp_path):
    target, state_dir, calls = sandbox
    target.write_bytes(plistlib.dumps({"keep": "original"}))
    role.prepare()
    source = tmp_path / "old"
    state_dir.rename(source)
    (source / "original.plist").write_bytes(b"corrupt")
    with pytest.raises(RuntimeError, match="Original backup verification"):
        role.migrate_from(source)
    assert not state_dir.exists()
    assert calls == []


def test_absent_original_migration_remains_restorable(sandbox, tmp_path):
    target, state_dir, _ = sandbox
    state = role.prepare()
    role.install(state)
    source = tmp_path / "old"
    state_dir.rename(source)
    migrated = role.migrate_from(source / "state.json")
    assert migrated["original_sha256"] is None
    role.restore(migrated)
    assert not target.exists()


def test_receipt_symlink_is_rejected(sandbox, tmp_path):
    _, state_dir, _ = sandbox
    role.prepare()
    outside = tmp_path / "external"
    outside.write_text("unrelated")
    (state_dir / "extra").symlink_to(outside)
    with pytest.raises(RuntimeError, match="Unsafe receipt"):
        role.validate_receipt(state_dir)


def test_target_symlink_is_rejected(sandbox, tmp_path):
    target, _, calls = sandbox
    outside = tmp_path / "external"
    outside.write_bytes(plistlib.dumps({}))
    target.symlink_to(outside)
    with pytest.raises(RuntimeError, match="symlink"):
        role.prepare()
    assert calls == []


def test_guard_checks_ancestors_and_hash(sandbox):
    target, _, _ = sandbox
    guard = role.unchanged_guard("a" * 64)
    assert "test ! -L " + shlex.quote(str(target.parent)) in guard
    assert "/usr/bin/shasum -a 256 " + shlex.quote(str(target)) in guard
    with pytest.raises(RuntimeError, match="Invalid receipt hash"):
        role.unchanged_guard("; malformed")


def test_status_does_not_rewrite_receipt(sandbox):
    _, state_dir, _ = sandbox
    role.prepare()
    before = {path.name: path.read_bytes() for path in state_dir.iterdir()}
    assert role.status()["phase"] == "prepared"
    assert {path.name: path.read_bytes() for path in state_dir.iterdir()} == before
    assert json.loads((state_dir / "state.json").read_text())["phase"] == "prepared"
