# ScreenQuickSplit

- Start with `git status --short`; preserve unrelated work.
- Read [Context](.agents/skills/screenquicksplit-context/SKILL.md), then
  [Architecture](.agents/skills/screenquicksplit-architecture/SKILL.md) before code changes.
- Use [Development](.agents/skills/screenquicksplit-development/SKILL.md) for build/tests;
  [macOS](.agents/skills/screenquicksplit-macos/SKILL.md) for display/permission work.
- Preserve identity, state, compatibility guards and cleanup ownership.
- Build permission does not authorize live display changes or system setup.
- Skills route tasks and explain non-obvious constraints; source defines implementation,
  tests protect behavior, and Git holds history. Report run results in the conversation.
- Add tests for meaningful behavior or concrete failures, not labels or command spelling.
