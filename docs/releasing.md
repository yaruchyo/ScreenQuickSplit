# Build and publish a technical preview

The current distribution is an **arm64, ad-hoc-signed, non-notarized prerelease**.
No Apple Developer membership or signing secrets are used. Local development builds
continue to use their configured persistent identity unless explicitly overridden.

The repository's [Business Source License 1.1](../LICENSE), including its parameters
and future MIT text, is copied into the application and DMG as `LICENSE.txt`.
Packaging verifies both copies against the repository license. Rebuild the app
after a license change before packaging it.

Each specific version transitions to MIT four years after its first public
distribution under BSL. Preserve public commit/release dates: publishing source
can start that period before a binary release. A later release does not reset an
older version's period. The Additional Use Grant permits personal, noncommercial
production use; the standard BSL terms also permit everyone's non-production use.

## Local verification

Use Python 3.12/3.13, Xcode or Command Line Tools, and `uv`:

```sh
uv run --locked python -B tools/test.py
uv run --locked ruff check tools tests/tooling .agents/skills/*/scripts
python3 -B tools/release_metadata.py
CODE_SIGN_IDENTITY=- python3 -B tools/build.py
python3 -B tools/package_dmg.py
```

The packager checks the signed app/helper, matching versions, arm64 executables,
read-only image format, mounted contents, and Applications shortcut. It generates:

```text
dist/ScreenQuickSplit-<version>-arm64.dmg
dist/SHA256SUMS.txt
```

It does not install or launch the application, change a display role, or request
privacy permissions. It mounts the image read-only for verification and unmounts it.
Earlier output is retained if creation or verification fails.

## Choose the next version with the pull request title

Every merged PR releases a version. Use a Conventional Commit title:

| Title | Bump | Example from 0.5.8 |
|---|---|---|
| `feat: add a feature` | Minor | 0.6.0 |
| `fix: correct a bug` | Patch | 0.5.9 |
| `chore: update tooling` | Patch | 0.5.9 |
| `docs: update README` | Patch | 0.5.9 |
| `refactor:`, `test:`, `ci:`, `perf:`, `build:`, `style:`, `revert:` | Patch | 0.5.9 |
| Any supported prefix with `!`, e.g. `feat!:` or `fix(api)!:` | Major | 1.0.0 |

Optional scopes work: `fix(renderer): recover after reconnect`. A nonempty
description is required. Unsupported titles fail before allocating a version.
The title is read as data from the event JSON, never interpolated into shell code.
Breaking-change bodies are not used: put `!` in the PR title.

By default CI applies the title’s bump and increments the build once. To test that
version locally before merging, run `python3 -B -c 'from tools.release_metadata import ROOT, set_version; set_version(ROOT, "0.5.11", "17")'` (example from 0.5.10 build 16).
Commit all five updated files: Swift identity, both plists, `pyproject.toml` and
`uv.lock`. Verify with `python3 -B tools/release_metadata.py --tag v<version>`.
Use a matching PR title. CI validates the prepared version and build, then uses
them without another bump. Leave tagging to CI. Keep bundle IDs and owner names stable.

## GitHub workflows

### Release merged pull request

`.github/workflows/release.yml` runs on pushes to `main`. It queries GitHub for
pull requests associated with the pushed tip and requires exactly one merged PR
into this repository's `main` with that exact merge SHA. This supports merged
fork PRs without checking out an unmerged head or requiring a privileged PR trigger.
A direct push without a matching PR skips publication. API errors and ambiguous
matches fail the run. If GitHub has not yet linked a merge, rerun the original
push workflow once the association is visible.

The release sequence is:

1. Fetch `main` and confirm the event's merged commit is an ancestor.
2. Validate a version prepared in the merge against its first parent and the PR title. Otherwise, apply the title’s bump to current `main` in a local release commit.
3. Test and lint that pinned snapshot, then build and verify the signed arm64 DMG.
4. Atomically push the version update to `main` and an annotated `vMAJOR.MINOR.PATCH`
   tag identifying the PR, merge commit, and source snapshot.
5. Create an unpublished draft, upload the DMG and `SHA256SUMS.txt`, verify uploaded
   asset digests, then publish it as a prerelease (not Latest).

The version commit uses `github-actions[bot]` and its GitHub noreply email. The
workflow publishes directly, so it does not depend on a bot-created tag triggering
another workflow. Release notes combine `.github/release-notes.md` with GitHub's
generated notes. Publishing starts only after tests and packaging succeed.

### Manual technical preview

`.github/workflows/ci.yml` is manual-only (`workflow_dispatch`). It tests, lints,
builds, packages, and uploads a 14-day Actions artifact. It does not bump versions
or create releases. It remains available for explicitly requested pre-merge checks:

```sh
gh workflow run ci.yml --repo yaruchyo/ScreenQuickSplit --ref <branch>
```

Both use the Apple Silicon `macos-26` runner, Xcode 26.3 and Python 3.13. Actions are
pinned to reviewed commit SHAs. Runner images evolve, so a missing toolchain must be
reviewed rather than silently bypassing checks. This runner OS need not match the
supported runtime: CI tests are hardware-free and never enable output attachment.

Publishing uses `GITHUB_TOKEN` with `contents: write`, scoped to the release job.
No personal token or Apple certificate is needed. If branch rules are enabled,
they must permit the release bot's fast-forward version commit; the workflow does
not bypass protections or force-push. You review and merge PRs manually.

## Concurrent merges and retries

The shared `release-main` concurrency group uses `queue: max` and never cancels an
active release. GitHub supports up to 100 pending runs; queue order is not a
guarantee of PR merge order. Each job pins the latest `main` snapshot when it starts,
so it can include other PRs already merged. The tag always identifies exactly the
candidate that was tested and built; version bumps follow release execution order.

A locally prepared version is tagged at the tested merge commit; later commits stay on `main`.
For an automatic bump, if another PR merges during the build, only version fields are applied to the new
`main` tip and pushed without force. Its newer code/dependency changes are preserved;
the release tag still points to the original tested candidate. This produces a
separate metadata commit on `main` in that race. Conflicting version edits fail
rather than overwrite a manual version change. Newer merges get their own releases.

Use **Actions → Release merged pull request → Re-run all jobs** to retry a failure.
Before the atomic push there is no remote version/tag allocation. After that push,
the tag's PR receipt makes retries reuse the same candidate and version. Incomplete
draft assets can be replaced; already-published release assets are never overwritten.
A completed release is a no-op on rerun. An unrelated tag/version conflict fails
explicitly. Network/API errors are not treated as missing releases.

If a run was canceled before allocation, rerun that original merged-PR run. Invalid
titles remain in the original event on rerun; check the PR title before merging.
Manual recovery of a malformed-title event or an externally modified published
release requires inspecting the source/tag/asset state first.

The README links to the Releases listing rather than `/releases/latest`, because
these assets are prereleases.

## First-download acceptance

On a supported Mac, separately validate the actual downloaded/quarantined DMG:
copy to Applications, app/helper launch approval, first-run Setup, authorization
cancellation, runtime role refresh, permission grants, activation, release, and
restoration. Installation and system-setting tests require explicit authorization.

Receipt/command tests in temporary folders do not prove that macOS's authorization
UI, Gatekeeper, TCC, or WindowServer will accept the packaged application. Record
those results and remaining limitations before describing a release as validated.

Future Developer ID distribution would add Hardened Runtime, secure timestamps,
notarization and stapling, and would need its own helper/permission validation.
