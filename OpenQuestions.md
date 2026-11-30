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

## OQ-001 — Apple Mail hangs during virtual-display sessions

- [x] **Status:** Resolved on 2026-11-30 — user confirmed working; the stable-identity
  approach and targeted historical repair are accepted for the current architecture
  and supported environment.
- **Input:** Running Screen Quick Split's virtual displays could hang Apple Mail,
  produce AX inspection/placement failures and drive ColorSync CPU/profile churn.
- **Evidence:** Mail's main thread blocked in a synchronous ColorSync profile query.
  Randomized virtual-monitor identities accumulated persistent profiles and registrations;
  moving ICC files alone left stale device registrations behind.
- **Decision:** Retain stable per-role monitor identities, explicit sRGB metadata and
  a dedicated serial display-event queue. Repair verified obsolete app-owned ColorSync
  profiles and registrations using hash-verified backups, preserving physical profiles.
- **Implementation:** Screen Quick Split **0.5.2 (8)**. Added cold-start physical-role
  checks and geometry-only placement diagnostics. Completed a one-time repair of
  **65 obsolete profiles/registrations**, including the original `DellQuickSplit` identities.
- **Validation:** 136 tests passed. Two fresh sessions completed eight Full/Split
  switches at selected 120 Hz, with no sustained Mail block, settled ColorSync at
  0% CPU, unchanged current profile identities and clean release. User confirmed operation.
- **Qualification:** The combined fix is validated on this machine; individual changes
  were not isolated experimentally. Reopen this entry if sustained Mail blockage,
  profile accumulation or persistent ColorSync activity recurs.
- **Knowledge and troubleshooting:** [Mail / ColorSync skill](.agents/skills/screenquicksplit-mail-colorsync/SKILL.md).
