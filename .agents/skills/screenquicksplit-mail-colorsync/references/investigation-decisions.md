# Mail and colour investigation decisions

Recorded 2026-11-30 for the direct-Thunderbolt Dell U3425WE configuration and macOS
build `26B131`. These findings preserve why the current choices were made. Recheck
current source, OS compatibility and evidence before applying them elsewhere.

## Original Mail repair

OQ-001 was resolved on 2026-11-30 after user-confirmed operation of 0.5.2 (8).
Stable identities and targeted historical repair remain the accepted approach for
the tested environment. Its Open Questions entry was retired after preserving the
decision and evidence here. Reopen the investigation if sustained Mail blocking,
profile accumulation or persistent ColorSync activity recurs.

Mail's main thread blocked in an AppKit colour-repository notification handler,
waiting synchronously on `ColorSyncXPCProfileCacheQuery`. This was an observed hang,
not a confirmed crash. AX errors `-25204` included reads taking about 150/300/450 ms;
timeouts in an unresponsive application did not establish that its windows closed.

The previous virtual-display product/serial randomization avoided remembered
WindowServer arrangements by making each helper launch look like new monitors.
Persistent profiles and registrations accumulated. Stable identities plus explicit
topology handling corrected that lifecycle model.

Repair progression:
1. Stable IDs and moving the first 46 obsolete ICC files were insufficient.
   Device registrations remained in `/Library/Caches/ColorSync/com.apple.colorsync.devices`.
2. Exact device unregistration and explicit colour metadata improved behavior, but
   intermittent waits/activity remained.
3. Another 19 obsolete identities used the original `DellQuickSplit` name. Targeted
   cleanup of those too was followed by successful sustained active-state checks.

The 65-profile/registration repair preserved all four physical Dell profiles and
the existing `DisplayIsTV=true` override. Heavy physical-profile rewriting was a
diagnostic signal, not proof that those profiles were corrupt. The combined repair
worked; the queue, chromaticities and individual cleanup stages were not isolated
as necessary/sufficient causes. No Apple-confirmed universal Mail cure was established.

## Colour comparison and retained decision

Keep default capture/carrier colour spaces. The Split-only layer headroom request addresses host display transitions; the SDR patch measurements below do not establish final physical panel colour with that request. The November 30 matrix compared an
installed 0.5.2 control with an isolated instrumented copy of source revision
`20ce99686ad981ee50847c15dee83452071a4c0c`. One signed helper selected all colour variants;
no geometry fix, profile setter, cache repair or output-provider replacement was
applied to that comparison. The initial failed production preparation was retained
separately; an unchanged fresh control retry passed.

| Configuration | Numeric sample events | Role/cell coverage | Maximum reference RGB8 difference |
|---|---:|---:|---:|
| Default pilot | 16 | 48/48 | 0 |
| Default repeat | 12 | 48/48 | 0 |
| Explicit `SCStreamConfiguration.colorSpaceName = CGColorSpace.sRGB` | 21 | 48/48 | 1 |
| Explicit capture sRGB plus `NSWindow.colorSpace = .sRGB` | 18 | 48/48 | 1 |

The 67 events contained 1,608 known-cell observations, each a 5×5 synthetic patch.
Both explicit variants changed the same five cells: gray-32 cells in both roles
became `[31,31,31]`, and Presentation amber changed `[223,139,37]` to `[223,139,36]`.
Other cells were unchanged. This is consistent with conversion/quantization, not
a demonstrated improvement. Capture-only and capture-plus-carrier had identical
medians and ranges. Their downstream physical output was not measured.

Nontrivial tagged P3 patches converted as expected: `[96,144,192]` became
`[80,146,196]`. Of the 48 role/cell references, 42 had independent offscreen-render
or sRGB-identity references; six used the fixture's public CGColor predictions.
Floating, nonactivating fixture panels were sampled only after PID/bundle, window,
geometry and visibility checks. No desktop image files were stored. The fixture's
2 Hz gutter pulse supplied fresh frames; it adds observational load.

### ICC interpretation

- All 25 observed feeds had matching CVPixelBuffer and IOSurface ICCs. Default
  profiles had no colour-space name but were valid, characterized buffers.
- Presentation/Private profiles were 3412/3400 bytes and differed only in `mmod`
  and `dscm` payloads. Their colour-transform/calibration tags matched.
- Their 1024-entry RGB TRCs approximated piecewise sRGB: maximum linear error
  about `9.53e-6`, versus `0.00853` for gamma 2.2. Descriptor xy primaries alone
  would not prove this; it was measured from the generated profiles.
- All tested colours rounded identically under the actual virtual profile and
  canonical sRGB; maximum unrounded difference was about 0.0722 RGB8 codes.
  This is evidence for the tested SDR path, not arbitrary-colour equivalence or
  preservation of out-of-sRGB-gamut content after clipping.
