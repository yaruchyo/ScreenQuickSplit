---
name: screenquicksplit-macos
description: "Navigate ScreenQuickSplit display binding, capture, Accessibility, permissions, signing identity and recovery. Use for macOS integration changes or diagnosis."
---

# macOS integration

| Task | Inspect |
|---|---|
| Output selection and compatibility | [bridge](../../../Sources/OutputBridge/ScreenQuickSplitOutputBridge.m), [attachment](../../../Sources/SessionRenderer/ProcessNameOutputAttachment.swift) |
| Session resources and recovery | [backend](../../../Sources/SessionRenderer/RetainedSessionBackend.swift), [controller](../../../Sources/SessionCore/SessionController.swift) |
| Display creation, arrangement and capture | [renderer](../../../Sources/SessionRenderer/) |
| AX inspection and window moves | [Windows.swift](../../../Sources/SessionRenderer/Windows.swift), [placement policy](../../../Sources/SessionCore/WindowPlacementPolicy.swift) |
| Mail hangs, ColorSync churn and obsolete profiles | [Mail / ColorSync](../screenquicksplit-mail-colorsync/SKILL.md) |
| Names, IDs and bundle validation | [ProductIdentity](../../../Sources/ScreenQuickSplitProtocol/SessionProtocol.swift), [plists](../../../resources/macos/), [bundles.py](../../../tools/bundles.py) |
| Settings, locks and signing | [Persistence.swift](../../../Sources/ScreenQuickSplitApp/Persistence.swift), [signing.py](../../../tools/signing.py) |
| Persistent display-role setup/receipt | [display_role.py](../../../tools/display_role.py) |
| Diagnostic CLI modes | [helper Main.swift](../../../Sources/SessionRenderer/Main.swift) |

## Non-obvious constraints

- Process name and WindowServer owner name differ. Coordinate metadata and bridge
  selection checks; verify the actual signed helper's attribution after a rename.
- Keep the private-provider build/ABI guards. Output-only displays can disappear
  from ordinary enumeration; absence alone does not prove unplug or cleanup.
- Virtual monitor identities must be stable across launches; macOS retains their
  ColorSync profiles. Use session generations for ownership, not random monitor IDs.
- AX window lists may contain non-window elements. Classify role first; a failed
  read of a real window is not evidence that it closed.
- Diagnose the actual helper generation and owned destination before live changes.
  Preserve cleanup obligations, state/lock files and durable setup receipts.
- Stable signing supports permission continuity. Use the configured key; observe
  effective permissions and System Settings rather than inferring grants from metadata.
