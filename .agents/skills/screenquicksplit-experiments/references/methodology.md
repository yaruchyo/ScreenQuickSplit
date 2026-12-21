# Experiment method and evidence format

Use the parts relevant to the user's goal. For open-ended work, start with
[open questions](../../../open-questions.md) and [major findings](../../../../EXPERIMENTS.md).
Look up unresolved assumptions in source, Apple documentation and working implementations.
Identify what new evidence would justify revisiting a rejected approach.

## Before running

- Define the user-visible goal and how to verify it. For each trial, choose a
  baseline, one change, a primary metric, a minimum improvement and vetoes.
  Use a hardware-free test first when possible.
- Check the revision, worktree and earlier decisions. Identify
  each running binary (including the helper) by hash. Save a scoped diff for
  dirty sources. For settings-only comparisons use the same signed binary.
- Record starting state and rollback steps. Obtain authorization for live effects.
  Use synthetic content, isolated recording scenes and a test meeting. Never
  interrupt an existing share or recording. Serialize trials sharing WindowServer,
  displays or capture clients. Stop sharing and recording before topology changes;
  see the [privacy protocol](performance-benchmarks.md#privacy).

## During the investigation

Use the [shared runner](../../../../tools/experiments/README.md) where practical.
Measure the reference, implement one change, verify the installed build, repeat the
same versioned workload, then compare. Adapt the scenario when the question differs.
Check legacy paths, assumptions and live effects before reusing scripts. Keep logs, traces, search data, build artifacts and approved recordings
in their existing output locations. For new runs use an ignored, private
`build/experiments/YYYY-MM-DD-topic/` directory. Create only what is needed.
Use distinct run IDs, preserve failures and never overwrite earlier evidence.
Keep enough raw data to reconstruct run order, settings, units and exclusions.
Do not create intermediate reports, copy artifacts for reporting or update project
knowledge. A trial result guides the next step, not a documentation milestone.

Compare per-run ranges and failures. A `keep` decision needs at least two valid
runs per variant for `functional` experiments or five per variant for `performance`,
with all guardrails passing. Reject a hard failure or reproduced regression.
Missing controls, noisy differences and insufficient observations are inconclusive.
Never count an interrupted share, crash or missing marker as a smooth run. Restore
the reference after failed or inconclusive trials. Continue with the next supported
hypothesis or another independent check if blocked. Verify cleanup, installation
and display state; disclose unresolved effects promptly.

`build/` is local to the worktree and not a backup. Before cleanup or worktree
removal, preserve approved evidence in an access-controlled archive, verify
checksums and retain its locator and retention policy. Do not upload recordings
or force-add artifacts. Obtain permission before removal.

## Approved reporting

Only after the overall goal is verified, ask once in chat whether to save the
findings. Wait for explicit approval. Apply only the approved items below:

- **Experiment report:** use the [template](results-template.md) for `RESULTS.md`
  and prepare `manifest.json` alongside it. Include successful, rejected and
  inconclusive comparisons as relevant. Keep one investigation folder across ideas;
  compare each named candidate separately to the common baseline. Copy each
  receipt's `arm` into the run entry. For `keep`, set `selected_candidate` to
  the winning arm; only that arm counts toward its minimum. List
  attempts in order with distinct, nonempty, relative evidence files. Preserve
  originals and identify the source of any copies. Invalid attempts need reasons;
  a valid measurement of a regression remains valid. Run the
  [validator](../scripts/validate_experiment.py) with `python3 -B` and the folder
  path. It checks structure and evidence paths, not measurement quality.
- **Overview or index:** link approved reports once by topic in the local
  `build/experiments/INDEX.md`. Keep `README.md` focused on verified changes,
  limitations and next steps. Check relative links.
- **Project knowledge:** summarize only major adopted, rejected or exhausted
  investigations in [EXPERIMENTS.md](../../../../EXPERIMENTS.md). Include the dated ID,
  outcome, reason to revisit and a relevant skill or question. Use
  [open questions](../../../open-questions.md) for unresolved decisions, not a
  test backlog. Cite stable question and experiment IDs; keep identifying data
  and raw evidence out of Git.

### Open question lifecycle

With approval, update the [question list](../../../open-questions.md). Keep each
ID for the same question permanently. Completing a trial alone does not resolve it.

- **Still open:** Update the row with the finding, dated experiment ID and next
  hypothesis. Preserve earlier evidence. A rejected approach or inconclusive
  result leaves the question open unless it settles the underlying decision.
- **Resolved:** Record the ID, date, decision, rationale, evidence and reopening
  criteria in [EXPERIMENTS.md](../../../../EXPERIMENTS.md). Move the row to
  **Retired decisions** as a short link to that record, even if the decision is
  to keep the current implementation.
- **Reopened:** If new evidence contradicts the decision, move the same ID back
  to the active table. Link the prior decision and cite what changed.

### Example manifest for an approved report

```json
{
  "version": 1,
  "kind": "performance",
  "revision": "abc1234 + candidates/change.diff",
  "environment": "Mac16,6; macOS 26B131; Dell 3440x1440 120 Hz; split 2560+880",
  "decision": "inconclusive",
  "runs": [
    {"id": "a1", "variant": "baseline", "build": "helper sha256:41d5a32e", "status": "valid", "evidence": "telemetry/a1.json"},
    {"id": "b1", "variant": "candidate", "build": "helper sha256:c2fa037b", "status": "invalid", "reason": "Recording did not contain the moving marker", "evidence": "telemetry/b1.log"}
  ]
}
```
