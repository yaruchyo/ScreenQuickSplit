import plistlib
import shutil

import pytest

from tools import release_metadata


@pytest.fixture
def project(tmp_path):
    root = release_metadata.ROOT
    for relative in ("resources/macos/AppInfo.plist", "resources/macos/HelperInfo.plist",
                     "Sources/ScreenQuickSplitProtocol/SessionProtocol.swift", "pyproject.toml"):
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
