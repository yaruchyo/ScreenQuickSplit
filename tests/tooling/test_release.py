"""Exercise release allocation/retries against real temporary Git remotes."""

import hashlib
import json
import shutil
import subprocess

import pytest

from tools import release
from tools.bundles import helper_path
from tools.release_metadata import ROOT, VERSION_FILES, metadata


def git(root, *args):
    return subprocess.check_output(["git", *args], cwd=root, text=True).strip()


@pytest.fixture
def repository(tmp_path, monkeypatch):
    remote, root = tmp_path / "remote.git", tmp_path / "checkout"
    subprocess.run(["git", "init", "--bare", str(remote)], check=True, capture_output=True)
    subprocess.run(["git", "clone", str(remote), str(root)], check=True, capture_output=True)
    git(root, "config", "user.name", "Test")
    git(root, "config", "user.email", "test@example.invalid")
    git(root, "switch", "-c", "main")
    for relative in VERSION_FILES:
        target = root / relative
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(ROOT / relative, target)
    (root / ".gitignore").write_text("build/\ndist/\n")
    git(root, "add", ".")
    git(root, "commit", "-m", "baseline")
    git(root, "push", "origin", "main")
    monkeypatch.setattr(release, "github_release", lambda *args: None)
    monkeypatch.delenv("GITHUB_OUTPUT", raising=False)
    return root


def event(root, number=2, title="fix: improve output"):
    return {"action": "closed", "pull_request": {
        "merged": True, "number": number, "title": title,
        "merge_commit_sha": git(root, "rev-parse", "origin/main"),
        "base": {"ref": "main", "repo": {"full_name": "owner/project"}},
    }}


def prepare(root, payload):
    return release.prepare(payload, "owner/project", root / "build/release-plan.json", root)


def test_candidate_is_local_until_validation_then_retry_reuses_tag(repository):
    root = repository
    payload = event(root)
    baseline = metadata(root)
    remote_before = git(root, "ls-remote", "origin", "refs/heads/main")
    plan = prepare(root, payload)
    assert plan["version"] == release.next_version(
        baseline["version"], payload["pull_request"]["title"])
    assert plan["build"] == str(int(baseline["build"]) + 1)
    assert git(root, "ls-remote", "origin", "refs/heads/main") == remote_before
    assert not git(root, "ls-remote", "--tags", "origin")
    release.reserve(plan, root)
    assert git(root, "ls-remote", "origin", "refs/heads/main").split()[0] == plan["candidate"]
    assert git(root, "rev-parse", f"{plan['tag']}^{{commit}}") == plan["candidate"]
    retry = prepare(root, payload)
    assert retry["reserved"] and retry["build_needed"]
    assert (retry["candidate"], retry["version"], retry["build"]) == (
        plan["candidate"], plan["version"], plan["build"])


def test_prebumped_pr_publishes_exact_version_without_double_bump(repository):
    root = repository
    initial = metadata(root)
    git(root, "tag", "-a", f"v{initial['version']}", "-m", "prior release")
    git(root, "push", "origin", f"v{initial['version']}")
    bumped = release.next_version(initial["version"], "perf: improve renderer")
    bumped_build = str(int(initial["build"]) + 1)
    release.set_version(root, bumped, bumped_build)
    git(root, "add", "--", *VERSION_FILES)
    git(root, "commit", "-m", f"perf: prepare {bumped}")
    git(root, "push", "origin", "main")
    payload = event(root, number=9, title="perf: improve renderer")
    plan = prepare(root, payload)
    assert (plan["version"], plan["build"], plan["tag"]) == (bumped, bumped_build, f"v{bumped}")
    assert plan["candidate"] == plan["base"]
    release.reserve(plan, root)
    assert git(root, "rev-parse", f"v{bumped}^{{commit}}") == plan["base"]


def test_prepared_version_must_match_title_and_build(repository):
    root = repository
    before = metadata(root)
    version = release.next_version(before["version"], "perf: improve rendering")
    release.set_version(root, version, before["build"])
    git(root, "commit", "-am", "stale build")
    git(root, "push", "origin", "main")
    with pytest.raises(ValueError, match="Prepared version"):
        prepare(root, event(root))


def test_published_retry_skips_build(repository, monkeypatch):
    root = repository
    payload = event(root)
    plan = prepare(root, payload)
    release.reserve(plan, root)
    published = {"draft": False, "assets": [
        {"name": name, "size": 100, "state": "uploaded"}
        for name in (plan["dmg"], "SHA256SUMS.txt")]}
    monkeypatch.setattr(release, "github_release", lambda *args: published)
    retry = prepare(root, payload)
    assert not retry["build_needed"]
    assert retry["tag"] == plan["tag"]


