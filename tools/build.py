"""Compile SwiftPM release products and assemble dist/Screen Quick Split.app.

Requires macOS Command Line Tools and the configured signing identity. This only
writes repository build/dist artifacts and never installs or launches the app.
"""

import argparse
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from tools.bundles import (  # noqa: E402
    APP_BUNDLE_NAME,
    APP_NAME,
    HELPER_NAME,
    helper_path,
    reject_symlink_ancestors,
    require_bundle_idle,
    validate_bundle,
)
from tools.signing import resolve_signing_identity  # noqa: E402


def assemble(bundle: Path, binaries: Path, resources: Path, license_file: Path) -> None:
    """Assemble the native app and its helper into a new staging location."""
    for app, executable, metadata in (
        (bundle, APP_NAME, "AppInfo.plist"),
        (helper_path(bundle), HELPER_NAME, "HelperInfo.plist"),
    ):
        macos = app / "Contents/MacOS"
        macos.mkdir(parents=True)
        shutil.copy2(binaries / executable, macos / executable)
        (macos / executable).chmod(0o755)
        shutil.copy2(resources / metadata, app / "Contents/Info.plist")
    icons = bundle / "Contents/Resources"
    icons.mkdir()
    shutil.copy2(resources / "ScreenQuickSplit.icns", icons / "ScreenQuickSplit.icns")
    shutil.copy2(license_file, icons / "LICENSE.txt")


def release_binaries(output: str, scratch: Path) -> Path:
    path = Path(output.strip())
    if not path.is_absolute() or not path.resolve().is_relative_to(scratch.resolve()):
        raise RuntimeError(f"SwiftPM returned a binary directory outside the scratch path: {path}")
    for name in (APP_NAME, HELPER_NAME):
        binary = path / name
        if not binary.is_file() or not binary.resolve().is_relative_to(scratch.resolve()):
            raise RuntimeError(f"Missing or unsafe SwiftPM product: {binary}")
    return path


def build() -> Path:
    signer = resolve_signing_identity()  # Fail before changing any build artifacts.
    bundle = ROOT / "dist" / APP_BUNDLE_NAME
    scratch = ROOT / "build/swift"
    for path in (bundle, scratch):
        reject_symlink_ancestors(path)
        require_bundle_idle(path)
    resources = ROOT / "resources/macos"
    license_file = ROOT / "LICENSE"
    if not license_file.is_file():
        raise RuntimeError(f"Missing distribution license: {license_file}")
    for name in ("AppInfo.plist", "HelperInfo.plist", "ScreenQuickSplit.icns"):
        if not (resources / name).is_file():
            raise RuntimeError(f"Missing bundle resource: {resources / name}")
    # New toolchains default to Swift Build, which requires full Xcode. The native
    # backend also works with Command Line Tools and the package's Swift 5.9 floor.
    command = [
        "/usr/bin/xcrun",
        "swift",
        "build",
        "-c",
        "release",
        "--scratch-path",
        str(scratch),
        "--build-system",
        "native",
    ]
    subprocess.run(command, cwd=ROOT, check=True)
    binaries = release_binaries(
        subprocess.run(
            [*command, "--show-bin-path"],
            cwd=ROOT,
            check=True,
            capture_output=True,
            text=True,
        ).stdout,
        scratch,
    )
    bundle.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".screenquicksplit-build-", dir=bundle.parent) as temp:
        staged = Path(temp) / bundle.name
        assemble(staged, binaries, resources, license_file)
        signer.sign(helper_path(staged))  # Nested code first, then the containing application.
        signer.sign(staged)
        validate_bundle(staged)
        require_bundle_idle(bundle)
        previous = Path(temp) / "previous.app"
        if bundle.exists():
            bundle.rename(previous)
        try:
            staged.rename(bundle)
        except Exception:
            if previous.exists():
                previous.rename(bundle)
            raise
    return bundle


def main() -> None:
    argparse.ArgumentParser(description=__doc__).parse_args()
    if sys.platform != "darwin":
        raise SystemExit("The native app bundle must be built on macOS.")
    print(f"Built {build()}")


if __name__ == "__main__":
    main()
