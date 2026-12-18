# Experiment method and evidence format

## Before running

- State one falsifiable question. Identify a baseline, one change, the primary
  metric, the improvement required and what would veto adoption. A control should
  be able to disprove the hypothesis. Use a hardware-free test first when possible.
- Check `git status --short`, revision, worktree and earlier decisions. Identify
  each binary actually running (including the helper) by hash. Save a scoped diff
  for dirty sources. For settings-only comparisons use the same signed binary.
- Record the starting state and rollback steps. Obtain authorization for live
  effects. Use synthetic content, isolated recording scenes and a test meeting.
  Never interrupt an existing share or recording. Serialize tests that share
  WindowServer, displays or capture clients. Stop sharing and recording before
  topology changes; see the [privacy protocol](performance-benchmarks.md#privacy).

## Layout for new experiments

Use `build/experiments/YYYY-MM-DD-topic/` in the current worktree. Use lowercase
hyphenated words and append e.g. `-2` on collision. Create the leaf exclusively;
never reuse or clear an earlier folder. For example, from the repository root:

```sh
umask 077
skill=.agents/skills/screenquicksplit-experiments
exp=build/experiments/2026-12-18-example
mkdir -p build/experiments
mkdir "$exp" && cp "$skill/references/results-template.md" "$exp/RESULTS.md"
```

```text
build/experiments/2026-12-18-example/
├── RESULTS.md
├── manifest.json
├── baseline/
├── candidates/
├── telemetry/
├── recordings/
└── scripts/
```

Use `baseline/` and `candidates/` for exact configurations, `scripts/` for the
harness and analysis, `telemetry/` for logs and receipts, and `recordings/` for
approved media. Create these as needed. Put the run ID in every evidence path.
Store numeric summaries in JSON, events in timestamped JSONL, tables in CSV with
units. Keep raw data immutable. For the passive tracer, retain its original output
and copy the relevant summary or trace into the run folder; record the source.

Write `manifest.json` alongside `RESULTS.md`. Example of an **inconclusive**
comparison (illustrative values, supply real identities and evidence):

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

List attempts in execution order. Use one candidate per comparison. A run ID is
unique. Each `evidence` names a distinct, nonempty, local file relative to this
folder; it can be a receipt indexing additional artifacts. Use a descriptive
`build` for a native or hardware-free control. Invalid attempts need a reason
and evidence too. A valid run that demonstrates a regression is **valid**.

## Decide and preserve

- Compare per-run results, include ranges and failures. A `keep` decision needs
  at least two valid runs per variant for `functional` experiments, five per
  variant for `performance`. Keep only improvements passing all guardrails. Reject a reproduced regression or a hard
  failure immediately. Mark missing controls, noisy differences or insufficient
  observations inconclusive. Repeat with a new run ID. For a single diagnostic
  observation without a comparison, use `inconclusive` for adoption and explain
  the observation. Never count a crash, interrupted share or missing marker as
  a smooth run. Restore the reference if the candidate fails or is inconclusive.
- Fill all five report sections. The [validator](../scripts/validate_experiment.py)
  checks structure and evidence, **not** measurement quality, authorization or
  statistical significance. Verify cleanup, installation and actual display state
  separately. Record any unresolved effects before handing back control.
- `build/` is ignored, local to each worktree and not a backup. Before cleanup or
  worktree removal, preserve approved evidence in an access-controlled archive,
  verify the copy against checksums and record its locator and retention policy.
  Do not upload recordings or force-add artifacts. Follow the owner's retention
  requirements; obtain permission before removal. Preserve earlier layouts as-is.
- Put durable conclusions, decision criteria and reasons to revisit in the
  [decision reference](investigation-decisions.md) or the owning skill's reference.
  Use a local experiment ID as provenance, not a required link. Keep identifying
  data out of Git. Follow [Open Questions](../../../../OpenQuestions.md) only
  for unresolved release compromises.

## Maintain the local overview and catalogue

After validating a group, list its `RESULTS.md` once under the relevant topic in
`build/experiments/INDEX.md`, including rejected and inconclusive comparisons.
After a significant investigation, update `build/experiments/README.md` with the
question, setup, measured change, decision, limitations and next test. Link the
supporting reports and representative synthetic recordings. Distinguish historical
observations from current acceptance criteria. Keep both pages linked to each other.

Create these ignored pages if absent, using only evidence available in this
checkout. Check relative links and compare the index against the local experiment
manifests. Leave raw traces and archived originals intact. In Git, reference local
runs by ID only; keep the lasting rationale in the decision reference.
