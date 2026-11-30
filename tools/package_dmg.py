"""Package an existing signed arm64 app as a non-notarized developer-preview DMG."""

import argparse
import hashlib
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
from contextlib import contextmanager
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
from tools.release_metadata import metadata  # noqa: E402

GETTING_STARTED = """Screen Quick Split — Apple Silicon technical preview

This application is not notarized or signed with Apple Developer ID.

BSL 1.1 permits personal, noncommercial production use and all non-production use,
including business evaluation. Business or organizational production use requires
a separate commercial license until this version transitions to MIT, four years
after its first public distribution under BSL. See LICENSE.txt in this disk image;
the app also includes it in Contents/Resources.

1. Quit an existing copy normally. Drag Screen Quick Split.app to Applications.
2. Eject this disk image and open the app from Applications.
3. Follow Setup for display configuration and helper permissions. Configuration
   requests administrator authorization and preserves the original backup.
4. Enable Presentation mode when the prerequisites are ready.

Requires reviewed macOS build 26B131, an active built-in MacBook screen and one
unscaled Dell U3425WE at 3440x1440, PIP/PBP and Screen Partition off.
No Python, compiler, Homebrew, or repository checkout is needed to run the app.

The app and helper may need explicit macOS launch approval. Updates may need
permissions again. See the installation guide for approval and setup instructions,
restoration, and uninstalling. The display override persists after removing the app.

Installation: https://github.com/yaruchyo/ScreenQuickSplit/blob/main/docs/installation.md
Releases: https://github.com/yaruchyo/ScreenQuickSplit/releases
"""


def verify_application(bundle: Path, root: Path = ROOT) -> dict:
    validate_bundle(bundle)
    info = metadata(root, bundle=bundle)
    for app, name in ((bundle, APP_NAME), (helper_path(bundle), HELPER_NAME)):
        binary = app / "Contents/MacOS" / name
        arch = subprocess.check_output(["/usr/bin/lipo", "-archs", str(binary)], text=True).strip()
        if arch != "arm64":
            raise RuntimeError(f"Preview requires arm64 binaries; got {arch!r}: {binary}")
    if (bundle / "Contents/Resources/LICENSE.txt").read_bytes() != (root / "LICENSE").read_bytes():
        raise RuntimeError("Application license differs from repository license; rebuild the app")
    return info


@contextmanager
def mounted(image: Path, mountpoint: Path):
    # A fixed private mountpoint lets us also detach if parsing/verification fails.
    try:
        subprocess.run(["/usr/bin/hdiutil", "attach", "-readonly", "-nobrowse", "-noautoopen",
                        "-mountpoint", str(mountpoint), str(image)], check=True, timeout=120)
        yield mountpoint
    finally:
        if os.path.ismount(mountpoint):
            subprocess.run(["/usr/bin/hdiutil", "detach", str(mountpoint)], check=True, timeout=60)


def verify_image(image: Path, *, root: Path = ROOT, workspace: Path) -> None:
    subprocess.run(["/usr/bin/hdiutil", "verify", str(image)], check=True, timeout=120)
    image_info = plistlib.loads(subprocess.check_output(
        ["/usr/bin/hdiutil", "imageinfo", "-plist", str(image)], timeout=30))
    if image_info.get("Format") != "UDZO":
        raise RuntimeError("Expected a compressed read-only UDZO image")
    with mounted(image, workspace / "mounted") as volume:
        expected = {APP_BUNDLE_NAME, "Applications", "Getting Started.txt", "LICENSE.txt"}
        visible = {p.name for p in volume.iterdir() if not p.name.startswith(".")}
        if visible != expected:
            raise RuntimeError(f"Unexpected image contents: {visible}")
        shortcut = volume / "Applications"
        if not shortcut.is_symlink() or os.readlink(shortcut) != "/Applications":
            raise RuntimeError("Invalid Applications shortcut")
        if (volume / "Getting Started.txt").read_text() != GETTING_STARTED:
            raise RuntimeError("Getting Started instructions differ from the packaged version")
        if (volume / "LICENSE.txt").read_bytes() != (root / "LICENSE").read_bytes():
            raise RuntimeError("DMG license differs from the repository license")
        verify_application(volume / APP_BUNDLE_NAME, root)


def package(source: Path, output: Path, *, root: Path = ROOT) -> Path:
    source, output = source.absolute(), output.absolute()
    reject_symlink_ancestors(source)
    reject_symlink_ancestors(output)
    require_bundle_idle(source)
    info = verify_application(source, root)
    output.mkdir(parents=True, exist_ok=True)
    destination, checksum = output / info["dmg"], output / "SHA256SUMS.txt"
    for path in (destination, checksum):
        reject_symlink_ancestors(path)
        if path.exists() and not path.is_file():
            raise RuntimeError(f"Output is not a regular file: {path}")
    with tempfile.TemporaryDirectory(prefix=".dmg-", dir=output) as folder:
        work = Path(folder)
        staging = work / "content"
        staging.mkdir()
        subprocess.run(["/usr/bin/ditto", str(source), str(staging / APP_BUNDLE_NAME)], check=True)
        (staging / "Applications").symlink_to("/Applications")
        (staging / "Getting Started.txt").write_text(GETTING_STARTED)
        shutil.copy2(root / "LICENSE", staging / "LICENSE.txt")
        image = work / info["dmg"]
        subprocess.run(["/usr/bin/hdiutil", "create", "-volname", "Screen Quick Split",
                        "-srcfolder", str(staging), "-format", "UDZO", "-fs", "HFS+",
                        str(image)], check=True, timeout=180)
        verify_image(image, root=root, workspace=work)
        digest = hashlib.sha256(image.read_bytes()).hexdigest()
        sums = work / "SHA256SUMS.txt"
        sums.write_text(f"{digest}  {image.name}\n")
        # Preserve both previous outputs if publication fails halfway through.
        backup = work / "previous"
        backup.mkdir()
        previous = [path for path in (destination, checksum) if path.exists()]
        for path in previous:
            shutil.copy2(path, backup / path.name)
        try:
            image.replace(destination)
            sums.replace(checksum)
        except BaseException:
            for path in (destination, checksum):
                if path in previous:
                    os.replace(backup / path.name, path)
                else:
                    path.unlink(missing_ok=True)
            raise
    return destination


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path, default=ROOT / "dist" / APP_BUNDLE_NAME)
    parser.add_argument("--output", type=Path, default=ROOT / "dist")
    args = parser.parse_args()
    if sys.platform != "darwin":
        parser.error("DMG packaging requires macOS")
    print(f"Packaged {package(args.source, args.output)}")


if __name__ == "__main__":
    main()
