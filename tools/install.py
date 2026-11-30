"""Install Screen Quick Split with verified staging and transaction-only rollback."""

import argparse
import json
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from tools.bundles import (  # noqa: E402
    APP_BUNDLE_NAME,
    helper_path,
    reject_symlink_ancestors,
    require_application_idle,
    validate_bundle,
)
from tools.registration import register_bundle, unregister_bundle  # noqa: E402
from tools.signing import resolve_signing_identity  # noqa: E402


def register_installation(bundle: Path) -> None:
    register_bundle(helper_path(bundle))
    register_bundle(bundle)


def unregister_installation(bundle: Path) -> None:
    unregister_bundle(helper_path(bundle))
    unregister_bundle(bundle)


def copy_bundle(source: Path, destination: Path) -> None:
    subprocess.run(["/usr/bin/ditto", str(source), str(destination)], check=True)


def install(source: Path, directory: Path) -> Path:
    source, directory = source.absolute(), directory.absolute()
    destination = directory / APP_BUNDLE_NAME
    reject_symlink_ancestors(source)
    reject_symlink_ancestors(destination)
    if source == destination or directory.is_relative_to(source):
        raise RuntimeError("Source and destination must be separate application locations")
    require_application_idle()
    signer = resolve_signing_identity()

    def verify(bundle: Path) -> None:
        validate_bundle(bundle)
        signer.verify(bundle)
        signer.verify(helper_path(bundle))

    verify(source)
    original = destination.exists()
    if original:
        verify(destination)
    directory.mkdir(parents=True, exist_ok=True)
    work = Path(tempfile.mkdtemp(prefix=".screenquicksplit-install-", dir=directory))
    staged = work / APP_BUNDLE_NAME
    rollback = work / "rollback.app"
    placed = False
    try:
        copy_bundle(source, staged)
        verify(staged)
        require_application_idle()
        reject_symlink_ancestors(destination)
        if destination.exists() != original:
            raise RuntimeError("Installation changed during staging; retry after inspection")
        if original:
            verify(destination)
            unregister_installation(destination)
            destination.rename(rollback)
        try:
            staged.rename(destination)
            placed = True
            verify(destination)
            register_installation(destination)
        except Exception as failure:
            if placed:
                try:
                    unregister_installation(destination)
                except Exception as error:
                    failure.add_note(f"Registration cleanup failed: {error}")
                destination.rename(work / "failed.app")
            if rollback.exists():
                rollback.rename(destination)
                register_installation(destination)
            raise
        if rollback.exists():
            unregister_installation(rollback)
            shutil.rmtree(rollback)
    finally:
        # A failed restoration must retain the old bytes for manual recovery.
        if not rollback.exists():
            shutil.rmtree(work)
    print(json.dumps({"installed": str(destination)}, indent=2))
    return destination


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path, default=ROOT / "dist" / APP_BUNDLE_NAME)
    parser.add_argument("--destination", type=Path, default=Path("/Applications"))
    args = parser.parse_args()
    install(args.source, args.destination)


if __name__ == "__main__":
    main()
