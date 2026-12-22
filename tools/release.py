"""Post-merge release preparation and retry-safe publication for GitHub Actions.

prepare writes a local candidate commit and build/release-plan.json.
publish pushes the tested commit/tag and publishes its verified DMG/checksum.
No live display operations. See docs/releasing.md for concurrency and retry policy.
"""

import argparse
import hashlib
import json
import os
import plistlib
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from tools.release_metadata import VERSION_FILES, metadata, next_version, set_version  # noqa: E402

BOT_NAME = "github-actions[bot]"
BOT_EMAIL = "41898282+github-actions[bot]@users.noreply.github.com"
MARKER = "ScreenQuickSplit release: "


def run(*args: str, root: Path = ROOT) -> str:
    return subprocess.check_output(args, cwd=root, text=True).strip()


def git(*args: str, root: Path = ROOT) -> str:
    return run("git", *args, root=root)


def commit(message: str, root: Path) -> str:
    git("add", "--", *VERSION_FILES, root=root)
    git("-c", f"user.name={BOT_NAME}", "-c", f"user.email={BOT_EMAIL}",
        "commit", "-m", message, root=root)
    return git("rev-parse", "HEAD", root=root)


def merge_event_for_push(event: dict, repository: str) -> dict | None:
    """Resolve the pushed tip, never the latest or an arbitrary associated PR."""
    sha = event.get("after", "")
    if (event.get("ref") != "refs/heads/main" or event.get("deleted") is not False
            or event.get("repository", {}).get("full_name") != repository
            or not re.fullmatch(r"[0-9a-f]{40}", sha)):
        raise ValueError("Expected a push to this repository's main branch")
    pages = json.loads(run("gh", "api", "--paginate", "--slurp",
                           f"repos/{repository}/commits/{sha}/pulls?per_page=100"))
    matches = [pr for page in pages for pr in page if pr.get("merged_at")
               and pr.get("merge_commit_sha") == sha and pr["base"]["ref"] == "main"
               and pr["base"]["repo"]["full_name"] == repository]
    if not matches:
        return None
    if len(matches) != 1:
        raise ValueError("Multiple merged pull requests claim the pushed commit")
    return {"action": "closed", "pull_request": {**matches[0], "merged": True}}


def merged_pr(event: dict, repository: str) -> dict:
    pr = event.get("pull_request", {})
    if (event.get("action") != "closed" or pr.get("merged") is not True
            or pr.get("base", {}).get("ref") != "main"
            or pr.get("base", {}).get("repo", {}).get("full_name") != repository):
        raise ValueError("Release requires a merged pull request into this repository's main")
    sha = pr.get("merge_commit_sha", "")
    number = pr.get("number")
    if not re.fullmatch(r"[0-9a-f]{40}", sha) or type(number) is not int or number <= 0:
        raise ValueError("Invalid merged pull request identity")
    return {"pr": number, "merge": sha, "title": pr.get("title", "")}


def fetch(root: Path) -> str:
    git("fetch", "--no-tags", "origin", "refs/heads/main:refs/remotes/origin/main", root=root)
    git("fetch", "--tags", "origin", root=root)
    return git("rev-parse", "origin/main", root=root)


def prior_release(pr: dict, root: Path) -> dict | None:
    found = []
    for tag in git("tag", "--list", "v*", root=root).splitlines():
        if not re.fullmatch(r"v\d+\.\d+\.\d+", tag):
            continue
        message = git("for-each-ref", "--format=%(contents)", f"refs/tags/{tag}", root=root)
        if not message.startswith(MARKER):
            continue
        record = json.loads(message[len(MARKER):])
        if record.get("pr") != pr["pr"]:
            continue
        if record.get("merge") != pr["merge"] or record.get("tag") != tag:
            raise ValueError("Existing release tag conflicts with the merged PR")
        record["candidate"] = git("rev-parse", f"{tag}^{{commit}}", root=root)
        found.append(record)
    if len(found) > 1:
        raise ValueError("Multiple release tags claim this PR")
    return found[0] if found else None


