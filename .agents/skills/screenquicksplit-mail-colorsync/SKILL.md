---
name: screenquicksplit-mail-colorsync
description: "Diagnose Apple Mail hangs, ColorSync CPU/profile churn, colour-pipeline issues and related AX failures during ScreenQuickSplit virtual-display sessions. Use when these symptoms recur, when changing virtual-monitor identity or capture/carrier colour settings, or when evaluating SkyLight alternatives, the Mail fix, or legacy-profile repair."
---

# Mail / ColorSync troubleshooting

Start with the [macOS integration constraints](../screenquicksplit-macos/SKILL.md).
Read [investigation and decisions](references/investigation-decisions.md) before
changing colour handling, revisiting output alternatives, or repairing profiles.
That reference preserves the evidence independently of the temporary Open Questions
list and ignored build artifacts. Source defines the current implementation.

## Current decisions

- Keep persistent, distinct virtual-monitor identities across launches, modes and
  releases: vendor `0xD051`, Presentation product `0x5351` / serial `1`, Private
  product `0x5352` / serial `2`. Track session ownership separately. Randomizing
  these fields accumulated persistent ColorSync profiles and registrations.
- Preserve virtual objects and identities across divider changes. For mode-list
  bounds and unsupported-mode handling, consult the
  [macOS skill](../screenquicksplit-macos/SKILL.md#mode-inventory-and-resizing).
- Retain explicit D65/sRGB descriptor chromaticities, the dedicated serial event
  queue, and cold-start topology normalization. The combined original fix worked
  on build `26B131`; its individual contributions were not experimentally isolated.
- Keep default colour spaces. Split requests bounded headroom on its layers on capable built-in hosts to avoid brightness ramps during Dock reveal. This is separate from SDR capture and ICC profile selection. On the tested SDR/BGRA8 path,
  CVPixelBuffer and IOSurface carried matching ICCs and default capture matched
  known patches. Explicit sRGB introduced small rounding differences without a
  demonstrated improvement. An unnamed ICC colour space is not an untagged buffer.
- Retain the build-guarded SLS output route. The pipeline is virtual desktops →
  ScreenCaptureKit → IOSurface-backed CALayers → helper carrier →
  `SLSSetPresentationDisplayApp` on the selected output (verified on the Dell).
  Virtual-source identity and physical-output selection are separate concerns. Capture correctness does not
  establish the final SLS conversion or physical-panel colour accuracy.
- Treat obsolete-profile repair as a one-time, evidence-driven migration. Production
  relies on macOS registration for `CGVirtualDisplay`; current profiles persist
  after release. Routine unregistering/deletion is not part of the normal lifecycle.
- Keep full profile queries, copying and hashing in bounded diagnostics. Public
  ColorSync calls can block; cold experimental queries took tens of milliseconds.
  Preserve the existing rendering path rather than adding an unproven conversion.

## Choose the diagnostic path

| Symptom | Evidence and next step |
|---|---|
| Mail unresponsive, AX `cannotComplete`, ColorSync CPU | Sample Mail's main thread and services during the active session. The original stack was `+[NSColorList _colorSyncProfileRepositoryChanged:]` → `iterate_installed_profiles` → `ColorSyncXPCProfileCacheQuery` → synchronous XPC. AX retries cannot fix that block. |
| AX reads succeed, placement fails | Compare requested, observed and destination rectangles. Since 0.5.3, required initial target-display placements are clamped without resizing. Split resizing separately fits affected windows. The app's own AX retry mover can clamp positions; do not automatically blame the application or ColorSync. |
| Wrong colour or suspected metadata loss | Compare source profile, CV attachments and IOSurface properties separately. Use synthetic tagged patches. Null name/primaries fields do not negate a valid attached ICC. Measure the physical output separately if that is the complaint. |
| Lost attachment, stuck release or retry | Inspect destination validity, `cleanup_context`, retained resources and readbacks. Use the [architecture skill](../screenquicksplit-architecture/SKILL.md); placement/recovery fixes are not additional proven cures for the original Mail hang. |

## Diagnose a recurrence

1. Establish the installed/running version, helper generation, resources and mode
   using `~/Library/Application Support/ScreenQuickSplit/session-status.json` and
   `helper.jsonl`. Legacy `status.json` can be stale. Preserve normal release and
   recovery ownership before starting another helper; do not steal its IPC reader.
2. Discover current Mail and ColorSync PIDs. Use `sample <pid> 2 10 -file <path>`
   while the session is active; inspect main-thread share, event-loop return and
   repeated settled samples. Use repeated `top` observations for `colorsyncd`,
   `colorsync.useragent` and `colorsync.displayservices`. Capture stacks/metadata
   rather than Mail content or arbitrary desktop images.
3. Distinguish transient notification work from sustained blockage. A single
   ColorSync frame is not a hang, and quietness only after release is insufficient.
   Parsers must recognize main-thread header variants, including
   `Main Thread DispatchQueue_<multiple>`; unparsed evidence is unknown, not healthy.
4. Inventory names, embedded monitor identities, hashes and write times under
   `/Library/ColorSync/Profiles/Displays`. Compare fresh launches and sustained
   active states. A changed full-file hash may be only the ICC creation timestamp:
   compare header fields and individual tag payloads before claiming a changed
   transform. Separate device-description tags from colour-transform tags.
5. Diagnose registration accumulation separately from files. Moving an ICC file
   does not prove device unregistration. Root-owned registry inspection/repair
   requires administrator authorization. Preserve physical profiles and current
   stable virtual identities, including offline ones.

## Source map

| Area | Inspect |
|---|---|
| Monitor identity, colour descriptor, physical configuration | [Displays.swift](../../../Sources/SessionRenderer/Displays.swift), [VirtualDisplay.h](../../../Sources/OutputBridge/include/VirtualDisplay.h) |
| Capture buffers and layer composition | [SessionFeed.swift](../../../Sources/SessionRenderer/SessionFeed.swift), [SessionComposite.swift](../../../Sources/SessionRenderer/SessionComposite.swift) |
| Native SLS effects and compatibility checks | [ProcessNameOutputAttachment.swift](../../../Sources/SessionRenderer/ProcessNameOutputAttachment.swift), [output bridge](../../../Sources/OutputBridge/ScreenQuickSplitOutputBridge.m) |
| Shared attachment lifecycle and cleanup policy | [OutputAttachmentSession.swift](../../../Sources/SessionRenderer/OutputAttachmentSession.swift), [OutputAttachmentState.swift](../../../Sources/SessionCore/OutputAttachmentState.swift), [OutputReleasePolicy.swift](../../../Sources/SessionCore/OutputReleasePolicy.swift) |
| Topology, teardown and final physical restoration | [RetainedSessionBackend.swift](../../../Sources/SessionRenderer/RetainedSessionBackend.swift) |
| AX timing, geometry and saved window intent | [Windows.swift](../../../Sources/SessionRenderer/Windows.swift), [SessionWindowMemory.swift](../../../Sources/SessionRenderer/SessionWindowMemory.swift) |

## Repair and validation

- Before repair, follow the [targeted repair procedure](references/investigation-decisions.md#targeted-legacy-profile-repair).
  Verify ownership, exact backups/hashes and obsolete UUIDs; preserve current and
  physical identities. Broad cache deletion and direct registry editing were not
  needed. Historical helper scripts require review before reuse.
- Use [Development](../screenquicksplit-development/SKILL.md) for builds/tests and
  installation. Launch the signed bundle through LaunchServices: direct shell
  execution reported different effective AX/SCK permissions in the investigation.
  Preserve signing identity; inspect actual grants rather than assuming continuity.
- With live authorization, run Prepare → Split → Full → Split → Full → Release →
  Quit on fresh helpers. Verify correlated protocol `ok`, `ready`, expected mode,
  cleanup obligations and process exit; a successful harness exit alone is inadequate.
- Compare immediate and settled active states, observing profile writes for about
  15 seconds before settled samples. Require stable identities, settled services,
  no sustained sampled Mail block, and verified release. Recorded counts/UUIDs are
  machine-specific, not acceptance constants for another Mac.
- Prepare independent experiment harnesses in parallel, but serialize live display
  trials: they share WindowServer, ColorSync and the physical Dell. Use the same
  signed binary for configuration comparisons and preserve failed-run evidence.
- Use the [validation records](references/investigation-decisions.md#validation-records)
  for evidence and limits. Helper timing, advertised refresh rates and layer assignment
  do not prove panel latency, scanout frequency, physical colour accuracy or every
  third-party sharing path.
