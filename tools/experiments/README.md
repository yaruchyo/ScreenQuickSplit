# Experiment tools

Use the tools that fit the user's question. See [open questions](../../.agents/open-questions.md), [prior decisions](../../EXPERIMENTS.md) and the [benchmark controls](../../.agents/skills/screenquicksplit-experiments/references/performance-benchmarks.md). The CLI uses native macOS automation; a desktop-control plugin is optional.

## Baseline and candidates

From the repository root:

```sh
bench() { uv run python -B -m tools.experiments.run "$@"; }
bench doctor
bench benchmark --experiment gpu-load --question OQ-004 --variant baseline --build native --duration 180 --system-load
```

`doctor` checks visible displays and processes. `passive` (default) samples the current workload. Use `--build` for a verified binary hash or native control label. Before changing code, record native and accepted Split references separately. For a candidate, use the same workload, collection and benchmark version. Build, test and install through [Development](../../.agents/skills/screenquicksplit-development/SKILL.md). For unresolved assumptions, check source, archived findings and primary references before changing another variable.

## Zoom and OBS

Only with explicit authorization, in an isolated synthetic Zoom meeting, with no confidential content on **any** display. Have Zoom in a meeting without sharing, OBS 32 open and idle with a 1080p60 hybrid MOV profile, and Screen Quick Split open. Use English UI, Accessibility, screen permissions, Apple Command Line Tools, a bottom magnifying Dock and the supported 120 Hz Dell layout. Stop other applications' sharing first.

```sh
bench benchmark --experiment dock-motion --question OQ-004 --variant baseline --build HELPER_HASH \
  --scenario zoom-obs --live --auto-setup --layout both --duration 60 --system-load
```

- [Display control](desktop.py): `both` measures idle, Zoom sharing, then Zoom + OBS on native first and Split second. Duration is per stage. It restores the starting layout but can relocate windows. `native` alone requires an already released Dell.
- [OBS](obs.py) restarts idle OBS with a temporary muted source for Presentation or a centered 2560×1440 crop of the Dell. [Zoom](zoom.py) starts whole-display sharing. The supported picker order is Presentation first or native Dell second. The border can only be verified **after** sharing starts; verify the remote view independently.
- [Live trial](live.py) coordinates [markers, mouse sweeps and video checks](workload.swift). Four sweeps include a 15 s pause. On exit, verify recording stopped, the original collection and display mode returned, and sharing stopped. After a crash, check these manually before resuming. The original MOV stays in OBS's recording directory.
- For manually prepared sessions, replace `--auto-setup --layout …` with `--collection 'SQS Test'`. Prepare the matching isolated scene, start Zoom sharing yourself and leave OBS idle. The runner controls recording only; **you must stop sharing** before changing displays.

## Evidence and decisions

`build/experiments/YYYY-MM-DD-topic/` holds `workload.json`, `telemetry/<attempt>/` and optional `recordings/<attempt>/`. Reuse the dated topic with different `--candidate` names. `--runs 3 --resume` extends an arm through attempt 3; existing attempts, including failures, are never overwritten. Increase the count for replacements.

`bench compare build/experiments/YYYY-MM-DD-topic` prints run ranges, sample coverage and media checks. Compare CPU (% of one core), RSS (MiB), load averages, device GPU utilization, thermal warnings and motion. `--system-load` estimates whole-machine watts on noncharging AC (allow ≥180 s); `--power` uses preauthorized powermetrics. Missing readings are unknown. `dock` measures near-still video transitions out of 225 per sweep, not panel latency. Check initial/post-pause versus repeats and verify the recording contains moving markers.

Keep raw attempts throughout the investigation. After the overall outcome and approval, follow [reporting](../../.agents/skills/screenquicksplit-experiments/references/methodology.md#approved-reporting). Use `telemetry/<attempt>/run.json` as evidence. `bench validate build/experiments/YYYY-MM-DD-topic` checks the approved report and manifest.
