# Class, method and resource patterns

## State and dependency injection

- Represent state with typed values/enums. Expose an immutable semantic snapshot to
  the menu and main window; derive capabilities once, not independently in each view.
- Separate requested mode, observed mode, operation progress, connection and cleanup
  state. Only verified replies may confirm ready Split/Full.
- Construct concrete clients/adapters at bootstrap. Inject clocks, clients, settings
  and diagnostic sinks into orchestration. Prefer existing protocols to new generic
  factories; do not create a protocol for every pure helper.
- Use typed errors internally. Map errors to user text at the presentation boundary;
  keep the original failure and restoration result separately. A timed-out command
  remains unresolved until matching outcome or process-exit evidence arrives.
- Validate wire data at decode boundaries: exact Boolean/integer types, supported
  commands/version, size bounds and request correlation. Unknown fields do not grant
  ownership. Keep dictionary conversion at the current v1 diagnostic/serialization
  boundary; new feature logic should use typed values rather than string-key bags.

## Methods and authority

Entrypoints validate/route actions; services coordinate operations; adapters execute
effects. A new method should have one coherent responsibility with explicit inputs,
results and failure semantics. Avoid Boolean flags that select unrelated behaviors,
hidden I/O in computed properties and unrelated cleanup in constructors.

Keep one serialized display-session authority in the helper. App orchestration can
sequence explicit user commands but cannot infer attachment from a process being
alive. A status formatter consumes an observation; it must not initiate recovery.
Collect one coherent observation per decision and refresh it after relevant mutations.
Do not cache source exclusivity indefinitely to reduce scans.

## Concurrency and lifetime

- AppKit windows, layer publication and observable UI state stay on `MainActor`.
  Blocking AX messages belong to the bounded serial AX executor. Protocol/file I/O
  uses explicit owned queues; no blocking process waits on the UI actor.
- `async` is not a background-thread guarantee, and actors can interleave at awaits.
  Carry operation/renderer/destination identity across suspension; recheck before
  committing a mutation or publishing visible output.
- Model acquisition and retirement. A partial acquisition owns cleanup obligations;
  a failed stop does not prove a stream retired. Cancellation must prevent late
  setters/publication racing rollback, not merely return early to the caller.
- Use exactly-once completion for first-frame waits, including timeout, cancellation
  and terminal errors. Keep terminal stream evidence independent of whether a frame
  is allowed to publish. Idle unchanged content remains valid.
- Bound retries, pending frames, task creation and log queues. Never enqueue an
  unbounded task per frame. Keep the existing IOSurface path unless profiling shows
  a reason to change it; keep pixel capture out of developer-language tooling.
- Persist preferences on change; publish diagnostics on semantic transitions.
  Serialize asynchronous writes to prevent old snapshots replacing newer ones.

## Behavior and verification

On means automatic preparation then verified Split; Off means retained Full.
Disconnect/recovery cancels activation intent. Reconnect stays native until a new
explicit On. Preserve native arrangement, accepted per-window geometry and sharing
isolation. Do not auto-reattach over a user's Control Center selection.

Extend the tests at the owning boundary: pure policy, protocol, orchestration,
resource lifecycle or packaging. Include the failure case that would make the feature
unsafe or misleading. Match the existing code's pattern when it satisfies these
rules; do not copy obsolete comments/behavior as precedent. Static checks cannot
replace review of resource lifetimes, geometry, or actual panel behavior.
