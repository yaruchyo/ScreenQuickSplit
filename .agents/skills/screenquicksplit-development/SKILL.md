---
name: screenquicksplit-development
description: "Implement or review ScreenQuickSplit Swift modules, typed IPC, Python build tooling, signing packaging, tests or installation. Use for native refactor work and repository documentation validation."
---

# ScreenQuickSplit development

Read [architecture](references/architecture.md), then the relevant
[build/install procedure](references/build-install.md) or
[validation gates](references/validation.md). Preserve the
[identity contract](../screenquicksplit-macos/references/identity.md).

Keep core state transitions hardware-free and private APIs isolated. Inspect actual
module interfaces while parallel integration is underway. Run scoped checks and
report their limits. Documentation-only edits need the read-only
[repository validator](scripts/validate_repository.py), not live display tests.
