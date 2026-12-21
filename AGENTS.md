# ScreenQuickSplit

- Preserve unrelated work.
- Follow the user's requested scope. Use [Context](.agents/skills/screenquicksplit-context/SKILL.md)
  for orientation and [Architecture](.agents/skills/screenquicksplit-architecture/SKILL.md) for ownership.
- Use [Development](.agents/skills/screenquicksplit-development/SKILL.md) for build/tests;
  [macOS](.agents/skills/screenquicksplit-macos/SKILL.md) for display/permission work.
- Preserve identity, state, compatibility guards and cleanup ownership.
- Thread resolved geometry through the existing session pipeline; keep split intent
  and confirmed state distinct. See the Architecture skill for ownership.
- Build permission does not authorize live display changes or system setup.

## Repository knowledge

- When resuming an investigation, use [open questions](.agents/open-questions.md)
  and [major decisions](EXPERIMENTS.md) as context. Prioritize the user's request.
- [Experiments](.agents/skills/screenquicksplit-experiments/SKILL.md): reuse
  [existing tools](tools/experiments/README.md) and preserve attempts under
  `build/experiments/YYYY-MM-DD-topic/`. Live changes require explicit authorization.
- During investigations, keep working toward the requested outcome. Preserve raw
  evidence and keep progress updates brief. Only after verifying the overall goal,
  ask once whether to save findings. Wait for explicit approval before writing
  reports or updating indexes, READMEs, open questions, decisions or skills.
- Keep skills minimal: repository orientation, feature intent, ownership boundaries,
  essential constraints and links. Prefer correcting existing guidance over adding
  sections; avoid duplicating details that are clear from source.
- Skills are not changelogs. Git holds change history, experiment folders hold run
  evidence, and linked references hold detailed enduring rationale. Promote only
  concise, reusable conclusions into skill bodies; ignored artifacts may be absent.
- Report checks and results in the conversation. Add tests for meaningful behavior
  and concrete failures, not labels or command spelling.
