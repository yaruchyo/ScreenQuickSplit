# Open Questions

## Purpose and maintenance rules

This file tracks known technical compromises carried into a release: temporary
fixes, hotfix workarounds, unresolved decisions, and deferred implementations that
future agents must revisit. It is not a bug log, changelog, or release-validation
checklist. Pending tests alone do not qualify, nor does an accepted limitation or
private API without a specific unresolved decision or deferred improvement.

### Add an open question

Use `- [ ] **Status:** Open` when a release ships a provisional approach that needs
further investigation or implementation. Document:
1. The affected release and observed problem.
2. The current workaround or compromise and why it was chosen.
3. The unresolved decision or deferred implementation.
4. Links to relevant skills, source locations, and existing evidence.
5. The investigation, tests, and resolution criteria needed for follow-up.

### Investigate and resolve

Future agents should read the entry and linked skills, inspect the current source
and evidence, evaluate alternatives, run relevant tests, and implement the
justified long-term decision. Resolve the underlying decision, not just its symptoms.
A tested decision to retain the existing approach can also resolve an entry;
replacement is not automatically required.

Mark the entry `- [x] **Status:** Resolved` and record the decision and rationale,
resolution date, implementing release where applicable, validation evidence, and
where the lasting knowledge now lives. Outstanding release-validation checks
belong in release-validation records rather than keeping a resolved decision open.

### Retire completed entries

Keep completed entries temporarily for visibility. Remove them during later
maintenance once the relevant knowledge is preserved in skills, source, tests,
and Git history. Update links when retiring an entry. Reopen it if the problem
recurs or new evidence invalidates the decision.

## Retired decisions

**OQ-001 — Apple Mail hangs during virtual-display sessions:** resolved on
2026-11-30 and retired after preserving the decision, repair evidence and reopening
criteria in the [Mail / ColorSync reference](.agents/skills/screenquicksplit-mail-colorsync/references/investigation-decisions.md#original-mail-repair).
