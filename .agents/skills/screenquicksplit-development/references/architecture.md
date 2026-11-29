# Native architecture

Root [Package.swift](../../../../Package.swift) declares native Swift products
`ScreenQuickSplit` and separate `DQSComposeV1` helper; integration is ongoing.

| Module under `Sources/` | Responsibility |
|---|---|
| [ScreenQuickSplitApp](../../../../Sources/ScreenQuickSplitApp/) | AppKit lifecycle, NSStatusItem/NSSwitch, SwiftUI settings, helper orchestration |
| [ScreenQuickSplitProtocol](../../../../Sources/ScreenQuickSplitProtocol/) | Shared typed version-1 requests, replies and status |
| [SessionCore](../../../../Sources/SessionCore/) | Serialized transitions, readiness, layout/window intent, cleanup obligations |
| [SessionRenderer](../../../../Sources/SessionRenderer/) | Helper lifecycle, capture, topology and composition |
| [OutputBridge](../../../../Sources/OutputBridge/) | Objective-C private-provider boundary and build guards |

Corresponding suites live under `tests/`; consult the manifest during integration.
Launch the bundled helper through LaunchServices to retain permission attribution.
Keep correlation IDs, protocol-version checks and one authoritative state owner.
Reject stale replies across helper/session generations; transport success is not readiness.

Python is development tooling only: stdlib scripts plus pytest/Ruff development
dependencies. Native bundling excludes Qt/Python runtimes. macOS bundle plists and
the existing icon live under [resources/macos](../../../../resources/macos/).

App CLI supports `--version` and `--check-installation`; the latter issues only Status
and Quit. No-argument launch remains idle until the user toggles On.
