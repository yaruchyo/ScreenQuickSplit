---
name: screenquicksplit-experiments
description: "Plan or evaluate Screen Quick Split experiments, performance benchmarks and regression evidence."
---

# Experiments

Read [prior decisions](references/investigation-decisions.md). Define a baseline, one change
and acceptance criteria using the [methodology](references/methodology.md).
Obtain explicit authorization for live changes. Serialize display trials.

- Store runs in `build/experiments/YYYY-MM-DD-topic/` with [RESULTS.md](references/results-template.md) and `manifest.json`. Preserve failures.
- [Benchmarks](references/performance-benchmarks.md): `python3 -B tools/performance_trace.py --help`.
- [Validate](scripts/validate_experiment.py): `python3 -B .agents/skills/screenquicksplit-experiments/scripts/validate_experiment.py <folder>`.

[Update the local overview and index](references/methodology.md#maintain-the-local-overview-and-catalogue).
Keep raw evidence ignored and reusable decisions in Git.
