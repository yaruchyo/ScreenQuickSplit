"""Prove architectural guardrails reject drift, without compiling or launching apps."""

import copy
import importlib.util
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
CHECKER = ROOT / ".agents/skills/screenquicksplit-architecture/scripts/check_architecture.py"
spec = importlib.util.spec_from_file_location("architecture_checker", CHECKER)
checker = importlib.util.module_from_spec(spec)
spec.loader.exec_module(checker)


@pytest.fixture
def fixture(tmp_path):
    manifest = {"dependencies": [], "targets": [], "products": []}
    for name, (path, kind, allowed, _) in checker.TARGETS.items():
        manifest["targets"].append({
            "name": name, "path": path, "type": kind,
            "dependencies": [{"byName": [x, None]} for x in sorted(allowed)],
        })
        folder = tmp_path / path
        folder.mkdir(parents=True)
        (folder / "Example.swift").write_text("import Foundation\n")
    for name, target in checker.PRODUCTS.items():
        manifest["products"].append({
            "name": name, "targets": [target], "type": {"executable": None},
        })
    return tmp_path, manifest


def target(manifest, name):
    return next(t for t in manifest["targets"] if t["name"] == name)


def test_declared_product_boundaries_pass(fixture):
    assert checker.validate(*fixture) == []


@pytest.mark.parametrize("name, imported", [
    ("SessionCore", "AppKit"), ("SessionCore", "ScreenCaptureKit"),
    ("ScreenQuickSplitProtocol", "SessionCore"), ("ScreenQuickSplitApp", "OutputBridge"),
])
def test_forbidden_import_rejected(fixture, name, imported):
    root, manifest = fixture
    file = root / checker.TARGETS[name][0] / "Example.swift"
    file.write_text(f"@preconcurrency import {imported}\n")
    assert any(f"import {imported}" in error for error in checker.validate(root, manifest))


def test_comments_strings_and_conditional_imports(fixture):
    root, manifest = fixture
    file = root / "Sources/SessionCore/Example.swift"
    file.write_text('''import Foundation
// import AppKit
/* outer /* import ScreenCaptureKit */ import SwiftUI */
let text = "import AppKit"
let example = #"import ScreenCaptureKit"#
let block = """
import AppKit
"""
''')
    assert checker.validate(root, manifest) == []
    with file.open("a") as stream:
        stream.write("#if os(macOS)\nimport AppKit\n#endif\n")
    assert any("import AppKit" in error for error in checker.validate(root, manifest))


def test_core_cannot_depend_on_renderer_or_link_ui(fixture):
    root, manifest = fixture
    core = target(manifest, "SessionCore")
    core["dependencies"] = [{"target": ["ScreenQuickSplitHelper", None]}]
    core["settings"] = [{"tool": "linker", "kind": {"linkedFramework": {"_0": "AppKit"}}}]
    errors = checker.validate(root, manifest)
    assert any("forbidden dependencies" in error for error in errors)
    assert any("linker settings" in error for error in errors)


def test_unlisted_package_and_extra_runtime_target_rejected(fixture):
    root, manifest = fixture
    manifest["dependencies"] = [{"sourceControl": ["external-library"]}]
    manifest["targets"].append({"name": "Overlay", "path": "Sources/Overlay", "type": "executable"})
    errors = checker.validate(root, manifest)
    assert any("external package" in error for error in errors)
    assert any("production targets" in error for error in errors)


def test_import_requires_actual_manifest_dependency(fixture):
    root, manifest = fixture
    file = root / "Sources/ScreenQuickSplitApp/Example.swift"
    file.write_text("import ScreenQuickSplitProtocol")
    target(manifest, "ScreenQuickSplitApp")["dependencies"] = []
    assert any("undeclared import" in error for error in checker.validate(root, manifest))


def test_product_mapping_and_test_to_runtime_dependency_rejected(fixture):
    root, manifest = fixture
    manifest["products"][0]["targets"] = ["SessionCore"]
    manifest["targets"].append({"name": "AppTests", "path": "tests/AppTests", "type": "test"})
    target(manifest, "ScreenQuickSplitApp")["dependencies"].append({"byName": ["AppTests", None]})
    errors = checker.validate(root, manifest)
    assert any("product mapping" in error for error in errors)
    assert any("forbidden dependencies" in error for error in errors)


def test_target_path_drift_and_unknown_dependency_encoding_fail_closed(fixture):
    root, manifest = fixture
    manifest = copy.deepcopy(manifest)
    core = target(manifest, "SessionCore")
    core["path"] = "Sources/../other"
    core["dependencies"] = [{"product": ["Something", "package", None]}]
    assert len(checker.validate(root, manifest)) >= 2
