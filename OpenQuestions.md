# Open Questions

## OQ-001 — Apple Mail hangs during virtual-display sessions

- **Status:** Resolved — user confirmed working on 2026-11-30.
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