def github_release(repository: str, tag: str) -> dict | None:
    # A paginated list distinguishes absence from an authentication/network error.
    pages = json.loads(run("gh", "api", "--paginate", "--slurp",
                           f"repos/{repository}/releases?per_page=100"))
    return next((release for page in pages for release in page if release["tag_name"] == tag), None)


def verify_published(release: dict, info: dict) -> None:
    expected = {info["dmg"], "SHA256SUMS.txt"}
    assets = {asset["name"]: asset for asset in release["assets"]}
    if (set(assets) != expected or any(asset["state"] != "uploaded" or asset["size"] <= 0
                                     for asset in assets.values())):
        raise ValueError("Published release assets are incomplete; refusing to overwrite them")


def save_plan(plan: dict, path: Path) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(plan, indent=2) + "\n")
    if output := os.environ.get("GITHUB_OUTPUT"):
        with Path(output).open("a") as stream:
            stream.write(f"build={str(plan['build_needed']).lower()}\ntag={plan['tag']}\n")


def prepare(event: dict, repository: str, path: Path, root: Path = ROOT) -> dict:
    pr = merged_pr(event, repository)
    if git("status", "--porcelain", root=root):
        raise ValueError("Release preparation requires a clean checkout")
    main = fetch(root)
    git("merge-base", "--is-ancestor", pr["merge"], main, root=root)
    previous = prior_release(pr, root)
    if previous:
        git("checkout", "--detach", previous["candidate"], root=root)
        info = metadata(root, tag=previous["tag"])
        release = github_release(repository, previous["tag"])
        if release and not release["draft"]:
            verify_published(release, info)
        plan = {**previous, **info, "repository": repository,
                "build_needed": release is None or release["draft"], "reserved": True}
    else:
        git("checkout", "--detach", main, root=root)
        base = metadata(root)
        # Only the PR that introduced the prepared version may claim it.
        parents = git("rev-list", "--parents", "-n", "1", pr["merge"], root=root).split()

        def identity(ref: str) -> tuple[str, str]:
            xml = git("show", f"{ref}:resources/macos/AppInfo.plist", root=root)
            info = plistlib.loads(xml.encode())
            return info["CFBundleShortVersionString"], info["CFBundleVersion"]

        merged = identity(pr["merge"])
        before = identity(parents[1]) if len(parents) > 1 else merged
        prepared = before != merged
        version = next_version(before[0] if prepared else base["version"], pr["title"])
        tag = f"v{version}"
        if git("tag", "--list", tag, root=root) or github_release(repository, tag):
            raise ValueError(f"Version {tag} already exists but is not assigned to this PR")
        if prepared:
            if merged != (version, str(int(before[1]) + 1)):
                raise ValueError("Prepared version or build does not match the PR bump")
            git("checkout", "--detach", pr["merge"], root=root)
            info = metadata(root, tag=tag)
            candidate = pr["merge"]
            main = candidate
            base = info
        else:
            info = set_version(root, version, str(int(base["build"]) + 1))
            candidate = commit(f"chore(release): {tag} for PR #{pr['pr']}", root)
        plan = {**pr, **info, "repository": repository, "base": main,
                "base_version": base["version"], "base_build": base["build"],
                "candidate": candidate, "build_needed": True, "reserved": False}
    save_plan(plan, path)
    return plan


