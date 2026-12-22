# Open questions

Start with the [pipeline and decisions](../EXPERIMENTS.md#december-2122--pipeline-and-decisions). Follow the user's priorities. Look up dated IDs in the shared local `build/experiments/INDEX.md`; keep [IDs stable](skills/screenquicksplit-experiments/references/methodology.md#open-question-lifecycle). Preserve single-cable Thunderbolt, 120 Hz, three desktops On and two native Off.

| ID | Decision to make | Evidence → next discriminating check | Experiment IDs |
|---|---|---|---|
| OQ-004 | Can Split reduce WindowServer cost without adding lag? | Virtual desktops alone were inexpensive. Load sometimes rose after placement, sometimes earlier. Compare fixed geometry with matched windows and physical versus synthetic motion before/after presentation. Align CPU-time deltas with watts and film numbered frames on the Dell. | `2026-12-18-capture-matrix`, `2026-12-18-native-gpu-ab`, `2026-12-22-topology`, `2026-12-22-stages`, `2026-12-22-final-ab` |
| OQ-002 | Can sharing stay isolated through transitions? | Local markers and reanchoring passed; external fallback is unknown. At an isolated receiver inspect resize, Arrange and source loss with distinct markers on every desktop. Stop sharing before normal Off. | `2026-12-17-zoom-damage-pacing`, `2026-12-18-arrange-private-offset`, `2026-12-22-final-ab` |
| OQ-003 | Does 1.2 EDR headroom affect sustained heat? | 1.1 reintroduced stalls. Short trials showed similar backlight readings. Compare sustained whole-machine power, fans and measured luminance at fixed brightness before changing the control. | `2026-12-18-edr-ramp`, `2026-12-18-edr-energy`, `2026-12-21-energy-counters`, `2026-12-22-isolation` |
| OQ-005 | Can redundant frames be prevented at the source? | Cursor exclusion preserved duplicate delivery; region-only suppression was unsafe. Compare source cadence on physical and virtual displays within one `replayd` lifetime. Distinguish Presentation cursor damage from static Private bursts. | `2026-12-18-edr-energy`, `2026-12-19-private-replay`, `2026-12-21-damage`, `2026-12-21-hints` |
| OQ-006 | Can windows return reliably after native Off? | Branch restores unchanged Private windows once; moved test window stayed put. Verify final build across repeated XY cycles, changed ratios, closed/relaunched apps and failed release. | `2026-12-18-native-gpu-ab`, `2026-12-22-final-tests` |
| OQ-007 | How should new macOS builds qualify? | The bridge recognizes framework pairs and export fingerprints. Test rejection of unknown/mixed profiles, then verify ownership, reconnect, handoff and native release on each host. | `2026-12-17-zoom-depth-review`, `2026-11-30-reconnect-role-replay`, `2026-12-22-stages` |
| OQ-008 | Does capture startup order affect recorded motion? | Zoom-first often helped, but initial source ages differed. Match first-frame readiness, workload and warm-up; compare repeated frame IDs separately from OBS render misses. | `2026-12-21-order`, `2026-12-22-isolation` |
| OQ-009 | Is WindowServer memory growth persistent? | RSS rose during native and Split sharing. Separate animation, sharing, recording and topology cycles; measure footprint, pressure and recovery after idle and client exit. | `2026-12-21-zoom-obs-baseline`, `2026-12-21-heat-baseline`, `2026-12-22-isolation` |

## Retired decisions

**OQ-001 — Apple Mail hangs during virtual-display sessions:** resolved 2026-11-30. [Repair evidence and reopening criteria](skills/screenquicksplit-mail-colorsync/references/investigation-decisions.md#original-mail-repair).
