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

Local group: `2026-11-30-split-editor-regression` under `build/experiments/`.
See `RESULTS.md` and `telemetry/live-20261130T134314/summary.json` when available.
Use the [experiment workflow](../../screenquicksplit-experiments/SKILL.md) for follow-ups.

## Integration pitfalls

- Recreating both stable identities can replay the Dell's independent-output role.
  Check extended eligibility before creation. Only the same unremoved, unmirrored,
  non-presenting endpoint may proceed; the replay alone does not establish binding.
  Allow for MonitorPanel lag. A false presentation flag during detach is not proof
  of takeover. Recheck physical evidence across teardown and retries.
- Re-resolve modes after unmirroring. Keep preset, full, current and requested
  widths, not every drag position. Check backing pixels separately from points.
- During Arrange, hide and revoke publication before reanchoring. Require fresh
  frames after settling; destination removal and loss of ownership take precedence.
- Classify AX roles before inspecting windows. Keep readable siblings and require
  fresh AX membership before clearing remembered Private windows. Use reserved
  screen geometry to identify menu-bar surfaces, not app names or height cutoffs.
