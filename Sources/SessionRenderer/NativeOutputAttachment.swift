import AppKit
import SessionCore

/// A fresh source/destination inventory, reusable only within one synchronous
/// decision. The raw fields are retained for the unchanged v1 diagnostic payload.
struct AttachmentSnapshot {
    var identity: OutputBindingIdentity?
    var bound: Bool
    var detail: [String: Any]

    func isBound(window: NSWindow, to display: CGDirectDisplayID) -> Bool {
        bound && identity?.display == display && identity?.window == UInt32(window.windowNumber)
    }
}

@MainActor
protocol NativeOutputAttachment: AnyObject {
    var available: Bool { get }
    var cleanupPending: Bool { get }
    var restoreNativeOnSwitchFailure: Bool { get }
    var requiresFreshRendererAfterRelease: Bool { get }
    func snapshot() -> AttachmentSnapshot
    func attach(window: NSWindow, to display: CGDirectDisplayID) async throws
    func isBound(window: NSWindow, to display: CGDirectDisplayID) -> Bool
    func detach(window: NSWindow, from display: CGDirectDisplayID) async throws
    func relinquish(window: NSWindow, from display: CGDirectDisplayID) async throws
    func destinationRemoved(window: NSWindow, from display: CGDirectDisplayID) throws
}

final class SessionCarrier: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ rect: NSRect, to screen: NSScreen?) -> NSRect { rect }
}