def reserve(plan: dict, root: Path = ROOT) -> None:
    """Atomically publish main metadata and the immutable tested release tag."""
    if plan["reserved"]:
        return
    record = {key: plan[key] for key in ("pr", "merge", "tag", "base", "title")}
    git("-c", f"user.name={BOT_NAME}", "-c", f"user.email={BOT_EMAIL}", "tag", "-a",
        plan["tag"], plan["candidate"], "-m", MARKER + json.dumps(record), root=root)
    for _ in range(3):
        # Fetch main without tags: the candidate tag exists only locally until atomic push.
        git("fetch", "--no-tags", "origin", "refs/heads/main:refs/remotes/origin/main", root=root)
        main = git("rev-parse", "origin/main", root=root)
        git("merge-base", "--is-ancestor", plan["base"], main, root=root)
        if main == plan["base"] or plan["candidate"] == plan["base"]:
            target = main if plan["candidate"] == plan["base"] else plan["candidate"]
        else:
            git("checkout", "--detach", main, root=root)
            current = metadata(root)
            if (current["version"], current["build"]) != (plan["base_version"], plan["base_build"]):
                raise ValueError("Main version changed during release; rerun to recalculate")
            # Reapply only version fields, preserving new code and dependency changes.
            set_version(root, plan["version"], plan["build"])
            target = commit(f"chore(release): record {plan['tag']} for PR #{plan['pr']}", root)
        result = subprocess.run(
            ["git", "-c", "push.followTags=false", "push", "--atomic", "--no-follow-tags",
             "origin", f"{target}:refs/heads/main", f"refs/tags/{plan['tag']}"], cwd=root)
        git("checkout", "--detach", plan["candidate"], root=root)
        if result.returncode == 0:
            plan["reserved"] = True
            return
        # A lost response may hide a successful push. Never allocate a second version.
        remote = git("ls-remote", "origin", f"refs/tags/{plan['tag']}^{{}}", root=root)
        if remote:
            if remote.split()[0] != plan["candidate"]:
                raise ValueError("Remote tag points to a different release commit")
            plan["reserved"] = True
            return
    raise RuntimeError("Could not fast-forward main and create the release tag; rerun the workflow")


def publish(plan: dict, root: Path = ROOT) -> None:
    if git("rev-parse", "HEAD", root=root) != plan["candidate"]:
        raise ValueError("Checkout does not match the tested release candidate")
    info = metadata(root, tag=plan["tag"], bundle=root / "dist/Screen Quick Split.app")
    image = root / "dist" / info["dmg"]
    sums = root / "dist/SHA256SUMS.txt"
    digest = hashlib.sha256(image.read_bytes()).hexdigest()
    if sums.read_text() != f"{digest}  {image.name}\n":
        raise ValueError("Release checksum does not match the built DMG")
    if git("status", "--porcelain", root=root):
        raise ValueError("Tracked files changed after preparing the release")
    reserve(plan, root)
    repository, tag = plan["repository"], plan["tag"]
    release = github_release(repository, tag)
    if release and not release["draft"]:
        verify_published(release, info)
        return
    if release is None:
        run("gh", "release", "create", tag, "--repo", repository, "--verify-tag", "--draft",
            "--prerelease", "--latest=false", "--title", f"Screen Quick Split {info['version']}",
            "--generate-notes", "--notes-file", str(root / ".github/release-notes.md"), root=root)
    # Only an unpublished draft can have its incomplete asset pair replaced on retry.
    run("gh", "release", "upload", tag, str(image), str(sums), "--repo", repository,
        "--clobber", root=root)
    draft = github_release(repository, tag)
    if not draft or not draft["draft"]:
        raise ValueError("Expected an unpublished draft before final publication")
    verify_published(draft, info)
    assets = {asset["name"]: asset for asset in draft["assets"]}
    for file in (image, sums):
        expected = "sha256:" + hashlib.sha256(file.read_bytes()).hexdigest()
        if assets[file.name].get("digest") != expected:
            raise ValueError("Uploaded asset digest differs from the verified local artifact")
    run("gh", "release", "edit", tag, "--repo", repository, "--draft=false",
        "--prerelease", "--latest=false", root=root)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=("prepare", "publish"))
    parser.add_argument("--plan", type=Path, default=ROOT / "build/release-plan.json")
    args = parser.parse_args()
    if args.command == "prepare":
        repository = os.environ["GITHUB_REPOSITORY"]
        push = json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_text())
        event = merge_event_for_push(push, repository)
        if event is None:
            print("No merged pull request for this push; skipping release.")
            return
        plan = prepare(event, repository, args.plan)
        print(json.dumps(plan, indent=2))
    else:
        publish(json.loads(args.plan.read_text()))


if __name__ == "__main__":
    main()
