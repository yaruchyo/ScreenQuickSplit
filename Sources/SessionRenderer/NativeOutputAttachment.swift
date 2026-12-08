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
    var cleanupContext: OutputCleanupContext { get }
    var restoreNativeOnSwitchFailure: Bool { get }
    var requiresFreshRendererAfterRelease: Bool { get }
    func snapshot() -> AttachmentSnapshot
    /// Replay is authorized only by this preparation's extended/eligible checkpoint.
    func attach(window: NSWindow, to display: CGDirectDisplayID, allowRoleReplay: Bool) async throws
    func isBound(window: NSWindow, to display: CGDirectDisplayID) -> Bool
    func detach(window: NSWindow, from display: CGDirectDisplayID) async throws
    func relinquish(window: NSWindow, from display: CGDirectDisplayID) async throws
    func destinationRemoved(window: NSWindow, from display: CGDirectDisplayID) throws
    func invalidateDestination(_ display: CGDirectDisplayID)
    /// Require fresh source evidence for the next observation (display changes).
    func expireSourceEvidence()
}

final class SessionCarrier: NSWindow {
    static func make(frame: CGRect) -> SessionCarrier {
        let window = SessionCarrier(contentRect: frame, styleMask: [.borderless],
                                    backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.hasShadow = false
        window.configurePresentation()
        return window
    }

    /// WindowServer may change these properties during attachment. Reapply the
    /// same policy at that boundary; full-size content is enabled only afterward.
    func configurePresentation(attached: Bool = false) {
        if attached {
            styleMask.insert(.fullSizeContentView)
            titlebarAppearsTransparent = true
            titleVisibility = .hidden
        }
        ignoresMouseEvents = true
        collectionBehavior = [.stationary, .ignoresCycle, .canJoinAllSpaces, .fullScreenAuxiliary]
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ rect: NSRect, to screen: NSScreen?) -> NSRect { rect }
}
