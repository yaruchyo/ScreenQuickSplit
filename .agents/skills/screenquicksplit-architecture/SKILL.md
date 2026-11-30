---
name: screenquicksplit-architecture
description: "Choose ownership and preserve architectural boundaries when implementing or reviewing ScreenQuickSplit features, refactors, IPC or dependencies."
---

# Architecture

Find the owning boundary before changing behavior. Read its implementation and tests;
[Package.swift](../../../Package.swift) defines the module graph.

| Task | Start here |
|---|---|
| Session transitions, recovery, publication | [SessionCore](../../../Sources/SessionCore/) |
| Requests, replies, product identifiers | [SessionProtocol.swift](../../../Sources/ScreenQuickSplitProtocol/SessionProtocol.swift) |
| User intent and observable UI state | [SessionStore.swift](../../../Sources/ScreenQuickSplitApp/SessionStore.swift) |
| Menus and views | [ScreenQuickSplitApp](../../../Sources/ScreenQuickSplitApp/) |
| Capture, topology, window placement | [SessionRenderer](../../../Sources/SessionRenderer/) |
| Private macOS boundary | [OutputBridge](../../../Sources/OutputBridge/) |
| Packaging and installation | [tools](../../../tools/) |

## Design constraints

- Keep session policy hardware-free and IPC typed. Platform adapters perform effects;
  entrypoints wire them. Add abstractions only for real boundaries or useful test seams.
- The helper owns serialized display mutations; the app owns user intent. Readiness
  requires current evidence, not process existence or a successful transport reply.
- Keep AppKit/layer publication on MainActor and blocking AX/file/IPC work on bounded
  executors. Recheck generation and ownership after suspension, before publication.
- Failed or uncertain cleanup retains resource ownership. Preserve publication gating,
  sharing isolation and recovery behavior when changing capture or topology.
- Bound pending work and retries. Profile before changing the IOSurface rendering path.

Use the [architecture checker](scripts/check_architecture.py) for module/import
boundaries and [development](../screenquicksplit-development/SKILL.md) for validation.