- Physical Dell API profile observations were 524 bytes, not the virtual profiles.
  Thirteen observations retained identical tag payloads despite header/hash changes.
  The inspected on-disk Dell rewrite changed only its creation timestamp.

### SLS boundary and measurement limits

`SLSSetPresentationDisplayApp` selects the helper's WindowServer owner name on the
physical Dell after independent-output configuration. It does not select a virtual
source by UUID. The bridge constrains the source with process/window inventory;
it has no exact selected-source-name or selector-clear-effect readback.

The carrier reported the laptop profile when published and temporarily the source
profile after attachment. This does not reveal SLS's intermediate/destination
conversion. Test physical colours against a native colour-managed baseline with
fixed monitor profile, brightness, mode and adaptive settings; measure gray response,
white point and discriminating colours on the panel. Capture screenshots and
correct IOSurface tags cannot establish physical accuracy.

Experimental synchronous MainActor profile probes cost roughly 35–64 ms on first
observation; subsequent pilot probes took about 2–3 ms. No call timeout was enforced.
Off-main CV/IOSurface inspection ranged about 1.6–211 ms and retained buffers while
queued. Bounded queues limit accumulation, not individual blocking or capture-pool
pressure. Small sequential helper-timing differences are not performance wins.

## API roles and alternative decisions

Use public readback first; keep diagnostic work outside production hot paths.

| API or approach | Established role / disposition | Evidence needed to revisit |
|---|---|---|
| Stable monitor IDs | Retained; avoid per-launch identity churn. A randomly allocated ID persisted once is different from rerandomizing each launch. | A new device/role model requiring distinct persistent identities. |
| Explicit descriptor chromaticities and serial queue | Retained combined hardening. Other implementations use main/global queues; no public private-descriptor queue contract proves a unique remedy. | A controlled reproduction isolating metadata or callback scheduling. |
| Explicit capture/carrier sRGB | Tested; default retained for the measured path. | Demonstrated encoding/output mismatch with controlled pixel and panel measurements. |
| `CGDisplayCopyColorSpace`, `CGDisplayCreateUUIDFromDisplayID`, `ColorSyncProfileCreateWithDisplayID` | Public diagnostic identity/profile readback; the experiment used these. | Use for a specific diagnosis, with latency and ownership accounted for. |
| `ColorSyncDeviceCopyDeviceInfo` | Public device/profile association lookup; researched, not evidence of live attachment ownership. | Verify current user/host scope and actual returned associations. |
| `CVImageBufferGetColorSpace`, `CVBufferCopyAttachments`, `IOSurfaceCopyValue` | Measured buffer/surface metadata separately; an ICC can characterize colour without separate primaries/transfer keys. | Compare the actual objects, not assumptions about automatic attachment propagation. |
| Moving ICC files alone | Insufficient in the original repair; registrations persisted. | Inventory both profiles and registrations. |
| `ColorSyncUnregisterDevice` | Public exact-device unregistration used for verified obsolete UUIDs; not a routine release operation or promise of file deletion. | Confirm obsolete ownership and follow the repair procedure below. |
| `SLSSetDisplayColorSpace`, profile/gamma setters | Researched; no setter trial in the colour matrix. Assignment cannot prevent new identities from accumulating registrations. | Verified host ABI and a measured problem on an owned display; test conversion/persistence before adoption. |
| `SLWindowMirroringManager.mirror:withIncludedWindows:to:` | Earlier live trials returned true but failed session creation for missing `com.apple.selectivesharing.session_system`; Dell remained non-independent. | A demonstrated authorized path, verified ABI, meaningful readback and inverse. Repeating the same denied call is not new evidence. |
| `SLSBindSurface`, window-layer-context APIs, HMD drawable families | Export/header research did not establish an ordinary-Dell carrierless replacement; surface/window bindings are not proof of physical-output selection. | Real compatible callsites/signatures and output/cleanup behavior, not symbol names or stubs. |
| `SLSSetPresentationDisplay` / similarly named getters | Current setter is enable/disable, not a verified window-ID selector. Build-specific research found `SLSDisplayIsPresentationDisplay` aliases capability; production uses distinct `SLSIsPresentationDisplay`. | Recheck exact host implementation before substituting names. |
| `CGDisplayCapture` | Public exclusive-output capability exists, but compatibility with this AppKit/Core Animation route is unproven; Apple documents window-drawing limitations. | End-to-end prototype meeting the product contract, including two independent sharing sources. |
| Plain mirroring, tiling, remote/guest virtual displays | Do not by themselves establish local two-source composition with independent Presentation sharing and no extra usable desktop. | Prove all product requirements, not just visible output. |

The reviewed SkyLight export stub was macOS 15.5, while local investigations used
build `26B131`. `.tbd` exports do not specify signatures, authorization, semantics
or compatibility. No-op framework stubs and contradictory reverse-engineered
headers are not usable ABI evidence. Preserve production guards.

