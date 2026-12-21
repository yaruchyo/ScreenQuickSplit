---
name: screenquicksplit-macos
description: "Work on macOS display routing, capture, permissions, window placement and recovery."
---

# macOS integration

- [Output bridge](../../../Sources/OutputBridge/ScreenQuickSplitOutputBridge.m): preserve ABI guards and verify the helper’s WindowServer owner name.
- [Session backend](../../../Sources/SessionRenderer/RetainedSessionBackend.swift): hide during rearrangement, reanchor and require fresh frames.
- [Attachment](../../../Sources/SessionRenderer/ProcessNameOutputAttachment.swift): renew ownership evidence off the frame path. Verify before mutations.
- [Window placement](../../../Sources/SessionRenderer/Windows.swift): failed Accessibility reads do not prove a window closed.
- [Setup](../../../Sources/SessionRenderer/DisplayRoleSetup.swift): require explicit intent and idle state. Preserve the shared receipt, lock and original backup.

## Mode inventory and resizing

Keep stable [virtual identities](../screenquicksplit-mail-colorsync/SKILL.md). Inspect before mutation,
freeze before resizing, then verify usability and refresh rate. See [split validation](references/split-validation.md).

Check the [support boundary](../screenquicksplit-context/references/product.md#current-compatibility-boundary).
An output-only display can disappear from enumeration while still connected.
Obtain authorization before live changes and verify release against the original destination.
