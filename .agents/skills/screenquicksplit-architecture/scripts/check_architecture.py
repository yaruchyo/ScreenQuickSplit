#!/usr/bin/env python3
"""Check declared module boundaries and identity; never launch or sign application code.

SwiftPM evaluates Package.swift for its JSON graph and may populate the designated
scratch directory. Import checks are lexical guardrails, not a Swift semantic audit.
"""

import json
import plistlib
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[4]
# name: (source path, SwiftPM type, allowed target dependencies, allowed SDK imports)
TARGETS = {
    "ScreenQuickSplitProtocol": (
        "Sources/ScreenQuickSplitProtocol", "regular", set(), {"Foundation"},
    ),
    "SessionCore": (
        "Sources/SessionCore", "regular", set(), {"Foundation", "CoreGraphics"},
    ),
    "ScreenQuickSplitApp": (
        "Sources/ScreenQuickSplitApp", "executable", {"ScreenQuickSplitProtocol"},
        {"Foundation", "AppKit", "SwiftUI", "Observation", "Darwin", "os"},
    ),
    "OutputBridge": (
        "Sources/OutputBridge", "regular", set(),
        {"Foundation", "AppKit", "CoreGraphics"},
    ),
    "DQSComposeV1": (
        "Sources/SessionRenderer", "executable",
        {"SessionCore", "ScreenQuickSplitProtocol", "OutputBridge"},
        {"Foundation", "AppKit", "ApplicationServices", "CoreGraphics", "CoreMedia",
         "CoreVideo", "ScreenCaptureKit", "QuartzCore", "IOSurface", "IOKit", "Darwin", "os"},
    ),
}
PRODUCTS = {"ScreenQuickSplit": "ScreenQuickSplitApp", "DQSComposeV1": "DQSComposeV1"}
OBSOLETE_PATHS = (".agents/research_notes", "research_notes", "dellquicksplit", "native", "scripts")


def dependency_name(value: dict) -> str | None:
    for key in ("byName", "target"):
        declaration = value.get(key)
        if isinstance(declaration, list) and declaration and isinstance(declaration[0], str):
            return declaration[0]
    return None  # External products or an unrecognized manifest shape fail closed.


def validate_manifest(manifest: dict) -> list[str]:
    errors = []
    if manifest.get("dependencies"):
        errors.append("Package.swift: external package dependencies need an architecture decision")
    targets = manifest.get("targets", [])
    names = [target.get("name") for target in targets]
    if len(names) != len(set(names)):
        errors.append("Package.swift: duplicate target names")
    production = {target.get("name"): target for target in targets if target.get("type") != "test"}
    if set(production) != set(TARGETS):
        errors.append(f"Package.swift: production targets must be {sorted(TARGETS)}")
    for name, (path, kind, allowed, _) in TARGETS.items():
        target = production.get(name)
        if target is None:
            continue
        if target.get("path") != path or target.get("type") != kind:
            errors.append(f"Package.swift: {name} must be a {kind} target at {path}")
        dependencies = {dependency_name(item) for item in target.get("dependencies", [])}
        if not dependencies.issubset(allowed):
            errors.append(
                f"Package.swift: {name} has forbidden dependencies {dependencies - allowed}"
            )
        # Linking a framework must not bypass an import boundary in the pure targets.
        if name in {"SessionCore", "ScreenQuickSplitProtocol"}:
            for setting in target.get("settings", []):
                if setting.get("tool") == "linker":
                    errors.append(f"Package.swift: {name} must not add platform linker settings")
    for target in targets:
        if target.get("type") != "test":
            continue
        path = target.get("path", "")
        if not path.startswith("tests/") or ".." in Path(path).parts:
            errors.append(f"Package.swift: {target.get('name')} must live under tests/")
        if any(dependency_name(item) not in TARGETS for item in target.get("dependencies", [])):
            errors.append(f"Package.swift: unexpected dependency in tests {target.get('name')}")
    products = manifest.get("products", [])
    if len(products) != len(PRODUCTS) or {p.get("name") for p in products} != set(PRODUCTS):
        errors.append("Package.swift: ship only ScreenQuickSplit and DQSComposeV1 products")
    for product in products:
        expected = PRODUCTS.get(product.get("name"))
        if (expected is None or product.get("targets") != [expected]
                or product.get("type") != {"executable": None}):
            errors.append(f"Package.swift: unexpected product mapping {product.get('name')}")
    return errors


