"""Reversible Dell U3425WE TV-role prerequisite with a durable rollback receipt.

build compiles a read-only probe under build/tools. status reads runtime/file state
and requires that probe. prepare writes a durable backup; install/restore explicitly
request macOS administrator authorization. --migrate-from copies and verifies an old
receipt without changing the override. Installed bytes do not prove runtime eligibility.
"""

import argparse
import fcntl
import hashlib
import json
import os
import plistlib
import re
import shlex
import shutil
import subprocess
import tempfile
from contextlib import contextmanager
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
STATE = Path.home() / "Library/Application Support/ScreenQuickSplit/setup/display-role"
TARGET = Path(
    "/Library/Displays/Contents/Resources/Overrides/DisplayVendorID-10ac/DisplayProductID-a243"
)
VENDOR, PRODUCT = 0x10AC, 0xA243
PROBE = ROOT / "build/tools/DisplayRoleProbe"
PROBE_SOURCE = ROOT / "tools/native/DisplayRoleProbe.m"


def digest(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def assert_safe_path(path: Path) -> None:
    for item in (path, *path.parents):
        if item.is_symlink():
            raise RuntimeError(f"Refusing symlink in path: {item}")


def assert_path() -> None:
    assert_safe_path(TARGET)
    if TARGET.exists() and not TARGET.is_file():
        raise RuntimeError("Override path is not a regular file")


def build_probe() -> Path:
    assert_safe_path(PROBE)
    PROBE.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".display-role-build-", dir=PROBE.parent) as folder:
        binary = Path(folder) / PROBE.name
        subprocess.run(
            [
                "/usr/bin/xcrun",
                "clang",
                "-fobjc-arc",
                "-framework",
                "AppKit",
                "-framework",
                "CoreGraphics",
                str(PROBE_SOURCE),
                "-o",
                str(binary),
            ],
            check=True,
        )
        binary.replace(PROBE)
    return PROBE


def live() -> tuple[dict, dict]:
    assert_safe_path(PROBE)
    if not PROBE.is_file() or PROBE.stat().st_mtime_ns < PROBE_SOURCE.stat().st_mtime_ns:
        raise RuntimeError("Run python3 tools/display_role.py build first (local compilation only)")
    reply = json.loads(subprocess.check_output([str(PROBE)], text=True, timeout=20))
    # A display can appear in both collections during native role transitions.
    matches = {
        display["id"]: display
        for display in reply["displays"] + reply["independent_outputs"]
        if display["vendor"] == VENDOR
        and display["product"] == PRODUCT
        and not display.get("builtin")
    }
    if len(matches) != 1:
        raise RuntimeError("Expected exactly one connected Dell U3425WE with verified model ID")
    return reply, next(iter(matches.values()))


def validate_receipt(folder: Path) -> dict:
    """Validate a historical or current receipt and its original/proposed bytes."""
    assert_safe_path(folder)
    for item in folder.rglob("*"):
        if item.is_symlink() or not (item.is_file() or item.is_dir()):
            raise RuntimeError(f"Unsafe receipt entry: {item}")
    state = json.loads((folder / "state.json").read_text())
    if state.get("target") != str(TARGET) or (state.get("vendor"), state.get("product")) != (
        VENDOR,
        PRODUCT,
    ):
        raise RuntimeError("Receipt does not identify the expected Dell override")
    if state.get("phase") not in {"prepared", "installed", "restored"}:
        raise RuntimeError("Invalid receipt phase")
    if type(state.get("original_exists")) is not bool:
        raise RuntimeError("Invalid original-file receipt")
    proposed = (folder / "television.plist").read_bytes()
    if digest(proposed) != state.get("proposed_sha256"):
        raise RuntimeError("Prepared override verification failed")
    values = plistlib.loads(proposed)
    if not isinstance(values, dict) or any(
        values.get(key) != value
        for key, value in {
            "DisplayVendorID": VENDOR,
            "DisplayProductID": PRODUCT,
            "DisplayIsTV": True,
        }.items()
    ):
        raise RuntimeError("Prepared override does not contain the expected TV-role classification")
    original = folder / "original.plist"
    if state["original_exists"]:
        if not original.is_file() or digest(original.read_bytes()) != state.get("original_sha256"):
            raise RuntimeError("Original backup verification failed")
        for field in ("original_uid", "original_gid", "original_mode"):
            if type(state.get(field)) is not int or state[field] < 0:
                raise RuntimeError(f"Invalid receipt metadata: {field}")
        if state["original_mode"] > 0o7777:
            raise RuntimeError("Invalid original-file mode")
    elif original.exists() or any(
        state.get(key) is not None
        for key in (
            "original_sha256",
            "original_uid",
            "original_gid",
            "original_mode",
        )
    ):
        raise RuntimeError("Absent-original receipt unexpectedly contains original bytes/metadata")
    return state


