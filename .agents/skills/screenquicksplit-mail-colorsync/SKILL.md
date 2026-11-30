---
name: screenquicksplit-mail-colorsync
description: "Diagnose Apple Mail hangs, ColorSync CPU/profile churn and related AX timeouts during ScreenQuickSplit virtual-display sessions. Use when these symptoms recur, when changing virtual-monitor identity or colour metadata, or when reviewing the Mail fix and targeted legacy-profile repair."
---

# Mail / ColorSync troubleshooting

Start with the [macOS integration constraints](../screenquicksplit-macos/SKILL.md).
Use the [resolved decision](../../../OpenQuestions.md#oq-001--apple-mail-hangs-during-virtual-display-sessions)
for the outcome; inspect source for the current implementation.

## What the investigation established

- On macOS build `26B131`, Apple Mail hung during virtual-display sessions.
  Its main thread waited in `+[NSColorList _colorSyncProfileRepositoryChanged:]`
  → `iterate_installed_profiles` → `ColorSyncXPCProfileCacheQuery`
  → synchronous XPC. This was an observed hang, not a confirmed crash.
- Helper AX errors `-25204` (`cannotComplete`) included real reads lasting about
  150/300/450 ms. A blocked application can cause these timeouts; increasing retries
  or treating unreadable windows as closed does not fix the underlying block.
- Random product/serial numbers created persistent ColorSync identities on each
  helper launch. Full/Split retained the same objects, but fresh launches accumulated
  ICC files and device registrations.
- Stable IDs and moving the first 46 obsolete ICC files out of the active directory
  did not resolve the problem. Registrations remained in
  `/Library/Caches/ColorSync/com.apple.colorsync.devices` after their files moved.
- Unregistering those identities and adding explicit colour metadata improved live
  behaviour, but intermittent Mail waits and ColorSync activity remained. Another
  19 obsolete identities used the original `DellQuickSplit` name. After targeted
  cleanup of these too, two fresh sessions passed sustained active-state checks.
- During failures, ColorSync services consumed substantial CPU and repeatedly
  rewrote the physical Dell's ICC profile. That write activity was a diagnostic
  signal, not proof that the physical profile was corrupt. All four physical Dell
  profiles and the existing `DisplayIsTV=true` override were preserved.

The combined code changes and cleanup worked on this machine. The contribution of
the event queue, chromaticities and each cleanup step was not independently isolated;
do not present any one of them as a universally proven macOS fix.

## Implementation map

| Area | Implementation |
|---|---|
| Persistent monitor identity | [Displays.swift](../../../Sources/SessionRenderer/Displays.swift): vendor `0xD051`, Presentation product `0x5351` / serial `1`, Private product `0x5352` / serial `2`. Keep these stable across launches, mode changes and releases; session generations track ownership separately. |
| Colour metadata and callbacks | The same file supplies sRGB white point/primaries and a dedicated serial descriptor event queue. [VirtualDisplay.h](../../../Sources/OutputBridge/include/VirtualDisplay.h) declares the properties; runtime selector checks guard the private API. |
| Cold-start arrangement | [RetainedSessionBackend.swift](../../../Sources/SessionRenderer/RetainedSessionBackend.swift) validates the physical Dell role around topology configuration and normalizes remembered virtual arrangement. A stable UUID is not evidence of current output ownership. |
| Window diagnosis | [Windows.swift](../../../Sources/SessionRenderer/Windows.swift) records AX read duration/timeout and unverified placement geometry without window titles or Mail content. [SessionWindowMemory.swift](../../../Sources/SessionRenderer/SessionWindowMemory.swift) keeps necessary relocation verified and optional position restoration best-effort. |

The profile repair was a one-time machine repair, not automatic app startup cleanup.

## Diagnose a recurrence

1. Identify the running app/helper generation, retained resources and actual mode.
   Read `~/Library/Application Support/ScreenQuickSplit/session-status.json` and
   `helper.jsonl`; the legacy `status.json` can be stale. Preserve normal release
   and recovery ownership before starting another helper.
2. Discover current Mail and ColorSync PIDs rather than reusing recorded ones.
   Sample Mail with `sample <pid> 2 10 -file <path>` while the virtual session is
   active. Capture the main-thread stack and sample `colorsync.useragent` if hot.
   Use repeated `top` samples for `colorsyncd`, `colorsync.useragent` and
   `colorsync.displayservices`; a process listing alone is not a settled CPU check.
3. Inventory ICC filenames, embedded identities and modification times in
   `/Library/ColorSync/Profiles/Displays`. Compare before/after a fresh helper launch.
   Inspect the registry read-only if obsolete entries are suspected; root-owned
   diagnostics and repair require administrator authorization.
4. Distinguish transition notifications from sustained blockage. A sample containing
   a ColorSync frame is not sufficient to declare a hang: inspect its sample share,
   whether Mail returns to its event loop, later samples and continuing profile writes.
   Conversely, a quiet sample only after teardown does not establish session health.
5. If inspection succeeds but required placement fails, compare requested, observed
   and destination rectangles in `window-placement-unverified`. Diagnose geometry
   constraints separately from an unresponsive AX server. The earlier Mail-placement
   failure stopped recurring in final runs; no specific geometry defect was proven.

## Targeted repair, when obsolete app identities are confirmed

1. Release the session and quit normally. Confirm no app-owned virtual displays or
   cleanup obligations remain. Keep the current stable identities, even if offline.
2. Establish ownership from both the role/name and ICC `mmod` vendor/product/serial
   data. Historical names include `DellQuickSplit`, `ScreenQuickSplit` and
   `Screen Quick Split`, with Presentation/Private suffixes. A name alone is insufficient.
   The old formula was `product = roleWidth + offset`, `serial = roleIndex + 1 + offset`,
   with widths `2560`/`880` and indices `0`/`1`. Recorded randomized offsets were
   `1_000_000...4_000_000_000`; earlier verified experiments used `0`, `100_000`,
   `200_000` or `220_000`. Recheck provenance before applying these criteria elsewhere.
3. Back up exact candidate files and create a SHA-256 manifest. Verify the copies,
   then move only those candidates out of the active profile directory. Back up the
   device registry before unregistering anything.
4. Use public `ColorSyncUnregisterDevice(kColorSyncDisplayDeviceClass, uuid)` for
   the exact verified obsolete UUIDs. Refuse active display UUIDs and preserve
   unrelated/physical profiles. File removal alone leaves registrations behind;
   broad cache deletion or direct registry-plist editing was not needed for this repair.
5. Re-inventory files/registrations and validate a fresh session. Do not infer a daemon
   restart from a successful `killall` command: a TERM attempt here left PIDs unchanged.

## Verification and evidence

- Use [Development](../screenquicksplit-development/SKILL.md) for build/install checks.
  Live display changes need authorization. Inspect protocol `ok`, `ready`, mode and
  cleanup state: an early diagnostic harness exited normally despite failed replies.
- Run Prepare → Split → Full → Split → Full → Release → Quit on two fresh helpers.
  Check Mail immediately after changes and during sustained active states; the final
  investigation observed profile writes for 15 seconds before settled samples.
  Require no sustained Mail block, low settled ColorSync CPU, stable profile identities
  and verified cleanup. Check for continuing writes rather than relying on one quiet sample.
- Final 0.5.2 (8) results on 2026-11-30: 136 tests passed; eight switches at selected
  120 Hz across two fresh sessions; no sustained Mail ColorSync wait; settled services
  at 0% CPU; the same two ICC identities; clean release. One optional Slack restoration
  warning occurred in the first run; the second had none. The user confirmed working.
  Initial transition sampling still saw brief ColorSync work; zero notification activity
  is not the acceptance criterion. Helper timing is not measured physical-panel latency.
- Current profile UUIDs in those runs: Presentation
  `<presentation-display-uuid>`, Private
  `<private-display-uuid>`. Treat these as recorded evidence, not portable constants.
- Local repair receipts: `~/Library/Application Support/ScreenQuickSplit/recovery/`
  under `20261130T095625Z` (46 profiles) and `20261130T101204Z` (19 profiles).
  System originals and registry backups reside under
  `/Library/Application Support/ScreenQuickSplit/ColorSync-backup-<timestamp>/`.
- Local-only investigation tools: `build/repair_colorsync_profiles.py`,
  `build/unregister_obsolete_profiles.m`, `build/inspect_colorsync.py`, and
  `build/trace_session_051.py` (used for 0.5.2 despite its filename). Final traces:
  `build/live-052-1796033544246877000/` and `build/live-052-1796033668656257000/`.
  These ignored artifacts may be absent in another checkout; review tools before reuse.
