"""Bundle manifests and path/process checks shared by build and installation."""

import os
import plistlib
import subprocess
from pathlib import Path

APP_NAME = "ScreenQuickSplit"
APP_BUNDLE_ID = "local.dellquicksplit.app"
HELPER_NAME = "DQSComposeV1"
CURRENT_HELPERS = {HELPER_NAME: "local.dellquicksplit.legacy-session"}
PREVIOUS_HELPERS = {
    **CURRENT_HELPERS,
    "DellQuickSplitSession": "local.dellquicksplit.session",
    "DellQuickSplitHelper": "local.dellquicksplit.helper",
}


def reject_symlink_ancestors(path: Path) -> None:
    for item in (path, *path.parents):
        if item.is_symlink():
            raise RuntimeError(f"Refusing symlink in path: {item}")


def helper_path(bundle: Path, name: str = HELPER_NAME) -> Path:
    return bundle / "Contents/Helpers" / f"{name}.app"


def _metadata(bundle: Path, name: str, identifier: str, *, exact_name: bool = True) -> dict:
    info = plistlib.loads((bundle / "Contents/Info.plist").read_bytes())
    expected = {
        "CFBundleIdentifier": identifier,
        "CFBundleExecutable": name,
        "CFBundlePackageType": "APPL",
    }
    if exact_name:
        expected.update(CFBundleName=name, CFBundleDisplayName=name)
    if any(info.get(key) != value for key, value in expected.items()):
        raise RuntimeError(f"Unexpected bundle identity at {bundle}")
    binary = bundle / "Contents/MacOS" / name
    if binary.is_symlink() or not binary.is_file() or not os.access(binary, os.X_OK):
        raise RuntimeError(f"Missing or non-executable bundle binary: {binary}")
    return info


def validate_bundle(bundle: Path, *, allow_previous: bool = False) -> dict:
    """Validate the one-helper native package, or an explicitly allowed old installation."""
    reject_symlink_ancestors(bundle)
    helpers = bundle / "Contents/Helpers"
    if not helpers.is_dir() or helpers.is_symlink():
        raise RuntimeError(f"Missing or symlinked Helpers directory: {bundle}")
    names = {item.name for item in helpers.iterdir()}
    current = {f"{name}.app" for name in CURRENT_HELPERS}
    previous = {f"{name}.app" for name in PREVIOUS_HELPERS}
    if names == current:
        manifest = CURRENT_HELPERS
    elif allow_previous and names == previous:
        manifest = PREVIOUS_HELPERS
    else:
        raise RuntimeError(f"Unexpected helper manifest at {bundle}: {sorted(names)}")
    # Old PyInstaller bundles contain internal framework aliases. They are accepted
    # only for rollback/upgrade; neither manifest accepts links escaping the bundle.
    for item in bundle.rglob("*"):
        if item.is_symlink():
            if manifest is CURRENT_HELPERS or not item.resolve().is_relative_to(bundle.resolve()):
                raise RuntimeError(f"Unsafe bundle symlink: {item}")
            if not item.exists():
                raise RuntimeError(f"Broken bundle symlink: {item}")
    info = _metadata(bundle, APP_NAME, APP_BUNDLE_ID)
    if manifest is CURRENT_HELPERS:
        allowed = {"Info.plist", "MacOS", "Resources", "Helpers", "_CodeSignature"}
        if any(item.name not in allowed for item in (bundle / "Contents").iterdir()):
            raise RuntimeError("Native package contains unexpected runtime components")
        if {item.name for item in (bundle / "Contents/MacOS").iterdir()} != {APP_NAME}:
            raise RuntimeError("Native package must contain only its application executable")
    for name, identifier in manifest.items():
        helper = helper_path(bundle, name)
        reject_symlink_ancestors(helper)
        _metadata(helper, name, identifier, exact_name=name == HELPER_NAME)
        subprocess.run(["/usr/bin/codesign", "--verify", "--strict", str(helper)], check=True)
    subprocess.run(
        ["/usr/bin/codesign", "--verify", "--deep", "--strict", str(bundle)],
        check=True,
    )
    return info


def require_bundle_idle(bundle: Path) -> None:
    """Refuse replacing this exact bundle; an installed copy elsewhere may run."""
    result = subprocess.run(
        ["/bin/ps", "-ww", "-axo", "pid=,comm="],
        check=True,
        capture_output=True,
        text=True,
    )
    prefix = str(bundle.absolute()) + "/"
    for line in result.stdout.splitlines():
        parts = line.strip().split(None, 1)
        if len(parts) == 2 and parts[1].startswith(prefix):
            raise RuntimeError(
                f"Quit the running bundle before replacing it: {bundle} (PID {parts[0]})"
            )


def require_application_idle() -> None:
    """Installer guard covers both generations, including independently launched helpers."""
    for name in (APP_NAME, *PREVIOUS_HELPERS):
        result = subprocess.run(["/usr/bin/pgrep", "-x", name], capture_output=True)
        if result.returncode == 0:
            raise RuntimeError(
                f"Quit {APP_NAME} and its helpers before installing: {name} is running"
            )
        if result.returncode != 1:
            raise RuntimeError(f"Cannot determine whether {name} is running")
