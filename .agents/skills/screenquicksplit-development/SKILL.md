---
name: screenquicksplit-development
description: "Run Screen Quick Split tests, build, sign, install or clean generated test outputs."
---

# Development

Run from the repository root:

- [Tests](../../../tools/test.py): `uv run python -B tools/test.py` (includes architecture and skill checks).
- Lint: `uv run ruff check tools tests/tooling .agents/skills/*/scripts`.
- [Signed build](../../../tools/build.py): `python3 -B tools/build.py` (`build/swift/` → `dist/`).
- [Install](../../../tools/install.py) when authorized: quit normally, then `python3 -B tools/install.py`.

Keep source in [tests/](../../../tests/). Register App and Protocol cases in their CLT runners.
Generated test output belongs in `build/tests/` (`app`, `core`, `renderer`, `setup`, `architecture`, `xctest`).
Clean only verified scratch output. Preserve [experiment evidence](../screenquicksplit-experiments/SKILL.md).

Keep setup tests sandboxed. Live checks require authorization; see [macOS](../screenquicksplit-macos/SKILL.md).
Use the [release guide](../../../docs/releasing.md) for packaging and versioning.
