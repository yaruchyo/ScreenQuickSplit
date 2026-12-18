---
name: screenquicksplit-development
description: "Build, test, sign and install ScreenQuickSplit, or select validation for a code change."
---

# Development

Run from repository root; inspect the relevant script for options and side effects.

| Task | Entry point |
|---|---|
| Native and tooling tests | `uv run python -B tools/test.py` ([runner](../../../tools/test.py)) |
| One tooling suite | `uv run python -B -m pytest -q tests/tooling/<file>` |
| Lint | `uv run ruff check tools tests/tooling .agents/skills/*/scripts` |
| Signed release build | `python3 -B tools/build.py` ([builder](../../../tools/build.py)) |
| Passive performance trace | `python3 -B tools/performance_trace.py --help` ([optional frame timings](../../../tools/performance_trace.py)); confirm recorded content after topology changes, not just OBS frame counts. |
| Preview DMG / release identity | [packager](../../../tools/package_dmg.py), [metadata](../../../tools/release_metadata.py), [release guide](../../../docs/releasing.md) |
| Authorized installation | `python3 -B tools/install.py` ([installer](../../../tools/install.py)) |
| Signing configuration | [signing.py](../../../tools/signing.py), [setup_signing.py](../../../tools/setup_signing.py) |
| Skill links/frontmatter only | `python3 -B .agents/skills/screenquicksplit-development/scripts/validate_repository.py` |

The test runner selects XCTest or the hardware-free CLT runners. Match test scope
to the changed boundary in [tests](../../../tests/); reuse existing fixtures.
Prefer observable outcomes and concrete regressions over mocks that repeat code.
Keep distinct failure cases for publication, recovery and installation rollback.
Compare packaging metadata to its source rather than hard-coding each release.

Preview CI uses explicit ad-hoc signing and never grants runtime compatibility.
Automatic releases start only after a PR merges into `main`; its Conventional
Commit title controls the version bump. Do not hand-bump versions or push release
tags. The [release guide](../../../docs/releasing.md) covers retries and concurrency.
Native setup tests redirect every effect to temporary repository build folders;
they must never invoke administrator authorization or write `/Library`. DMG checks
mount read-only and verify app/helper signatures and architecture before publishing.

For split changes, use App tests for intent/persistence and Core tests for geometry
and transitions. Register new App/Protocol test methods in their explicit CLT runners
so they execute under both CLT and XCTest. Native mode availability requires a
separately authorized live trial; fake-client tests do not establish it.

For installation, quit the app/helper normally first. Inspect
[EntryPoint.swift](../../../Sources/ScreenQuickSplitApp/EntryPoint.swift) for the
status/quit installation check. Launch the signed bundle through LaunchServices.
Display/permission changes require live authorization; consult
[macOS](../screenquicksplit-macos/SKILL.md). Build success and submitted frames do
not prove panel behavior, privacy or latency. Report checks and limitations in chat.

Live resize checks cover mode and ratio changes, retained identities, actual sizes,
fresh frames, unsupported requests and verified cleanup/exit. See
[split validation evidence](../screenquicksplit-macos/references/split-validation.md)
for the prior findings and their limits.