## Placement and recovery are separate diagnoses

The first control preparation requested Chrome `[1961,30,1499,1195]` inside
`[0,0,3440,1440]`, overflowing by 20. Later `[1941,30,1499,1195]` fit but differed
from the target. The application's own retry mover clamps position; the shift
does not prove a Chrome/macOS defect. 0.5.3 clamps only required initial Dell
targets, preserving size, saved intent, optional laptop placement and verification.
This did not establish a geometry cause for the original Mail hang.

Fault injection exposed continuation/retry/handoff gaps. An adapter-only candidate
missed backend physical restoration and retry routing; follow-up extracted-source
tests caught them. Do not treat the experimental 17/19 or 11/12 case scores as final
production coverage or proof of native callback timing.

The implemented 0.5.3 design uses:
- [OutputAttachmentSession](../../../../Sources/SessionRenderer/OutputAttachmentSession.swift)
  for the shared effect-injected lifecycle and preflight/current destination validity.
- [OutputAttachmentState](../../../../Sources/SessionCore/OutputAttachmentState.swift)
  for cleanup obligations/context, and [OutputReleasePolicy](../../../../Sources/SessionCore/OutputReleasePolicy.swift)
  for backend routing and restoration permission.
- [RetainedSessionBackend](../../../../Sources/SessionRenderer/RetainedSessionBackend.swift)
  for qualified-removal forwarding and post-inverse physical evidence retained
  across teardown/retries. [PhysicalConfiguration](../../../../Sources/SessionRenderer/Displays.swift)
  compares relative physical layout to allow virtual-main-origin translation.

Temporary desktop-enumeration lag during the role inverse is not a proven mirror
handoff. Native mirror evidence is distinct. Selector submission still cannot
prove its effect or distinguish every opaque foreign owner. Use the
[architecture skill](../../screenquicksplit-architecture/SKILL.md) and current source
for changes; these recovery corrections are not additional proven ColorSync cures.

## Targeted legacy-profile repair

1. Release/quit normally and establish that no owned displays or cleanup remain.
   Preserve the two current stable identities even when offline.
2. Prove ownership from role/name plus embedded ICC `mmod` vendor/product/serial.
   Historical prefixes: `DellQuickSplit`, `ScreenQuickSplit`, `Screen Quick Split`,
   with Presentation/Private suffixes. Name alone is insufficient. Old formulas:
   `product = roleWidth + offset`, `serial = roleIndex + 1 + offset`, using widths
   `2560`/`880` and indices `0`/`1`. Observed random offsets were
   `1_000_000...4_000_000_000`; older verified experiments used `0`, `100_000`,
   `200_000`, `220_000`. Revalidate provenance on any other machine.
3. Back up exact candidate files, create and verify SHA-256 manifests, and back up
   the device registry. Move only verified obsolete profiles out of the active
   directory. Administrator authorization is required for system-owned changes.
4. Use `ColorSyncUnregisterDevice(kColorSyncDisplayDeviceClass, uuid)` for exact
   verified obsolete UUIDs. Reject active UUIDs and current stable identities;
   preserve physical/unrelated profiles. Neither file movement nor unregistration
   alone promises to perform the other's operation.
5. Re-inventory files/registrations and validate a fresh session. Broad cache deletion
   and direct registry-plist editing were unnecessary. A successful `killall` command
   does not prove daemon restart: a TERM attempt here left PIDs unchanged.

Historical scripts depend on operator-verified manifests. In particular, the old
unregister helper rejects online UUIDs but does not independently revalidate hashes
or protect current stable UUIDs while offline. Review/harden those checks before
reuse; these ignored tools are not a production repair service.

## Validation records

Keep these phases distinct; all are machine/build-specific November 30 records.

| Phase | Result | Limits |
|---|---|---|
| Original 0.5.2 (8) repair | 136 tests; two fresh sessions, eight Full/Split switches at selected 120 Hz; stable two virtual ICC identities, clean release, settled ColorSync 0%; user confirmed operation. One optional Slack restoration warning in the first run. | Combined intervention, not isolated causality. |
| Subsequent 0.5.2-based comparison | Five successful sessions, 18 switches, 23 active states, 20 total ICC files; first-attempt cleanup. Offline reanalysis: 0/8,324 settled/later Mail main-thread samples in queried wait; all 168 last-two ColorSync CPU values were 0.0%. | Includes instrumented variants and one separate failed control preparation. Immediate sRGB waits of 4.97%/3.85% settled; sampling does not prove every UI action responsive. |
| Final installed 0.5.3 (9) | 158 tests, lint/architecture/signing checks; Prepare plus four Full/Split switches, Release/Quit: 14 successful replies, five active states, selected 120 Hz, first-attempt cleanup, 20 profiles before/after; no settled sampled wait/hot process recorded. | Immediate prepare wait share 3.89%; full profile hash changed. Do not transfer the earlier structural hash diagnosis without comparing this run's bytes. Live reconnect/sleep/handoff and physical colour acceptance remain separate. |

