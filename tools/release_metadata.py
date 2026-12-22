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

VERSION_FILES = (
    "Sources/ScreenQuickSplitProtocol/SessionProtocol.swift",
    "resources/macos/AppInfo.plist",
    "resources/macos/HelperInfo.plist",
    "pyproject.toml",
    "uv.lock",
)
TITLE = re.compile(
    r"(?P<type>feat|fix|chore|docs|refactor|test|ci|perf|build|style|revert)"
    r"(?:\([^()\r\n]+\))?(?P<breaking>!)?: [^\s].*"
)


def next_version(version: str, title: str) -> str:
    match = TITLE.fullmatch(title)
    if not match or "\n" in title or "\r" in title:
        raise ValueError("PR title must use a supported Conventional Commit prefix, e.g. fix: ...")
    major, minor, patch = map(int, version.split("."))
    if match["breaking"]:
        return f"{major + 1}.0.0"
    if match["type"] == "feat":
        return f"{major}.{minor + 1}.0"
    return f"{major}.{minor}.{patch + 1}"


def replace_one(text: str, pattern: str, replacement: str) -> str:
    result, count = re.subn(pattern, lambda _: replacement, text, flags=re.MULTILINE)
    if count != 1:
        raise ValueError(f"Expected one version field for {pattern!r}; got {count}")
    return result


def set_version(root: Path, version: str, build: str) -> dict:
    """Update only version fields, preserving formatting and dependency pins."""
    version_pair({"CFBundleShortVersionString": version, "CFBundleVersion": build})
    current = metadata(root)
    old = re.escape(current["version"])
    changes = {}
    for relative in VERSION_FILES:
        path = root / relative
        text = path.read_text()
        if relative.endswith(".swift"):
            for key, value in (("version", version), ("build", build)):
                text = replace_one(text, rf'public static let {key} = "[^"]+"',
                                   f'public static let {key} = "{value}"')
        elif relative.endswith(".plist"):
            for key, value in (("CFBundleShortVersionString", version), ("CFBundleVersion", build)):
                pattern = rf"(<key>{key}</key>\s*<string>)[^<]+(</string>)"
                matches = list(re.finditer(pattern, text))
                if len(matches) != 1:
                    raise ValueError(f"Expected one {key} in {relative}")
                match = matches[0]
                text = text[:match.start()] + match[1] + value + match[2] + text[match.end():]
        elif relative == "pyproject.toml":
            text = replace_one(text, rf'^version = "{old}"$', f'version = "{version}"')
        else:
            pattern = rf'(\[\[package\]\]\nname = "screenquicksplit"\n)version = "{old}"'
            text = replace_one(text, pattern,
                               f'[[package]]\nname = "screenquicksplit"\nversion = "{version}"')
        changes[path] = text
    # Validate every input before writing any version file.
    for path, text in changes.items():
        path.write_text(text)
    return metadata(root, tag=f"v{version}")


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
    lock = tomllib.loads((root / "uv.lock").read_text())
    packages = [p for p in lock["package"] if p["name"] == "screenquicksplit"]
    if len(packages) != 1:
        raise ValueError("Expected one screenquicksplit package in uv.lock")
    if packages[0].get("version") != version:
        raise ValueError("Locked package version differs from application metadata")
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
