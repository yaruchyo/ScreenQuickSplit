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
| Split intent and resolved dimensions | `SplitConfiguration` in [protocol](../../../Sources/ScreenQuickSplitProtocol/SessionProtocol.swift); `Geometry.Resolved` in [core](../../../Sources/SessionCore/Geometry.swift) |
| User intent and observable UI state | [SessionStore.swift](../../../Sources/ScreenQuickSplitApp/SessionStore.swift) |
| Per-monitor split preferences and legacy migration | [Persistence.swift](../../../Sources/ScreenQuickSplitApp/Persistence.swift) |
| Menus and views | [ScreenQuickSplitApp](../../../Sources/ScreenQuickSplitApp/) |
| Capture, topology, window placement | [SessionRenderer](../../../Sources/SessionRenderer/) |
| Private macOS boundary | [OutputBridge](../../../Sources/OutputBridge/) |
| Persistent display setup | [DisplayRoleSetup](../../../Sources/SessionRenderer/DisplayRoleSetup.swift), serialized by helper commands; typed status drives app Setup |
| Packaging and installation | [tools](../../../tools/) |

## Design constraints

- Keep session policy hardware-free and IPC typed. Platform adapters perform effects;
  entrypoints wire them. Add abstractions only for real boundaries or useful test seams.
- The helper owns serialized display mutations; the app owns user intent. Readiness
  requires current evidence, not process existence or a successful transport reply.
- Qualified destination removal cancels the current operation through the existing
  publication/attachment generations and controller release boundary. Expected session
  ends are typed notices; failed cleanup stays an error until verified release.
- Keep AppKit/layer publication on MainActor and blocking AX/file/IPC work on bounded
  executors. Recheck generation and ownership after suspension, before publication.
- Failed or uncertain cleanup retains resource ownership. Preserve publication gating,
  sharing isolation and recovery behavior when changing capture or topology.
- Bound pending work and retries. Profile before changing the IOSurface rendering path.
- Setup mutations require explicit intent and an idle, resource-free helper. They
  share the Python tool's receipt/lock; authorization embeds verified bytes, not a
  mutable script. Installed configuration is not runtime eligibility. CryptoKit is
  confined to the renderer's receipt-integrity checks.

## Configurable splits

- Keep draft intent, pending requests and confirmed state distinct. Commit divider
  edits once; report persistence failures independently of display success.
- Resolve protocol `SplitConfiguration` into core `Geometry.Resolved` in the renderer.
  Thread that geometry through topology, capture, composition and window placement.
- Reuse the session transition pipeline for resizing. No-ops and readiness compare
  geometry as well as mode; old frames cannot confirm a new configuration.
- Keep inspection read-only and mode registration after capture is frozen. See
  [mode inventory constraints](../screenquicksplit-macos/SKILL.md#mode-inventory-and-resizing).

Attachment effects are wired in `ProcessNameOutputAttachment`; the shared async
lifecycle is `OutputAttachmentSession`. `OutputAttachmentState` owns cleanup intent
and obligations; `OutputReleasePolicy` routes retries and physical restoration.
Do not infer native takeover from presentation becoming false during our own inverse.
The backend retains post-inverse physical evidence across teardown/retries and
rechecks it at restoration, allowing only virtual-main-origin translation.

Use the [architecture checker](scripts/check_architecture.py) for module/import
boundaries and [development](../screenquicksplit-development/SKILL.md) for validation.
