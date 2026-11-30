# Split mode validation evidence

Read this when revisiting mode-inventory timing or unsupported-width handling.
These observations explain the retained design; source and tests define current
implementation. This is bounded evidence, not a release-by-release changelog.

## Findings and decisions

The November 30, 2026 split-editor trials used a MacBook and unscaled Dell U3425WE
at 3440×1440 on macOS build `26B131`.

- Initial attempts found online virtual displays with empty mode lists. Wait for
  the advertised inventory before deciding whether a mode is usable.
- WindowServer marked the 344×1440 Private mode requested by 90/10 unsupported at
  both 60 and 120 Hz. Presence in the mode list is insufficient evidence of support.
- Retaining a bounded preset inventory allowed inspection to reject 90/10 before
  stopping healthy feeds. An unregistered custom width may need a mode-list mutation
  first; a failure there can require normal release/recovery.

This is not a universal minimum desktop width. Preserve the distinction between
inventory readiness, usability, selected mode and fresh captured dimensions.

## Verification and limits

The 0.5.4 development trial verified Full → 74/26 → 50/50 → custom 65/35 → 74/26 →
Full → 50/50, retaining the same two virtual IDs with fresh-frame/topology readback.
The final 90/10 request was declined during inspection, keeping the working 50/50
session intact.

Release initially failed an AX inspection in PyCharm. Normal Quit retried cleanup
successfully, with no sources or pending attachment obligations and observed helper
exit. The subsequent 0.5.5 refactor passed hardware-free and installed-helper checks;
that release did not repeat the live resize sequence. These checks do not establish
physical-panel latency, other-monitor compatibility or meeting-app privacy.

Local raw evidence is under `build/experiments/split-editor-regression-20261130/`,
particularly `RESULTS.md` and `live-20261130T134314/summary.json`. These ignored files
may be absent from a fresh checkout. Preserve existing evidence and use a new folder
for follow-up trials; obtain explicit authorization for live display changes.