def mask_comments_and_strings(text: str) -> str:
    """Preserve line numbers, ignoring imports quoted in comments/string literals."""
    token = re.compile(r'/\*|//[^\n]*|(?P<hash>\#*)(?P<quote>"""|")')
    output = list(text)
    position = 0
    while match := token.search(text, position):
        start = match.start()
        if match.group() == "/*":
            depth, end = 1, match.end()
            while depth:
                next_comment = re.search(r'/\*|\*/', text[end:])
                if next_comment is None:
                    end = len(text)
                    break
                depth += 1 if next_comment.group() == "/*" else -1
                end += next_comment.end()
        elif match.group().startswith("//"):
            end = match.end()
        else:
            hashes, quote = match.group("hash"), match.group("quote")
            end = match.end()
            while end < len(text):
                if text.startswith("\\" + hashes, end):
                    end += 2 + len(hashes)
                elif text.startswith(quote + hashes, end):
                    end += len(quote + hashes)
                    break
                else:
                    end += 1
        for index in range(start, min(end, len(text))):
            if text[index] != "\n":
                output[index] = " "
        position = end
    return "".join(output)


def validate_sources(root: Path, manifest: dict) -> list[str]:
    errors = []
    declared = {target.get("name"): {dependency_name(d) for d in target.get("dependencies", [])}
                for target in manifest.get("targets", [])}
    imports = re.compile(r'\bimport\s+(?:(?:class|struct|enum|protocol|func|var|let|typealias)\s+)?'
                         r'([A-Za-z_]\w*)')
    allowed_directories = {Path(value[0]).name for value in TARGETS.values()}
    sources_root = root / "Sources"
    if sources_root.is_dir():
        for entry in sources_root.iterdir():
            if entry.name not in allowed_directories or not entry.is_dir() or entry.is_symlink():
                errors.append(f"Sources/: unexpected source entry {entry.name}")
    for name, (directory, _, allowed, sdk) in TARGETS.items():
        folder = root / directory
        if not folder.is_dir() or folder.is_symlink():
            errors.append(f"Missing or symlinked source module: {directory}")
            continue
        for file in sorted(folder.rglob("*.swift")):
            text = mask_comments_and_strings(file.read_text())
            for match in imports.finditer(text):
                module = match.group(1)
                if (module not in sdk | allowed
                        or (module in TARGETS and module not in declared.get(name, set()))):
                    line = text.count("\n", 0, match.start()) + 1
                    errors.append(
                        f"{file.relative_to(root)}:{line}: forbidden/undeclared import {module}"
                    )
    for path in OBSOLETE_PATHS:
        if (root / path).exists():
            errors.append(f"Obsolete source/research path: {path}")
    return errors


def validate_identity(root: Path) -> list[str]:
    errors = []
    for filename, name, identifier in (
        ("AppInfo.plist", "ScreenQuickSplit", "local.dellquicksplit.app"),
        ("HelperInfo.plist", "DQSComposeV1", "local.dellquicksplit.legacy-session"),
    ):
        path = root / "resources/macos" / filename
        try:
            info = plistlib.loads(path.read_bytes())
            for key, value in {"CFBundleName": name, "CFBundleDisplayName": name,
                               "CFBundleExecutable": name, "CFBundleIdentifier": identifier,
                               "CFBundlePackageType": "APPL"}.items():
                if info.get(key) != value:
                    errors.append(f"{path.relative_to(root)}: {key} must be {value}")
        except (OSError, ValueError, plistlib.InvalidFileException) as error:
            errors.append(f"{path.relative_to(root)}: cannot read bundle metadata: {error}")
    return errors


def validate(root: Path, manifest: dict) -> list[str]:
    return validate_manifest(manifest) + validate_sources(root, manifest) + validate_identity(root)


def main() -> int:
    try:
        result = subprocess.run([
            "/usr/bin/xcrun", "swift", "package", "--scratch-path",
            str(ROOT / "build/architecture-check"), "dump-package",
        ], cwd=ROOT, check=True, capture_output=True, text=True, timeout=60)
        errors = validate(ROOT, json.loads(result.stdout))
    except (OSError, subprocess.SubprocessError, ValueError) as error:
        print(f"Architecture check could not complete: {error}", file=sys.stderr)
        return 1
    if errors:
        for error in errors:
            print(error, file=sys.stderr)
        return 1
    print("Architecture valid: module graph, imports, bundle identity and source paths checked.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
