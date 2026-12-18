# Reusable experiment findings

These conclusions concern the M4 Max, macOS 27.2.1 (26B131) and Dell U3425WE
at 120 Hz. Look up topic names in `build/experiments/INDEX.md`; local folders
use `YYYY-MM-DD-topic` and may be absent in another worktree. Recheck the current
source, build and hardware before extrapolating.

## Keep responsiveness as a control

- `edr-ramp` and `edr-energy`: on a capable built-in host, requesting 1.2 headroom
  on both Split layers while keeping capture SDR avoided brightness bursts after
  inactivity. Bursts returned at 1.1. Recheck responsiveness, energy use and
  [colour accuracy](../../screenquicksplit-mail-colorsync/references/investigation-decisions.md)
  independently on other hardware or OS versions.
- `arrange-private-offset`: AppKit can move the carrier across a source during
  Arrange. Revoke old frames, wait for valid geometry, then republish. Verify
  isolation at the receiver; local geometry cannot establish what was visible in flight.

## Avoid repeating inconclusive or rejected approaches

- `capture-matrix`: stopping both helper feeds did not eliminate recorded stalls.
  One Metal drawable raised helper CPU from about 10% to 25% of a core. Neither
  proves a universal macOS bottleneck. Reconsider only with a new mechanism or
  controlled evidence that the renderer is limiting delivery.
- Compare total system cost and visible motion across workloads. Moving work
  between processes can hide a regression. Neither source reuse nor an App Nap
  assertion reliably removed first-hover stalls.
- `edr-energy`: one static Private audit found 2,406 of 2,489 consecutive frames
  identical. After a `replayd` interruption the unchanged control produced almost
  no static frames. Comparing every pixel cost more CPU with both panes moving.
  Revisit only if redundant activity persists within a matched service lifetime.
- `trace-first-motion`: a recording reported drawn frames despite a static image
  after topology recreation. Validate content before aggregating. `dock-observer-control`:
  the asymmetry persisted without AX polling. Keep recorded motion and physical
  responsiveness separate; never treat proxy request counts as sent frames.
