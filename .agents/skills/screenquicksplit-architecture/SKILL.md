---
name: screenquicksplit-architecture
description: "Apply ScreenQuickSplit's target architecture when adding features, generating or reviewing code, changing classes/methods, moving files, editing IPC, or changing package dependencies. Defines how changes must be built: layer ownership, dependency direction, concurrency, resource lifecycle and executable checks. Use before implementation, even for features that do not mention architecture."
---

# Target architecture

Use this skill as the repository's engineering contract: **how to build the next
change**, not a chronology of previous implementations. Preserve the
[product contract](../screenquicksplit-context/references/product.md).

## Before editing

1. Read [layers and dependencies](references/layers-and-dependencies.md) to choose
   the owner of each behavior. `Sources/` is a source root, not an extra layer.
2. Apply [implementation patterns](references/implementation-patterns.md) to state,
   methods, dependencies, concurrency and resource ownership.
3. Follow [the change workflow](references/change-workflow.md): implement the smallest
   coherent change, prove relevant failure behavior, and run the applicable checks.

Use existing modules for existing responsibilities. Introduce a new module or
abstraction only for an actual boundary, with its dependency direction documented.
Existing code is evidence, not permission to reproduce architectural drift. If a
change needs an exception, describe its reason, scope and verification before
changing the rule; do not silently loosen checks to make a patch pass.

## Core rules

- The renderer owns actual display state and serialized mutations; the UI owns
  user intent and a coherent observable projection.
- Keep domain policy hardware-free and contracts typed. Keep external effects in
  adapters and wiring in entrypoints; inject dependencies at real test seams.
- Retain the separate helper process and its identity-sensitive output mechanism.
- Validate readiness and publication from current evidence. Timeouts, stale replies
  and failed cleanup never imply permission to discard an owned resource.
- Keep UI work responsive and background work bounded. Performance claims require
  measurements; static desktops are not failed capture streams.

## Checks

```sh
python3 -B .agents/skills/screenquicksplit-architecture/scripts/check_architecture.py
python3 -B .agents/skills/screenquicksplit-development/scripts/validate_repository.py
```

The architecture check inspects SwiftPM's declared graph, source imports, bundle
identity and obsolete source paths. It does not prove method semantics, concurrency
safety, or panel output. Follow the review and test requirements in the workflow.
SwiftPM manifest inspection may populate `build/architecture-check`; it compiles no
application products and launches no helper.
