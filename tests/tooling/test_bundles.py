import plistlib
import subprocess
from pathlib import Path

import pytest

from tools import build, bundles


def make_bundle(folder, *, previous=False):
    def application(path, name, identifier):
        binary = path / "Contents/MacOS" / name
        binary.parent.mkdir(parents=True)
        binary.write_bytes(b"test executable")
        binary.chmod(0o755)
        (path / "Contents/Info.plist").write_bytes(
            plistlib.dumps(
                {
                    "CFBundleIdentifier": identifier,
                    "CFBundleExecutable": name,
                    "CFBundleName": name,
                    "CFBundleDisplayName": name,
                    "CFBundlePackageType": "APPL",
                }
            )
        )

    application(folder, bundles.APP_NAME, bundles.APP_BUNDLE_ID)
    for name, identifier in (
        bundles.PREVIOUS_HELPERS if previous else bundles.CURRENT_HELPERS
    ).items():
        application(bundles.helper_path(folder, name), name, identifier)
    return folder


@pytest.fixture
def no_codesign(monkeypatch):
    calls = []

    def run(command, **kwargs):
        calls.append(command)
        return subprocess.CompletedProcess(command, 0, stdout="", stderr="")

    monkeypatch.setattr(bundles.subprocess, "run", run)
    return calls


def test_only_current_manifest_is_installable_source(tmp_path, no_codesign):
    bundle = make_bundle(tmp_path / "old.app", previous=True)
    with pytest.raises(RuntimeError, match="helper manifest"):
        bundles.validate_bundle(bundle)
    bundles.validate_bundle(bundle, allow_previous=True)
    assert len(no_codesign) == 4  # Three helper signatures and the outer deep signature.


def test_current_manifest_and_helper_names_are_exact(tmp_path, no_codesign):
    bundle = make_bundle(tmp_path / "new.app")
    bundles.validate_bundle(bundle)
    info_path = bundles.helper_path(bundle) / "Contents/Info.plist"
    info = plistlib.loads(info_path.read_bytes())
    info["CFBundleDisplayName"] = "ScreenQuickSplit Renderer"
    info_path.write_bytes(plistlib.dumps(info))
    with pytest.raises(RuntimeError, match="Unexpected bundle identity"):
        bundles.validate_bundle(bundle)


def test_extra_helper_is_rejected_even_for_upgrade_target(tmp_path, no_codesign):
    bundle = make_bundle(tmp_path / "new.app")
    (bundle / "Contents/Helpers/Unexpected.app").mkdir()
    with pytest.raises(RuntimeError, match="helper manifest"):
        bundles.validate_bundle(bundle, allow_previous=True)


def test_native_runtime_components_rejected(tmp_path, no_codesign):
    bundle = make_bundle(tmp_path / "new.app")
    (bundle / "Contents/Frameworks").mkdir()
    with pytest.raises(RuntimeError, match="runtime components"):
        bundles.validate_bundle(bundle)


def test_current_bundle_symlinks_rejected(tmp_path, no_codesign):
    bundle = make_bundle(tmp_path / "new.app")
    (bundle / "Contents/alias").symlink_to("Info.plist")
    with pytest.raises(RuntimeError, match="symlink"):
        bundles.validate_bundle(bundle)


def test_previous_internal_alias_allowed_but_escape_rejected(tmp_path, no_codesign):
    bundle = make_bundle(tmp_path / "old.app", previous=True)
    alias = bundle / "Contents/alias"
    alias.symlink_to("Info.plist")
    bundles.validate_bundle(bundle, allow_previous=True)
    alias.unlink()
    alias.symlink_to(tmp_path)
    with pytest.raises(RuntimeError, match="symlink"):
        bundles.validate_bundle(bundle, allow_previous=True)


def test_assembly_is_native_one_helper_and_keeps_metadata(tmp_path, no_codesign):
    binaries = tmp_path / "bin"
    binaries.mkdir()
    for name in (bundles.APP_NAME, bundles.HELPER_NAME):
        (binaries / name).write_bytes(b"native test product")
    destination = tmp_path / "staged.app"
    build.assemble(destination, binaries, build.ROOT / "resources/macos")
    info = bundles.validate_bundle(destination)
    assert info["CFBundleShortVersionString"] == "0.4.0"
    assert info["CFBundleVersion"] == "4"
    assert sorted(path.name for path in (destination / "Contents/Helpers").iterdir()) == [
        "DQSComposeV1.app",
    ]
    icon = destination / "Contents/Resources/ScreenQuickSplit.icns"
    assert icon.read_bytes()[:4] == b"icns"


def test_release_products_must_be_beneath_scratch(tmp_path):
    scratch = tmp_path / "scratch"
    binary_dir = scratch / "arm64-apple-macosx/release"
    binary_dir.mkdir(parents=True)
    for name in (bundles.APP_NAME, bundles.HELPER_NAME):
        (binary_dir / name).touch()
    assert build.release_binaries(str(binary_dir) + "\n", scratch) == binary_dir
    with pytest.raises(RuntimeError, match="outside the scratch"):
        build.release_binaries(str(tmp_path), scratch)
    with pytest.raises(RuntimeError, match="outside the scratch"):
        build.release_binaries("relative/release", scratch)
    (binary_dir / bundles.HELPER_NAME).unlink()
    (binary_dir / bundles.HELPER_NAME).symlink_to(Path("/bin/sh"))
    with pytest.raises(RuntimeError, match="unsafe SwiftPM product"):
        build.release_binaries(str(binary_dir), scratch)


def test_isolated_build_ignores_installed_app_but_protects_its_output(tmp_path, monkeypatch):
    bundle = tmp_path / "dist/ScreenQuickSplit.app"
    running = "/Applications/ScreenQuickSplit.app/Contents/MacOS/ScreenQuickSplit"
    monkeypatch.setattr(
        bundles.subprocess,
        "run",
        lambda *a, **kw: subprocess.CompletedProcess(a, 0, stdout=f"83352 {running}\n"),
    )
    bundles.require_bundle_idle(bundle)
    with pytest.raises(RuntimeError, match="Quit the running bundle"):
        bundles.require_bundle_idle(Path("/Applications/ScreenQuickSplit.app"))


def test_installer_checks_old_and_new_processes(monkeypatch):
    def run(command, **kwargs):
        return subprocess.CompletedProcess(command, 0 if command[-1] == "DQSComposeV1" else 1)

    monkeypatch.setattr(bundles.subprocess, "run", run)
    with pytest.raises(RuntimeError, match="DQSComposeV1 is running"):
        bundles.require_application_idle()
