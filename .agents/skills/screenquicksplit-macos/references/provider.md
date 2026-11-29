# Output and capture mechanics

The isolated Swift/Objective-C helper uses the existing private provider guarded for
macOS build **26B131**, image UUIDs and function hashes. Preserve these checks;
unsupported or unknown state must fail closed.

The mechanism combines session-scoped independent-output operation 9 and own-process
name presentation. Readiness requires the exact helper process, exclusive owned
carrier, matching Dell identity, output-role membership and active presentation.
It is coarse name selection constrained by observation, not a server-issued exact-window
lease. Another matching process/window invalidates source isolation.

Capture whole Presentation/Private sources through ScreenCaptureKit and compose
their pixel buffers into the concealed carrier. Fresh frames, correct topology and
binding readback are separate gates. Hide composition during transitions until the
current publication epoch is ready; late callbacks must not reveal stale Private pixels.
Check implementation evidence for the planned epoch/event-wait improvements.

Wrapper success, unavailable getters and missing NSScreen entries do not prove
attachment or removal. Keep `physical_output_verified` and product acceptance false
until corresponding evidence exists. PBP routing and a second monitor input are
outside this composition path.
