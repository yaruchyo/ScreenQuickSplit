"""Validate release identity across source, bundles and an optional existing tag."""

import argparse
import json
import plistlib
import re
import sys
import tomllib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from tools.bundles import helper_path  # noqa: E402


def version_pair(info: dict) -> tuple[str, str]:
    version, build = info.get("CFBundleShortVersionString"), info.get("CFBundleVersion")
    if not isinstance(version, str) or not re.fullmatch(r"\d+\.\d+\.\d+", version):
        raise ValueError("Release version must have the form MAJOR.MINOR.PATCH")
    if not isinstance(build, str) or not re.fullmatch(r"[1-9]\d*", build):
        raise ValueError("Build number must be a positive integer string")
    return version, build


def metadata(root: Path = ROOT, *, tag: str | None = None, bundle: Path | None = None) -> dict:
    app = plistlib.loads((root / "resources/macos/AppInfo.plist").read_bytes())
    helper = plistlib.loads((root / "resources/macos/HelperInfo.plist").read_bytes())
    version, build = version_pair(app)
    if version_pair(helper) != (version, build):
        raise ValueError("Application and helper versions differ")
    source = (root / "Sources/ScreenQuickSplitProtocol/SessionProtocol.swift").read_text()
    for key, expected in (("version", version), ("build", build)):
        matches = re.findall(rf'public static let {key} = "([^"]+)"', source)
        if matches != [expected]:
            raise ValueError(f"Protocol {key} differs from bundle metadata")
    project = tomllib.loads((root / "pyproject.toml").read_text())
    if project["project"]["version"] != version:
        raise ValueError("Tooling version differs from application metadata")
    expected_tag = f"v{version}"
    if tag is not None and tag != expected_tag:
        raise ValueError(f"Tag {tag!r} does not match {expected_tag}")
    if bundle is not None:
        for item in (bundle, helper_path(bundle)):
            built = version_pair(plistlib.loads((item / "Contents/Info.plist").read_bytes()))
            if built != (version, build):
                raise ValueError(f"Built bundle version differs: {item}")
    return {"version": version, "build": build, "tag": expected_tag,
            "dmg": f"ScreenQuickSplit-{version}-arm64.dmg"}


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tag")
    parser.add_argument("--bundle", type=Path)
    args = parser.parse_args()
    result = metadata(tag=args.tag, bundle=args.bundle)
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
