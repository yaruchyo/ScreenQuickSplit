# ScreenQuickSplit agent entry point

Start with `git status --short`, then read
[screenquicksplit-context](.agents/skills/screenquicksplit-context/SKILL.md).

| Task | Skill |
|---|---|
| Product behavior, acceptance, current status | [Context](.agents/skills/screenquicksplit-context/SKILL.md) |
| Swift implementation, tooling, build/test/install | [Development](.agents/skills/screenquicksplit-development/SKILL.md) |
| Output binding, permissions, topology, recovery | [macOS](.agents/skills/screenquicksplit-macos/SKILL.md) |

## Working rules

- Respect concurrent changes and assigned ownership. The user authorized replacing
  the historical knowledge pack; baseline `fcb6679` provides research provenance.
- Keep project Markdown inside these three skills, except this entry point.
- Preserve helper/signing identities, application state and the installed TV override.
- Keep private-provider build guards and unknown/false readbacks honest.
- Distinguish file inspection, build/test writes and live display operations.
  A build task does not authorize launch, topology changes, permission resets or signing setup.
- Report evidence by scope: the previously installed hybrid was user-verified;
  native-refactor build, panel and performance acceptance need their own results.
- Validate documentation with
  `python3 -B .agents/skills/screenquicksplit-development/scripts/validate_repository.py`.
