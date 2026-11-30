# ScreenQuickSplit

- Start with `git status --short`; preserve unrelated work.
- Read [Context](.agents/skills/screenquicksplit-context/SKILL.md), then
  [Architecture](.agents/skills/screenquicksplit-architecture/SKILL.md) before code changes.
- Use [Development](.agents/skills/screenquicksplit-development/SKILL.md) for build/tests;
  [macOS](.agents/skills/screenquicksplit-macos/SKILL.md) for display/permission work.
- Preserve identity, state, compatibility guards and cleanup ownership.
- Thread resolved geometry through the existing session pipeline; keep split intent
  and confirmed state distinct. See the Architecture skill for ownership.
- Build permission does not authorize live display changes or system setup.

## Repository knowledge

- Consult the relevant skills first for product context, architecture, workflows and
  constraints. Follow linked references for detail; source defines implementation.
- When behavior is unclear, inspect source, tests and relevant existing experiments.
  If uncertainty remains, run a focused experiment in a new descriptive folder under
  `build/experiments/`. Preserve earlier evidence; record the question, result and
  limitations. Live display or system changes require explicit authorization.
- After behavior or architecture changes, check the relevant skills and references.
  Correct inaccurate guidance and retain durable, non-obvious lessons that prevent
  repeated mistakes. Not every code change needs a skill update.
- Keep skills minimal: repository orientation, feature intent, ownership boundaries,
  essential constraints and links. Prefer correcting existing guidance over adding
  sections; avoid duplicating details that are clear from source.
- Skills are not changelogs. Git holds change history, experiment folders hold run
  evidence, and linked references hold detailed enduring rationale. Promote only
  concise, reusable conclusions into skill bodies; ignored artifacts may be absent.
- Report checks and results in the conversation. Add tests for meaningful behavior
  and concrete failures, not labels or command spelling.
