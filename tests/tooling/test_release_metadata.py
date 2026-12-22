import plistlib
import shutil
import tomllib

import pytest

from tools import release_metadata


@pytest.fixture
def project(tmp_path):
    root = release_metadata.ROOT
    for relative in ("resources/macos/AppInfo.plist", "resources/macos/HelperInfo.plist",
                     "Sources/ScreenQuickSplitProtocol/SessionProtocol.swift", "pyproject.toml",
                     "uv.lock"):
        target = tmp_path / relative
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(root / relative, target)
    return tmp_path


def test_release_matches_tag_and_source(project):
    info = release_metadata.metadata(project)
    assert release_metadata.metadata(project, tag=info["tag"]) == info
    assert info["dmg"] == f"ScreenQuickSplit-{info['version']}-arm64.dmg"
    with pytest.raises(ValueError, match="does not match"):
        release_metadata.metadata(project, tag="v999.0.0")


@pytest.mark.parametrize("relative", ["resources/macos/HelperInfo.plist", "pyproject.toml",
                                     "Sources/ScreenQuickSplitProtocol/SessionProtocol.swift"])
def test_metadata_drift_rejected(project, relative):
    info = release_metadata.metadata(project)
    path = project / relative
    path.write_text(path.read_text().replace(info["version"], "999.0.0"))
    with pytest.raises(ValueError, match="differ"):
        release_metadata.metadata(project)


def test_stale_locked_project_version_rejected(project):
    lock = project / "uv.lock"
    version = release_metadata.metadata(project)["version"]
    lock.write_text(lock.read_text().replace(f'version = "{version}"', 'version = "999.0.0"'))
    with pytest.raises(ValueError, match="Locked package version"):
        release_metadata.metadata(project)


def test_stale_built_helper_rejected(project):
    from tools.bundles import helper_path

    bundle = project / "built.app"
    for item, source in ((bundle, "AppInfo.plist"), (helper_path(bundle), "HelperInfo.plist")):
        (item / "Contents").mkdir(parents=True)
        data = plistlib.loads((project / "resources/macos" / source).read_bytes())
        if item != bundle:
            data["CFBundleVersion"] = "999"
        (item / "Contents/Info.plist").write_bytes(plistlib.dumps(data))
    with pytest.raises(ValueError, match="Built bundle version differs"):
        release_metadata.metadata(project, bundle=bundle)


@pytest.mark.parametrize(("title", "expected"), [
    ("fix: recover a session", "0.5.9"),
    ("chore(deps): update tools", "0.5.9"),
    ("feat(renderer): add a mode", "0.6.0"),
    ("feat!: change protocol", "1.0.0"),
    ("fix(api)!: change contract", "1.0.0"),
    ("docs: keep license at footer", "0.5.9"),
    ("ci: change publishing", "0.5.9"),
    ("refactor: simplify", "0.5.9"),
    ("test: cover reconnect", "0.5.9"),
    ("perf: lower latency", "0.5.9"),
    ("build: update packaging", "0.5.9"),
    ("style: format code", "0.5.9"),
    ("revert: restore behavior", "0.5.9"),
])
def test_conventional_title_selects_bump(title, expected):
    assert release_metadata.next_version("0.5.8", title) == expected


@pytest.mark.parametrize("title", ["Update things", "whore: typo", "fit: typo", "fix:",
                                   "fix: ", "fix: first\nfeat!: second", "FIX: no"])
def test_invalid_titles_rejected(title):
    with pytest.raises(ValueError, match="PR title"):
        release_metadata.next_version("0.5.8", title)


def test_version_update_keeps_dependency_pins_and_other_plist_fields(project):
    before = release_metadata.metadata(project)
    lock = tomllib.loads((project / "uv.lock").read_text())
    plists = {p: plistlib.loads((project / p).read_bytes())
              for p in release_metadata.VERSION_FILES if p.endswith(".plist")}
    result = release_metadata.set_version(project, "1.2.3", str(int(before["build"]) + 1))
    assert result["version"] == "1.2.3"
    assert result["build"] == str(int(before["build"]) + 1)
    for package in lock["package"]:
        if package["name"] == "screenquicksplit":
            package["version"] = "1.2.3"
    assert tomllib.loads((project / "uv.lock").read_text()) == lock
    for path, values in plists.items():
        values.update(CFBundleShortVersionString="1.2.3", CFBundleVersion=result["build"])
        assert plistlib.loads((project / path).read_bytes()) == values


def test_invalid_lock_leaves_all_version_files_untouched(project):
    path = project / "uv.lock"
    path.write_text(path.read_text().replace('name = "screenquicksplit"', 'name = "other"'))
    before = {p: (project / p).read_bytes() for p in release_metadata.VERSION_FILES}
    with pytest.raises(ValueError, match="Expected one"):
        release_metadata.set_version(project, "1.2.3", "20")
    assert {p: (project / p).read_bytes() for p in before} == before
