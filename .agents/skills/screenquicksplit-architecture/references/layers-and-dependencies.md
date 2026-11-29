# Layers and dependency contract

## Repository map

| Responsibility | Owner | Allowed work |
|---|---|---|
| Domain/session policy | `Sources/SessionCore/` | State transitions, layout math, generation checks, resource obligations, retry budgets; testable without display APIs |
| Process contracts | `Sources/ScreenQuickSplitProtocol/` | Typed requests/replies, strict decoding, framing/correlation and stable product identifiers |
| Application orchestration | `Sources/ScreenQuickSplitApp/SessionStore.swift` | Explicit user intent, preparation sequencing, permission/restart policy and coherent UI projection |
| Entrypoints/presentation | App `EntryPoint.swift`, `ApplicationDelegate.swift`, `Views.swift`; renderer `Main.swift` | Construct/wire dependencies, route CLI/UI/OS events, render state; delegate session decisions |
| App-side adapters | App `FIFOClient.swift`, `Persistence.swift`, `InstallationCheck.swift` | LaunchServices/FIFO lifecycle, preferences, locks and bounded installation diagnostics |
| Renderer/platform adapters | `Sources/SessionRenderer/` | Capture, carrier, display topology, AX/window placement and output attachment |
| Private-platform bridge | `Sources/OutputBridge/` | Narrow Objective-C API boundary, build/ABI validation and source/destination readback |
| Tooling/resources | `tools/`, `resources/macos/` | Explicit build/sign/install/setup tasks and bundle assets; never imported by shipped Swift code |

Use conceptual layers to decide ownership; avoid inventing empty directories or
generic repositories/services for the sake of a template. Foundation/CoreGraphics
geometry value types are acceptable in core. Display calls, capture, UI and file
operations are not domain policy.

## Module graph

```text
ScreenQuickSplitApp ───────────────→ ScreenQuickSplitProtocol

DQSComposeV1 (Sources/SessionRenderer)
  ├──→ SessionCore
  ├──→ ScreenQuickSplitProtocol
  └──→ OutputBridge
```

Core and protocol depend on neither executable nor the bridge. The UI reaches the
renderer through IPC, not imports of renderer/core implementations or private APIs.
The helper's native bootstrap supplies concrete adapters to the core `SessionBackend`
boundary. Test targets may import the modules they test; runtime products never
depend on test targets. Keep third-party runtime dependencies absent unless a real
requirement and reviewed dependency decision justify them.

`Package.swift` target **DQSComposeV1** maps to source directory **SessionRenderer**;
preserve that distinction when changing manifests. Lowercase `tests/` is intentional
for case-sensitive checkouts. Build products belong in ignored `build/` and `dist/`.

## Identity and source organization

The main app and helper remain separate processes. Visible UI in the helper would
violate its exclusive-carrier contract. Preserve the
[identity rules](../../screenquicksplit-macos/references/identity.md), including
`DQSComposeV1` executable, process and window-owner names, both bundle IDs, signing
certificate and compatible state paths. Renaming source types/files is independent
of changing those external identities.

Group cohesive behavior together; split a file when responsibilities or lifetime
owners differ. Use Swift naming (`UpperCamelCase` types, `lowerCamelCase` members),
explicit nouns for models, and verbs for actions. Avoid vague `Manager`/`Utils`
containers that accumulate unrelated behavior. Python is tooling only, using
`snake_case` files/functions. Keep one owner for version/identity decisions and
update code, plist metadata and contract checks together when an approved change
requires it.

Historical `dellquicksplit/`, `native/`, `scripts/`, and research trees are not new
feature locations. Use Git history for provenance. Preserve operational setup
receipts outside disposable build directories.
