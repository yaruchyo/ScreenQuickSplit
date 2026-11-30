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
| Authorized installation | `python3 -B tools/install.py` ([installer](../../../tools/install.py)) |
| Signing configuration | [signing.py](../../../tools/signing.py), [setup_signing.py](../../../tools/setup_signing.py) |
| Skill links/frontmatter only | `python3 -B .agents/skills/screenquicksplit-development/scripts/validate_repository.py` |

The test runner selects XCTest or the hardware-free CLT runners. Match test scope
to the changed boundary in [tests](../../../tests/); reuse existing fixtures.
Prefer observable outcomes and concrete regressions over mocks that repeat code.
Keep distinct failure cases for publication, recovery and installation rollback.
Compare packaging metadata to its source rather than hard-coding each release.

For installation, quit the app/helper normally first. Inspect
[EntryPoint.swift](../../../Sources/ScreenQuickSplitApp/EntryPoint.swift) for the
status/quit installation check. Launch the signed bundle through LaunchServices.
Display/permission changes require live authorization; consult
[macOS](../screenquicksplit-macos/SKILL.md). Build success and submitted frames do
not prove panel behavior, privacy or latency. Report checks and limitations in chat.