@contextmanager
def state_lock():
    assert_safe_path(STATE)
    STATE.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    lock = STATE.parent / ".display-role.lock"
    assert_safe_path(lock)
    with lock.open("a") as stream:
        os.chmod(lock, 0o600)
        fcntl.flock(stream, fcntl.LOCK_EX)
        yield


def save_state(state: dict) -> None:
    assert_safe_path(STATE / "state.json")
    with tempfile.NamedTemporaryFile(mode="w", prefix=".state-", dir=STATE, delete=False) as stream:
        temporary = Path(stream.name)
        json.dump(state, stream, indent=2)
        stream.write("\n")
        stream.flush()
        os.fsync(stream.fileno())
    try:
        temporary.replace(STATE / "state.json")
    finally:
        temporary.unlink(missing_ok=True)


def migrate_from(source: Path) -> dict:
    """Copy a verified receipt verbatim; refuse even an empty existing destination."""
    source = source.expanduser().absolute()
    if source.name == "state.json":
        source = source.parent
    with state_lock():
        if STATE.exists():
            raise RuntimeError(f"Durable receipt already exists; nothing was overwritten: {STATE}")
        state = validate_receipt(source)
        with tempfile.TemporaryDirectory(prefix=".display-role-migrate-", dir=STATE.parent) as temp:
            staged = Path(temp) / "receipt"
            shutil.copytree(source, staged)
            if validate_receipt(staged) != state:
                raise RuntimeError("Copied receipt verification failed")
            for item in source.rglob("*"):
                if item.is_file():
                    copied = staged / item.relative_to(source)
                    if item.read_bytes() != copied.read_bytes():
                        raise RuntimeError(f"Receipt changed during migration: {item}")
            staged.chmod(0o700)
            for item in staged.rglob("*"):
                item.chmod(0o700 if item.is_dir() else 0o600)
            # All mutating commands hold the same lock. Never merge or replace receipts.
            if STATE.exists():
                raise RuntimeError(f"Durable receipt already exists: {STATE}")
            staged.rename(STATE)
        validate_receipt(STATE)
        return state


def prepare() -> dict:
    assert_path()
    if STATE.exists():
        state = validate_receipt(STATE)
        if state["phase"] == "restored":
            raise RuntimeError(
                "Previous setup restored; archive its durable receipt before preparing"
            )
        return state  # Preserve the first original backup across repeated setup commands.
    reply, _ = live()
    original = TARGET.read_bytes() if TARGET.exists() else None
    values = plistlib.loads(original) if original is not None else {}
    if not isinstance(values, dict):
        raise RuntimeError("Existing override is not a plist dictionary")
    values.update(DisplayVendorID=VENDOR, DisplayProductID=PRODUCT, DisplayIsTV=True)
    proposed = plistlib.dumps(values, fmt=plistlib.FMT_XML, sort_keys=True)
    stat = TARGET.stat() if TARGET.exists() else None
    state = {
        "target": str(TARGET),
        "vendor": VENDOR,
        "product": PRODUCT,
        "phase": "prepared",
        "original_exists": original is not None,
        "original_sha256": digest(original) if original is not None else None,
        "original_uid": stat.st_uid if stat else None,
        "original_gid": stat.st_gid if stat else None,
        "original_mode": (stat.st_mode & 0o7777) if stat else None,
        "proposed_sha256": digest(proposed),
        "baseline": reply,
        "note": "Installed file is not proof of runtime classification or window presentation.",
    }
    STATE.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    with tempfile.TemporaryDirectory(prefix=".display-role-prepare-", dir=STATE.parent) as temp:
        staged = Path(temp) / "receipt"
        staged.mkdir(mode=0o700)
        if original is not None:
            (staged / "original.plist").write_bytes(original)
        (staged / "television.plist").write_bytes(proposed)
        (staged / "state.json").write_text(json.dumps(state, indent=2) + "\n")
        for item in staged.iterdir():
            item.chmod(0o600)
        validate_receipt(staged)
        if STATE.exists():
            raise RuntimeError(f"Receipt already exists: {STATE}")
        staged.rename(STATE)
    return state


def privilege(command: str) -> None:
    script = "do shell script " + json.dumps(command) + " with administrator privileges"
    subprocess.run(["/usr/bin/osascript", "-e", script], check=True, timeout=180)


def check_state(state: dict) -> None:
    if validate_receipt(STATE) != state:
        raise RuntimeError("Receipt changed during operation")
    assert_path()