def test_new_merge_during_build_preserves_changes_and_pins_built_commit(repository):
    root = repository
    plan = prepare(root, event(root))
    git(root, "checkout", "--detach", "origin/main")
    (root / "new-feature.txt").write_text("merged while the release was building")
    # Also preserve a dependency declaration modified by the newer PR.
    with (root / "pyproject.toml").open("a") as stream:
        stream.write("\n# newer merged metadata\n")
    git(root, "add", ".")
    git(root, "commit", "-m", "feat: another merge")
    newer = git(root, "rev-parse", "HEAD")
    git(root, "push", "origin", "HEAD:main")
    git(root, "checkout", "--detach", plan["candidate"])
    release.reserve(plan, root)
    git(root, "fetch", "origin", "main")
    assert git(root, "show", "origin/main:new-feature.txt") == (
        "merged while the release was building")
    assert "# newer merged metadata" in git(root, "show", "origin/main:pyproject.toml")
    assert git(root, "rev-parse", "origin/main^") == newer
    assert git(root, "rev-parse", f"{plan['tag']}^{{commit}}") == plan["candidate"]
    assert not (root / "new-feature.txt").exists()
    # GitHub identifies the merged PR by its SHA, not the later bot metadata commit.
    merged = event(root, number=3, title="feat: another merge")
    merged["pull_request"]["merge_commit_sha"] = newer
    next_plan = prepare(root, merged)
    assert next_plan["version"] == release.next_version(plan["version"], "feat: another merge")


def test_conflicting_tag_does_not_bump_files(repository):
    root = repository
    baseline = metadata(root)
    tag = "v" + release.next_version(baseline["version"], "fix: improve output")
    git(root, "tag", tag)
    git(root, "push", "origin", tag)
    with pytest.raises(ValueError, match="already exists"):
        prepare(root, event(root))
    assert metadata(root) == baseline
    assert not git(root, "status", "--porcelain")


@pytest.mark.parametrize("change", ["unmerged", "wrong_base", "wrong_repository", "bad_sha"])
def test_non_merge_events_cannot_release(repository, change):
    root = repository
    payload = event(root)
    if change == "unmerged":
        payload["pull_request"]["merged"] = False
    elif change == "wrong_base":
        payload["pull_request"]["base"]["ref"] = "feature"
    elif change == "wrong_repository":
        payload["pull_request"]["base"]["repo"]["full_name"] = "fork/project"
    else:
        payload["pull_request"]["merge_commit_sha"] = "--unsafe"
    with pytest.raises(ValueError):
        prepare(root, payload)
    assert not git(root, "status", "--porcelain")


def push_event(sha):
    return {"ref": "refs/heads/main", "after": sha, "deleted": False,
            "repository": {"full_name": "owner/project"}}


def test_push_releases_only_exact_merge_across_pages(repository, monkeypatch):
    pr = event(repository)["pull_request"]
    pr.pop("merged")
    pr["merged_at"] = "2026-01-01T00:00:00Z"
    other = {**pr, "number": 9, "merge_commit_sha": "f" * 40}
    pages = [[other, {**pr, "merged_at": None}], [pr]]
    with monkeypatch.context() as api:
        api.setattr(release, "run", lambda *args: json.dumps(pages))
        payload = release.merge_event_for_push(push_event(pr["merge_commit_sha"]), "owner/project")
    plan = prepare(repository, payload)
    assert (plan["pr"], plan["merge"]) == (2, pr["merge_commit_sha"])


def test_direct_push_skips_unrelated_prs_and_rejects_ambiguity(monkeypatch):
    sha = "a" * 40
    pr = {"merged_at": "2026-01-01T00:00:00Z", "number": 1, "merge_commit_sha": sha,
          "base": {"ref": "main", "repo": {"full_name": "owner/project"}}}
    page = [{**pr, "base": {**pr["base"], "ref": "other"}},
            {**pr, "base": {"ref": "main", "repo": {"full_name": "other/repo"}}}]
    monkeypatch.setattr(release, "run", lambda *args: json.dumps([page]))
    assert release.merge_event_for_push(push_event(sha), "owner/project") is None
    page.extend([pr, {**pr, "number": 2}])
    with pytest.raises(ValueError, match="Multiple merged"):
        release.merge_event_for_push(push_event(sha), "owner/project")


@pytest.mark.parametrize("changes", [{"ref": "refs/heads/other"}, {"deleted": True},
                                     {"after": "invalid"}, {"repository": {}}])
