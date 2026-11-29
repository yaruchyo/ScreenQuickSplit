---
name: screenquicksplit-macos
description: "Work on ScreenQuickSplit macOS output binding, ScreenCaptureKit rendering, native arrangement, permissions, signing identity or recovery. Use before changing the DQSComposeV1 helper or display-role setup."
---

# ScreenQuickSplit macOS integration

Read [provider mechanics](references/provider.md),
[topology/recovery](references/recovery.md) and
[persistent identity](references/identity.md) as applicable.

Keep build-pinned private-provider validation intact. Separate read-only status,
build writes and live operations. Diagnose the actual helper generation and owned
destination before changing topology; unknown state retains cleanup responsibility.
