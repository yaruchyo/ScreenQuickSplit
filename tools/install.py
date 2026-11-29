"""Install a verified native bundle using staged copy and retained rollback.

Default destination is /Applications. The previous three-helper installation is
accepted only as an upgrade target. Unknown identities and running apps are refused.
"""

import argparse
import datetime as dt
import json
import os
import shutil
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from tools.bundles import (  # noqa: E402
    APP_NAME,
    helper_path,
    reject_symlink_ancestors,
    require_application_idle,
    validate_bundle,
)
from tools.signing import (  # noqa: E402
    designated_requirement,
    resolve_signing_identity,
    verify_requirement,
)


def requirements(bundle: Path) -> tuple[str, str]:
    return designated_requirement(bundle), designated_requirement(helper_path(bundle))


def verify_identity(bundle: Path, expected: tuple[str, str]) -> None:
    for app, requirement in zip((bundle, helper_path(bundle)), expected, strict=True):
        verify_requirement(app, requirement)


def install(source: Path, directory: Path) -> Path:
    source, directory = source.absolute(), directory.absolute()
    destination = directory / f"{APP_NAME}.app"
    reject_symlink_ancestors(source)
    reject_symlink_ancestors(destination)
    if source == destination or directory.is_relative_to(source):
        raise RuntimeError("Source and destination must be separate application locations")
    require_application_idle()
    validate_bundle(source)
    signer = resolve_signing_identity()
    signer.verify(source)
    signer.verify(helper_path(source))
    expected = requirements(source)
    backup = None
    if destination.exists():
        validate_bundle(destination, allow_previous=True)
        verify_identity(destination, expected)
        # Reciprocal checks stop an accidentally weakened source DR from authorizing
        # replacement of a previously stronger certificate identity.
        verify_identity(source, requirements(destination))
    directory.mkdir(parents=True, exist_ok=True)
    if not os.access(directory, os.W_OK):
        raise PermissionError(f"Cannot write {directory}; choose a writable Applications folder")
    with tempfile.TemporaryDirectory(prefix=f".{APP_NAME}-install-", dir=directory) as temporary:
        staged = Path(temporary) / destination.name
        shutil.copytree(source, staged, symlinks=True)
        validate_bundle(staged)
        verify_identity(staged, expected)
        require_application_idle()
        reject_symlink_ancestors(destination)
        if destination.exists():
            validate_bundle(destination, allow_previous=True)
            verify_identity(destination, expected)
            stamp = dt.datetime.now().strftime("%Y%m%dT%H%M%S%f")
            backup = directory / f".{APP_NAME}-previous-{stamp}.app"
            if backup.exists():
                raise RuntimeError(f"Backup already exists: {backup}")
            destination.rename(backup)
        try:
            staged.rename(destination)
            validate_bundle(destination)
            verify_identity(destination, expected)
        except Exception:
            if destination.exists():
                destination.rename(Path(temporary) / "failed-install.app")
            if backup:
                backup.rename(destination)
            raise
    print(
        json.dumps(
            {
                "installed": str(destination),
                "previous_installation": str(backup) if backup else None,
            },
            indent=2,
        )
    )
    return destination


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path, default=ROOT / "dist" / f"{APP_NAME}.app")
    parser.add_argument(
        "--destination",
        type=Path,
        default=Path("/Applications"),
        help="Applications directory (not a bundle path)",
    )
    args = parser.parse_args()
    install(args.source, args.destination)


if __name__ == "__main__":
    main()
