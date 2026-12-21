# Screen Quick Split — major experiment decisions

[Open questions](.agents/open-questions.md) · [Experiment skill](.agents/skills/screenquicksplit-experiments/SKILL.md) · [Reusable tools](tools/experiments/README.md)

Use the IDs below to find local `build/experiments/<id>/RESULTS.md` when available.
Record significant decisions and exhausted investigations here after approval. Leave individual runs in the local evidence folder.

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
