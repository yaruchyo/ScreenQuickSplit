# Open questions

Follow the user's priorities. [Update, retire or reopen questions](skills/screenquicksplit-experiments/references/methodology.md#open-question-lifecycle) by stable ID. Cite dated experiments from `build/experiments/INDEX.md`.
Without local evidence, use [major decisions](../EXPERIMENTS.md). For OQ-004/005, compare matched [native and Split workloads](../tools/experiments/README.md) before tuning capture.

| ID | Decision to make | What we learned | Experiment IDs |
|---|---|---|---|
| OQ-002 | How should sharing stay isolated during display changes? | [Pausing and reanchoring](../EXPERIMENTS.md#keep-responsiveness-as-a-control) restored Split. Receiver-side privacy remains unverified. | `2026-12-17-zoom-damage-pacing`, `2026-12-18-arrange-private-offset` |
| OQ-003 | Should 1.2 EDR headroom remain fixed across hosts? | [Ramps returned at 1.1](../EXPERIMENTS.md#keep-responsiveness-as-a-control). Panel power and colour effects remain unknown. | `2026-12-18-edr-ramp`, `2026-12-18-edr-energy` |
| OQ-004 | How can we lower CPU/GPU cost without adding lag? | [Metal composition](../EXPERIMENTS.md#avoid-repeating-inconclusive-or-rejected-approaches) and extra GPU copies raised helper CPU. | `2026-12-18-capture-matrix`, `2026-12-18-native-gpu-ab` |
| OQ-005 | Can we prevent redundant Private frames at the source? | [2,406 of 2,489 frames matched](../EXPERIMENTS.md#avoid-repeating-inconclusive-or-rejected-approaches); the rate changed after `replayd` restarted. | `2026-12-18-edr-energy` |
| OQ-006 | Can Private windows return after native Off? | [Release](skills/screenquicksplit-context/references/product.md#session-contract) stopped capture but cleared placement memory. | `2026-12-18-native-gpu-ab` |
| OQ-007 | How should new macOS builds qualify for private display APIs? | [Output binding](skills/screenquicksplit-mail-colorsync/references/investigation-decisions.md#sls-boundary-and-measurement-limits) is build-specific. Replayed display roles alone do not prove ownership. | `2026-12-17-zoom-depth-review`, `2026-11-30-reconnect-role-replay` |

## Retired decisions

**OQ-001 — Apple Mail hangs during virtual-display sessions:** resolved 2026-11-30. [Repair evidence and reopening criteria](skills/screenquicksplit-mail-colorsync/references/investigation-decisions.md#original-mail-repair).
