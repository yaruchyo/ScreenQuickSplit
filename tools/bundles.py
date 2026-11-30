"""Bundle manifests and path/process checks shared by build and installation."""

import os
import plistlib
import subprocess
from pathlib import Path

APP_NAME = "ScreenQuickSplit"
APP_DISPLAY_NAME = "Screen Quick Split"
APP_SHORT_NAME = "Quick Split"
APP_BUNDLE_NAME = f"{APP_DISPLAY_NAME}.app"
APP_BUNDLE_ID = "local.screenquicksplit.app"
HELPER_NAME = "ScreenQuickSplitHelper"
HELPER_DISPLAY_NAME = "Screen Quick Split Helper"
HELPER_SHORT_NAME = "SQS Helper"
HELPER_BUNDLE_NAME = f"{HELPER_DISPLAY_NAME}.app"
CURRENT_HELPERS = {HELPER_NAME: "local.screenquicksplit.helper"}


def reject_symlink_ancestors(path: Path) -> None:
    for item in (path, *path.parents):
        if item.is_symlink():
            raise RuntimeError(f"Refusing symlink in path: {item}")


def helper_path(bundle: Path) -> Path:
    return bundle / "Contents/Helpers" / HELPER_BUNDLE_NAME


def _metadata(bundle: Path, name: str, identifier: str,
              *, allowed_names: set[tuple[str, str]]) -> dict:
    info = plistlib.loads((bundle / "Contents/Info.plist").read_bytes())
    expected = {
        "CFBundleIdentifier": identifier,
        "CFBundleExecutable": name,
        "CFBundlePackageType": "APPL",
    }
    if (any(info.get(key) != value for key, value in expected.items())
            or (info.get("CFBundleName"), info.get("CFBundleDisplayName")) not in allowed_names):
        raise RuntimeError(f"Unexpected bundle identity at {bundle}")
    binary = bundle / "Contents/MacOS" / name
    if binary.is_symlink() or not binary.is_file() or not os.access(binary, os.X_OK):
        raise RuntimeError(f"Missing or non-executable bundle binary: {binary}")
    return info


def validate_bundle(bundle: Path) -> dict:
    """Validate the current native package and its exact identity."""
    reject_symlink_ancestors(bundle)
    helpers = bundle / "Contents/Helpers"
    if not helpers.is_dir() or helpers.is_symlink():
        raise RuntimeError(f"Missing or symlinked Helpers directory: {bundle}")
    names = {item.name for item in helpers.iterdir()}
    if names != {HELPER_BUNDLE_NAME}:
        raise RuntimeError(f"Unexpected helper manifest at {bundle}: {sorted(names)}")
    for item in bundle.rglob("*"):
        if item.is_symlink():
            raise RuntimeError(f"Unsafe bundle symlink: {item}")
    app_names = {(APP_SHORT_NAME, APP_DISPLAY_NAME)}
    info = _metadata(bundle, APP_NAME, APP_BUNDLE_ID, allowed_names=app_names)
    allowed = {"Info.plist", "MacOS", "Resources", "Helpers", "_CodeSignature"}
    if any(item.name not in allowed for item in (bundle / "Contents").iterdir()):
        raise RuntimeError("Native package contains unexpected runtime components")
    if {item.name for item in (bundle / "Contents/MacOS").iterdir()} != {APP_NAME}:
        raise RuntimeError("Native package must contain only its application executable")
    for name, identifier in CURRENT_HELPERS.items():
        helper = helper_path(bundle)
        reject_symlink_ancestors(helper)
        _metadata(helper, name, identifier,
                  allowed_names={(HELPER_SHORT_NAME, HELPER_DISPLAY_NAME)})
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
    """Refuse replacing running application or helper code."""
    for name in (APP_NAME, HELPER_NAME):
        result = subprocess.run(["/usr/bin/pgrep", "-x", name], capture_output=True)
        if result.returncode == 0:
            raise RuntimeError(
                f"Quit {APP_NAME} and its helpers before installing: {name} is running"
            )
        if result.returncode != 1:
            raise RuntimeError(f"Cannot determine whether {name} is running")