def test_non_main_push_is_rejected_before_lookup(changes):
    with pytest.raises(ValueError, match="push"):
        release.merge_event_for_push({**push_event("a" * 40), **changes}, "owner/project")


def test_title_is_data_not_shell(repository):
    root = repository
    plan = prepare(root, event(root, title="fix: $(touch injected); `id`"))
    assert plan["build_needed"]
    assert not (root / "injected").exists()


def test_github_api_failure_is_not_treated_as_missing_release(monkeypatch):
    def failed(*args, **kwargs):
        raise subprocess.CalledProcessError(1, args)

    monkeypatch.setattr(release, "run", failed)
    with pytest.raises(subprocess.CalledProcessError):
        release.github_release("owner/project", "v1.0.0")


def test_existing_release_found_beyond_first_page(monkeypatch):
    wanted = {"tag_name": "v1.0.0"}
    monkeypatch.setattr(release, "run", lambda *args: json.dumps([
        [{"tag_name": "v2.0.0"}], [wanted]]))
    assert release.github_release("owner/project", "v1.0.0") == wanted


def artifacts(root, plan):
    bundle = root / "dist/Screen Quick Split.app"
    for path, source in ((bundle, "AppInfo.plist"), (helper_path(bundle), "HelperInfo.plist")):
        (path / "Contents").mkdir(parents=True, exist_ok=True)
        shutil.copy2(root / "resources/macos" / source, path / "Contents/Info.plist")
    image = root / "dist" / plan["dmg"]
    image.write_bytes(b"verified DMG")
    sums = root / "dist/SHA256SUMS.txt"
    sums.write_text(f"{hashlib.sha256(image.read_bytes()).hexdigest()}  {image.name}\n")
    return image, sums


def test_partial_upload_retry_reuses_version_and_publishes_only_complete_assets(
    repository, monkeypatch,
):
    root = repository
    payload = event(root)
    plan = prepare(root, payload)
    image, sums = artifacts(root, plan)
    state = {"release": None, "fail_upload": True, "uploads": 0, "publishes": 0}
    real_run = release.run

    def run(*args, **kwargs):
        if args[0] != "gh":
            return real_run(*args, **kwargs)
        if args[1:3] == ("release", "create"):
            assert "--draft" in args
            state["release"] = {"draft": True, "assets": []}
        elif args[1:3] == ("release", "upload"):
            state["uploads"] += 1
            if state["fail_upload"]:
                state["fail_upload"] = False
                raise subprocess.CalledProcessError(1, args)
            state["release"]["assets"] = [
                {"name": file.name, "size": file.stat().st_size, "state": "uploaded",
                 "digest": "sha256:" + hashlib.sha256(file.read_bytes()).hexdigest()}
                for file in (image, sums)]
        elif args[1:3] == ("release", "edit"):
            assert len(state["release"]["assets"]) == 2
            state["publishes"] += 1
            state["release"]["draft"] = False
        else:
            raise AssertionError(args)
        return ""

    monkeypatch.setattr(release, "run", run)
    monkeypatch.setattr(release, "github_release", lambda *args: state["release"])
    with pytest.raises(subprocess.CalledProcessError):
        release.publish(plan, root)
    assert state["release"]["draft"] and state["publishes"] == 0
    retry = prepare(root, payload)
    assert retry["tag"] == plan["tag"]
    assert retry["candidate"] == plan["candidate"]
    release.publish(retry, root)
    assert state["uploads"] == 2 and state["publishes"] == 1
    assert not prepare(root, payload)["build_needed"]
    release.publish(retry, root)
    assert state["uploads"] == 2 and state["publishes"] == 1
    assert git(root, "tag", "--list") == plan["tag"]


def test_bad_checksum_never_allocates_remote_version(repository):
    root = repository
    plan = prepare(root, event(root))
    image, _ = artifacts(root, plan)
    image.write_bytes(b"modified after verification")
    with pytest.raises(ValueError, match="checksum"):
        release.publish(plan, root)
    assert not git(root, "ls-remote", "--tags", "origin")
    assert git(root, "ls-remote", "origin", "refs/heads/main").split()[0] == plan["base"]


def test_lost_successful_push_response_is_recovered(repository, monkeypatch):
    root = repository
    plan = prepare(root, event(root))
    real_run = subprocess.run

    def run(args, **kwargs):
        result = real_run(args, **kwargs)
        if "--atomic" in args:
            assert result.returncode == 0
            return subprocess.CompletedProcess(args, 1)
        return result

    monkeypatch.setattr(release.subprocess, "run", run)
    release.reserve(plan, root)
    assert plan["reserved"]
    assert git(root, "ls-remote", "origin", "refs/heads/main").split()[0] == plan["candidate"]
