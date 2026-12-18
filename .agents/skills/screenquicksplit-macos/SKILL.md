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
| Mode inventory, usability and live resizing | [Displays.swift](../../../Sources/SessionRenderer/Displays.swift), [SessionTopology.swift](../../../Sources/SessionRenderer/SessionTopology.swift) |
| AX inspection and window moves | [Windows.swift](../../../Sources/SessionRenderer/Windows.swift), [placement policy](../../../Sources/SessionCore/WindowPlacementPolicy.swift) |
| Mail hangs, ColorSync churn and obsolete profiles | [Mail / ColorSync](../screenquicksplit-mail-colorsync/SKILL.md) |
| Names, IDs and bundle validation | [ProductIdentity](../../../Sources/ScreenQuickSplitProtocol/SessionProtocol.swift), [plists](../../../resources/macos/), [bundles.py](../../../tools/bundles.py) |
| Settings, locks and signing | [Persistence.swift](../../../Sources/ScreenQuickSplitApp/Persistence.swift), [signing.py](../../../tools/signing.py) |
| Persistent display-role setup/receipt | [native setup](../../../Sources/SessionRenderer/DisplayRoleSetup.swift), [display_role.py](../../../tools/display_role.py) |
| Diagnostic CLI modes | [helper Main.swift](../../../Sources/SessionRenderer/Main.swift) |

## Non-obvious constraints

- Process name and WindowServer owner name differ. Coordinate metadata and bridge
  selection checks; verify the actual signed helper's attribution after a rename.
- Keep the private-provider build/ABI guards. Output-only displays can disappear
  from ordinary enumeration; absence alone does not prove unplug or cleanup.
- During Arrange, macOS can temporarily move the carrier over a source. Hide and
  revoke publication, then reanchor after the layout settles and require fresh
  frames. Keep destination removal and loss of ownership authoritative throughout.
- Virtual monitor identities must be stable across launches; macOS retains their
  ColorSync profiles. Use session generations for ownership, not random monitor IDs.
- Recreating both stable virtual identities can replay the physical target's saved
  independent-output role. Cold Prepare first checkpoints extended eligibility;
  only that same unremoved, unmirrored, non-presenting target may enter normal
  attachment acquisition from the replayed role. Replayed role alone is not binding.
  MonitorPanel can lag CoreGraphics; use the bounded preparation wait for consistent
  role evidence while continuing to reject removal, identity loss and presentation.
- AX window lists may contain non-window elements. Classify role first; a failed
  read of a real window is not evidence that it closed. Retain readable siblings;
  scope unresolved reads to per-window relocation needs. CG visibility can clear
  transient candidates, but only fresh AX membership can clear remembered Private
  windows. Exclude menu-bar surfaces by the system-reserved region, never app name
  or a fixed window-height cutoff.
- The source-exclusivity inventory (all processes plus the full WindowServer window
  list) costs tens of milliseconds. Keep it off the per-tick main-thread path: health
  and status reuse bounded positive evidence renewed in the background; attach,
  release and display changes verify fresh. Inline checks caused periodic frame hitches.
- Diagnose the actual helper generation and owned destination before live changes.
  Preserve cleanup obligations, state/lock files and durable setup receipts.
- Stable signing supports permission continuity. Use the configured key; observe
  effective permissions and System Settings rather than inferring grants from metadata.
- Native first-run setup and Python maintenance share the durable receipt and lock.
  Retain the first original bytes/metadata through retries and restore/reinstall.
  Configuration changes need an idle helper and explicit authorization. Inspect
  receipts on idle status/setup results; active sessions reuse that status. Create
  new system directories with traversal permissions while keeping temp files private.
  A downloaded ad-hoc preview may require app/helper launch approval
  and renewed TCC grants. Validate that flow separately from local package checks.

## Mode inventory and resizing

- Online does not mean mode inventory is ready, and enumerated does not mean usable.
  Wait for inventory, then check desktop usability and refresh rate. Re-resolve modes
  after unmirroring rebuilds the inventory.
- Retain the bounded preset widths alongside full, current and requested widths.
  They let read-only inspection reject a known unsupported preset before stopping
  healthy feeds. Removing them turns the first unsupported selection into a mutating
  probe. An unregistered custom width can still fail later and require release.
- Update modes on retained virtual objects; do not accumulate every drag position
  or generate new monitor identities for a resize. Keep physical backing pixels and
  logical desktop points distinct when extending the currently unscaled path.
- Compare requested and observed dimensions, usability, refresh rates and cleanup
  state in `helper.jsonl` before changing timeouts. Read the
  [split validation evidence](references/split-validation.md) when investigating
  inventory races or unsupported narrow workspaces.

## Target identity and support

Verify both active endpoint identity and restoration identity in their owning layers.
Serial-based matching does not resolve duplicate/zero serials; matching metadata
cannot revive a lost generation. Discovery is not compatibility: use the
[current product boundary](../screenquicksplit-context/references/product.md#current-compatibility-boundary)
before promising support for another monitor, scaling mode or topology.