The sample parser originally missed `Main Thread DispatchQueue_<multiple>`. A
fixture-backed correction classified the preserved pilot sample as 0/177 waits;
435 original run artifacts were hash-verified unchanged. Unknown parses must not
be counted as healthy. The final production run uses the corrected parser.

## Evidence locations

Tracked source/tests and this reference preserve the decisions. The following are
local paths, not guaranteed dependencies: `build/` artifacts are ignored and can be
absent in a fresh checkout. Review tools before executing them. Reproduce missing
evidence rather than claiming an absent file was inspected.

- Original traces: `build/live-052-1796033544246877000/` and
  `build/live-052-1796033668656257000/`.
- Repair receipts: `~/Library/Application Support/ScreenQuickSplit/recovery/`
  `20261130T095625Z` (46 profiles) and `20261130T101204Z` (19 profiles).
  System backups: `/Library/Application Support/ScreenQuickSplit/ColorSync-backup-<timestamp>/`.
- Recorded virtual UUIDs: Presentation `<presentation-display-uuid>`, Private
  `<private-display-uuid>`. Discover current UUIDs; these are not portable constants.
- Historical tools: `build/repair_colorsync_profiles.py`, `build/unregister_obsolete_profiles.m`,
  `build/inspect_colorsync.py`, `build/trace_session_051.py` (also used for 0.5.2).
- Comparison root: `build/experiments/2026-11-30-production-evaluation/telemetry/legacy/`:
  `RESULTS.md`, `EVIDENCE.json`, `coordinator/{concise-results,color-comparison,metadata-comparison}.json`,
  `fixture/verification/virtual-icc-reference.json`, `color/INDEPENDENT-REVIEW.md`,
  `runner/reanalysis-five-runs.md`, `ownership/independent-review.md` and test traces.
- Comparison helper SHA-256: `1d1b3d8c1279103dbca2acddb30a4d53b93f99b1abec46f11b96bbacee885cc4`.
  Source hashes were frozen after build; that is provenance, not independent
  reproducible-build/source-to-binary proof.
- Direct-window trials: `native-attachment-denial.log` and `native-attachment-results.json`
  in `build/experiments/2026-11-29-legacy-attachment/telemetry/legacy/`.
  See also `build/experiments/2026-11-29-session-audit/`.
- Production receipt: `build/production-053-verification.json`; final trace:
  `runner/production-053-final/` under the comparison root.

## Primary references and corroboration

- [Apple colour-management guidance](https://developer.apple.com/library/archive/technotes/tn2313/_index.html):
  device characterization and source-buffer/context colour spaces are separate responsibilities.
- [ScreenCaptureKit capture colour space](https://developer.apple.com/documentation/screencapturekit/scstreamconfiguration/colorspacename):
  unset capture space follows the display; an explicit request is not just retagging pixels.
- [Apple ScreenCaptureKit sample](https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-in-macos):
  IOSurface-backed layer presentation is a documented technique; the private SLS destination is separate.
- [Apple exclusive-display guidance](https://developer.apple.com/library/archive/documentation/GraphicsImaging/Conceptual/QuartzDisplayServicesConceptual/Articles/DisplayCapture.html):
  public exclusive capture exists, with warnings about drawing windows on captured displays.
- [ICC sRGB definition](https://registry.color.org/rgb-registry/srgb): reference primaries,
  white point and transfer characteristics; xy coordinates alone are incomplete characterization.
- [Pinned macOS 15.5 SkyLight exports](https://github.com/alexey-lysiuk/macos-sdk/blob/896cd40df984b847d486723edce50e247385617e/MacOSX15.5.sdk/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight.tbd)
  and [public ColorSync device header](https://github.com/alexey-lysiuk/macos-sdk/blob/896cd40df984b847d486723edce50e247385617e/MacOSX15.5.sdk/System/Library/Frameworks/ColorSync.framework/Versions/A/Headers/ColorSyncDevice.h):
  distinguish symbol inventory from declared public device-registration contracts.
- [SimpleDisplay persistent-identity correction](https://github.com/SamuelRioTz/SimpleDisplay/commit/87e2406cecb451314672754cce65c6b3c683d21d):
  independent developer report of random-identity profile churn; not reproduced here and not SLS-path proof.
- [BetterDisplay counterexample](https://github.com/waydabber/BetterDisplay/issues/5339):
  similar symptoms persisted after fresh identities/profile removal in a reporter's setup.
  Do not diagnose all ColorSync stalls as the same accumulated-profile problem.
