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

## Prepare a version

Update these metadata together:

- `ProductIdentity.version` and `build` in `Sources/ScreenQuickSplitProtocol/SessionProtocol.swift`.
- `CFBundleShortVersionString` and `CFBundleVersion` in both `resources/macos/*Info.plist` files.
- The project version in `pyproject.toml`; refresh `uv.lock` with `uv lock`.

`tools/release_metadata.py --tag v<version>` rejects inconsistent metadata. Keep
bundle IDs, executable names, and window-owner attribution stable.

## GitHub workflows

### Build technical preview

`.github/workflows/ci.yml` runs on pull requests, pushes to `main`/`master`, and manual
dispatch. It tests, lints, builds, packages, and uploads a 14-day workflow artifact.
It has read-only repository permissions and does not create a release.

### Publish technical preview

`.github/workflows/release.yml` runs on a `vMAJOR.MINOR.PATCH` tag push, or manual
dispatch with an existing tag. It checks out that exact tag, performs all checks,
then verifies the checksum and calls `gh release create` directly. Release notes
come from `.github/release-notes.md` plus GitHub's generated notes. The result is a
prerelease with the DMG and checksum attached, not marked Latest. GitHub rejects an
existing release; inspect incomplete drafts explicitly before retrying.

Both use the Apple Silicon `macos-26` runner, Xcode 26.3 and Python 3.13. Actions are
pinned to reviewed commit SHAs. Runner images evolve, so a missing toolchain must be
reviewed rather than silently bypassing checks. This runner OS need not match the
supported runtime: CI tests are hardware-free and never enable output attachment.

Publishing uses `GITHUB_TOKEN` with `contents: write`, scoped to the release job.
No personal token or Apple certificate is needed. Keep write-enabled release runs
limited to trusted tags/workflow dispatches.

## Publish when ready

The repository remote is `git@github.com:yaruchyo/ScreenQuickSplit.git`. Confirm
that GitHub/SSH authentication uses the intended `yaruchyo` account. The local
branch may be `master` while an empty GitHub repository initially names `main`;
choose the destination deliberately on the first push.

After reviewing and committing the release changes, an example first publication is:

```sh
git push -u origin HEAD:main
git tag -a v0.5.6 -m "Screen Quick Split 0.5.6 technical preview"
git push origin v0.5.6
```

These are publishing commands, not part of local validation. A manual workflow
dispatch requires the workflow to exist on the remote default branch already:

```sh
gh workflow run release.yml --repo yaruchyo/ScreenQuickSplit -f tag=v0.5.6
```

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
