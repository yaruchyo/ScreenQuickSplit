# Screen Quick Split — major experiment decisions

[Open questions](.agents/open-questions.md) · [Experiment skill](.agents/skills/screenquicksplit-experiments/SKILL.md) · [Reusable tools](tools/experiments/README.md)

Use the IDs below to find local `build/experiments/<id>/RESULTS.md` when available.
Record significant decisions and exhausted investigations here after approval. Leave individual runs in the local evidence folder.

## December 21–22 — pipeline and decisions

M4 Max, macOS 27.3 (26C62), U3425WE at 3440×1440/120 Hz over one Thunderbolt cable. **On:** MacBook + Presentation + Private; the Dell is output-only. **Off:** MacBook + native Dell, no retained capture. The branch prepares Split directly, moves windows, verifies attachment and publishes fresh ScreenCaptureKit frames via VideoToolbox → CALayer (IOSurface fallback). Off releases both desktops and restarts the helper.

| Evidence ID | Decision and reason to revisit |
|---|---|
| `2026-12-21-scheduling`, `2026-12-22-final-ab` | **Branch reference, [OQ-004](.agents/open-questions.md).** Direct activation averaged 5.05→2.57 s in the isolated series; 4.83→3.03 s for the combined build. Helper CPU fell from 7.68% to 5.43% of one core. System power was similar (34.52→34.17 W); only two runs per arm. App readiness and OBS motion do not measure panel latency. |
| `2026-12-21-render-ab`, `2026-12-21-queue-compare`, `2026-12-21-schedule-compare` | **Prefer depth 3 for comparison.** VideoToolbox shortened callback work (~0.43→0.24 ms), with variable recording quality. Explicit sRGB cost GPU power; the video layer, deeper queues and worker scheduling did not consistently improve motion. Revisit only with evidence of buffer pressure or missed deadlines. |
| `2026-12-19-private-replay`, `2026-12-21-damage`, `2026-12-21-hints` | **Reject tested filters, [OQ-005](.agents/open-questions.md).** In settled pointer trials 1,818/1,818 cursor-excluded frames matched, versus 4/1,889 included. One earlier region match missed a full-image difference. Pixel comparisons, dirty hints, synchronous blits and cropped tiles did not justify their cost. Seek source-side evidence before retrying. |
| `2026-12-22-isolation`, `2026-12-22-topology`, `2026-12-22-stages` | **Separate display state from capture.** Two uncaptured virtual displays alone used ~10–12% WindowServer CPU during synthetic motion. In two signed trials CPU rose ~13→48% after placement; other layouts started high. Presentation enable coincided with rising GPU power. No single cause established. Carrier tweaks and UI polling did not reliably help. |
| `2026-12-22-alwayshd`, `2026-12-22-final-tests` | **Retain defaults.** Neither the requested AlwaysHD change nor throttling Private to 10 Hz established an energy win. Verify actual setting, first motion and output fidelity before reconsidering. An unchanged Private test window returned after Off; a manually moved one stayed on the laptop. The subsequent vertical-drift fix has unit coverage; repeat live before closing [OQ-006](.agents/open-questions.md). |
| `2026-12-21-order`, `2026-12-21-heat-baseline`, `2026-12-22-isolation` | **Inconclusive.** Zoom sharing before OBS source launch often reduced repeated marker positions; recording always started last. Pin source readiness and warm-up. Short processor samples and stable backlight readings do not settle sustained heat, physical smoothness or receiver privacy. |

The shared local `build/experiments/INDEX.md` maps IDs to reports, manifests and raw evidence. Use the [acceptance criteria](.agents/skills/screenquicksplit-experiments/references/methodology.md#during-the-investigation) before promoting exploratory results.

## Keep responsiveness as a control

| Experiment ID | Decision and reason |
|---|---|
| `2026-11-30-production-evaluation` | **Retain** stable virtual identities and default colour spaces. The combined [Mail repair](.agents/skills/screenquicksplit-mail-colorsync/references/investigation-decisions.md#original-mail-repair) resolved the reported hang; do not routinely remove profiles. |
| `2026-12-17-zoom-damage-pacing` | **Retain with safeguards.** Geometry-guarded Split capture reduced slow AX queries from 101/1,298 to 37/1,335 in matched Zoom trials. This does not prove receiver privacy. |
| `2026-12-18-edr-ramp` | **Retain** 1.2 headroom on both Split layers with SDR capture. Five signed Zoom + OBS trials had no brightness bursts or OBS rendering misses. Validate [colour](.agents/skills/screenquicksplit-mail-colorsync/references/investigation-decisions.md#colour-comparison-and-retained-decision) and energy separately on new hosts. |
| `2026-12-18-arrange-private-offset` | **Retain** pause, reanchor and fresh publication. AppKit can move the carrier over a source during Arrange. Verify privacy from the receiver separately. |
| `2026-12-18-native-gpu-ab` | **Retain** native release on Off: no capture and near-idle helper CPU. Private windows move to the laptop. **Reject** extra per-feed GPU copies: higher CPU and worse recorded motion. |

## Avoid repeating inconclusive or rejected approaches

| Experiment ID | Finding and reason to revisit |
|---|---|
| `2026-12-18-capture-matrix` | **Reject** the single Metal drawable prototype: helper CPU rose from about 10% to 25% of one core. Stalls persisted with local streams stopped. Revisit with new evidence that presentation limits delivery. |
| `2026-12-18-obs-syphon`, `2026-12-18-obs-activity` | **Reject** paced Syphon for this workload: it shifted CPU to the helper and reduced distinct motion. Source reuse and App Nap prevention did not reliably fix lag. Compare total cost and motion. |
| `2026-12-18-trace-first-motion`, `2026-12-18-dock-observer-control` | **Validate content** after display recreation: OBS reported frames for a static recording. First-motion asymmetry persisted without AX polling. Neither recordings nor proxy requests prove physical latency or sent frames. |
| `2026-12-18-edr-energy` | **Inconclusive** energy gain. 2,406/2,489 static Private comparisons matched, but duplicates nearly vanished after `replayd` restarted. Compare within one service lifetime. Pixel comparison cost more with both panes moving; 1.1 headroom brought stalls back. |
| `2026-12-19-frame-metadata` | **Reject** the metadata lookup change for energy savings: projected savings were only 0.027% of one core in a synthetic benchmark. Revisit if real frame profiles disagree. |
| `2026-12-19-conferencing-load` | **Inconclusive** native parity: open processes alone do not establish sharing or recording. Compare matched native and Split sessions with verified media. |

December performance evidence is specific to the M4 Max, macOS 27.2.1 (26B131) and Dell U3425WE at 120 Hz. Use the [benchmark guidance](.agents/skills/screenquicksplit-experiments/references/performance-benchmarks.md) for new comparisons.