def unchanged_guard(expected_hash: str | None, path: Path | None = None) -> str:
    path = TARGET if path is None else path
    quoted = shlex.quote(str(path))
    ancestors = " && ".join(f"test ! -L {shlex.quote(str(p))}" for p in (path, *path.parents))
    if expected_hash is None:
        return f"{ancestors} && test ! -e {quoted}"
    if not re.fullmatch(r"[a-f0-9]{64}", expected_hash):
        raise RuntimeError("Invalid receipt hash")
    return (
        f"{ancestors} && test -f {quoted} && test "
        f"\"$(/usr/bin/shasum -a 256 {quoted} | /usr/bin/cut -d ' ' -f 1)\" "
        f"= {shlex.quote(expected_hash)}"
    )


def install(state: dict) -> None:
    check_state(state)
    live()  # Reconfirm the model before changing model-wide settings.
    current = digest(TARGET.read_bytes()) if TARGET.exists() else None
    if current == state["proposed_sha256"]:
        state["phase"] = "installed"
        save_state(state)
        return
    if current != state["original_sha256"]:
        raise RuntimeError("System override changed since preparation; refusing to overwrite")
    proposed = STATE / "television.plist"
    privilege(
        " && ".join(
            [
                unchanged_guard(current),
                unchanged_guard(state["proposed_sha256"], proposed),
                f"/bin/mkdir -p {shlex.quote(str(TARGET.parent))}",
                "/usr/bin/install -o root -g wheel -m 0644 "
                f"{shlex.quote(str(proposed))} {shlex.quote(str(TARGET))}",
            ]
        )
    )
    if digest(TARGET.read_bytes()) != state["proposed_sha256"]:
        raise RuntimeError("Installed override verification failed")
    state["phase"] = "installed"
    save_state(state)


def restore(state: dict) -> None:
    check_state(state)
    current = digest(TARGET.read_bytes()) if TARGET.exists() else None
    if current == state["original_sha256"]:
        state["phase"] = "restored"
        save_state(state)
        return
    if current != state["proposed_sha256"]:
        raise RuntimeError("Override changed by another tool; refusing to overwrite or delete it")
    if state["original_exists"]:
        original = STATE / "original.plist"
        action = (
            unchanged_guard(state["original_sha256"], original) + " && "
            f"/usr/bin/install -o {state['original_uid']} -g {state['original_gid']} "
            f"-m {state['original_mode']:04o} "
            f"{shlex.quote(str(original))} {shlex.quote(str(TARGET))}"
        )
    else:
        action = f"/bin/rm {shlex.quote(str(TARGET))}"
    privilege(unchanged_guard(current) + " && " + action)
    restored = digest(TARGET.read_bytes()) if TARGET.exists() else None
    if restored != state["original_sha256"]:
        raise RuntimeError("Restored override verification failed")
    state["phase"] = "restored"
    save_state(state)


def status() -> dict:
    assert_path()
    reply, dell = live()
    report = {
        "runtime_dell": dell,
        "runtime": reply,
        "receipt_directory": str(STATE),
        "override_present": TARGET.exists(),
        "override_requests_tv": plistlib.loads(TARGET.read_bytes()).get("DisplayIsTV")
        if TARGET.exists()
        else None,
        "classification_gate_passed": dell.get("is_tv") is True,
        "native_picker_tested": False,
        "split_topology_tested": False,
    }
    if STATE.exists():
        report["phase"] = validate_receipt(STATE)["phase"]
    return report


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "action", nargs="?", choices=("build", "prepare", "install", "status", "restore")
    )
    parser.add_argument(
        "--migrate-from",
        type=Path,
        metavar="OLD_RECEIPT_DIRECTORY",
        help="Copy a verified receipt into Application Support; no system changes",
    )
    args = parser.parse_args()
    if bool(args.action) == bool(args.migrate_from):
        parser.error("Choose one action or --migrate-from OLD_RECEIPT_DIRECTORY")
    if os.geteuid() == 0:
        parser.error("Run as the normal user; install/restore use a macOS authorization dialog.")
    if args.migrate_from:
        state = migrate_from(args.migrate_from)
        print(
            json.dumps(
                {
                    "receipt_directory": str(STATE),
                    "phase": state["phase"],
                    "copied_from": str(args.migrate_from),
                    "system_modified": False,
                },
                indent=2,
            )
        )
    elif args.action == "build":
        print(f"Built {build_probe()}")
    elif args.action == "status":
        print(json.dumps(status(), indent=2))
    else:
        with state_lock():
            state = prepare() if args.action in ("prepare", "install") else validate_receipt(STATE)
            if args.action == "install":
                install(state)
            elif args.action == "restore":
                restore(state)
        print(
            json.dumps(
                {"phase": state["phase"], "target": str(TARGET), "receipt_directory": str(STATE)},
                indent=2,
            )
        )


if __name__ == "__main__":
    main()
