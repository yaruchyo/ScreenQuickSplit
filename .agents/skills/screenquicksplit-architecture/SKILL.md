---
name: screenquicksplit-architecture
description: "Identify module ownership and constraints before changing features, IPC or dependencies."
---

# Architecture

[Package.swift](../../../Package.swift) defines targets. The [checker](scripts/check_architecture.py) enforces boundaries.

- [App](../../../Sources/ScreenQuickSplitApp/): UI and per-monitor preferences. Separate draft, pending and confirmed state.
- [Protocol](../../../Sources/ScreenQuickSplitProtocol/): typed IPC, product identity and split intent.
- [Core](../../../Sources/SessionCore/): hardware-free geometry, session policy and cleanup obligations.
- [Renderer](../../../Sources/SessionRenderer/): serialize display changes and carry resolved geometry through capture, layout and placement.
- [Bridge](../../../Sources/OutputBridge/): build-guarded private macOS calls.

Keep blocking work off the main actor. Before publishing, recheck generation,
ownership and fresh frames for the requested geometry. Retain resources until
cleanup is verified. See [macOS constraints](../screenquicksplit-macos/SKILL.md)
and [development](../screenquicksplit-development/SKILL.md).
