import AppKit
import SessionCore
import OutputBridge

/// Build-pinned process-name output adapter. Window inventory constrains the
/// source set; it is not a server-issued exact-window authorization token.
@MainActor
final class ProcessNameOutputAttachment: NativeOutputAttachment {
    let preflight: [String: Any]
    private weak var carrier: NSWindow?
    private var attachPreflight: [String: Any] = [:]
    private lazy var session = OutputAttachmentSession(effects: OutputAttachmentEffects(
        observe: { [unowned self] identity in self.observation(identity) },
        setIndependent: { ScreenQuickSplitOutputSetIndependent($0, $1) },
        selectSource: { ScreenQuickSplitOutputSelectOwnProcess($0, $1) },
        setPresentation: { ScreenQuickSplitOutputSetPresentation($0, $1) }))

    init() { preflight = ScreenQuickSplitOutputPreflight() as? [String: Any] ?? [:] }
    var available: Bool { preflight["available"] as? Bool == true }
    var cleanupPending: Bool { session.state.cleanupPending }
    var cleanupContext: OutputCleanupContext { session.state.cleanupContext }
    let restoreNativeOnSwitchFailure = true
    let requiresFreshRendererAfterRelease = true

    func snapshot() -> AttachmentSnapshot {
        guard let identity = session.state.identity else {
            return AttachmentSnapshot(identity: nil, bound: false, detail:
                ["cleanup_pending": cleanupPending, "cleanup_context": cleanupContext.rawValue,
                 "last_attach_preflight": attachPreflight])
        }
        var raw = ScreenQuickSplitOutputObserve(identity.display, identity.serial, identity.window) as? [String: Any] ?? [:]
        raw["cleanup_pending"] = cleanupPending
        raw["cleanup_context"] = cleanupContext.rawValue
        raw["window_visible"] = carrier?.isVisible ?? false
        let bound = session.isBound(observation(identity, raw: raw))
        raw["binding_verified"] = bound
        raw["binding_evidence"] = "exclusive-process-window-set"
        return AttachmentSnapshot(identity: identity, bound: bound, detail: raw)
    }

    private func observation(_ identity: OutputBindingIdentity) -> OutputBindingObservation {
        observation(identity, raw: ScreenQuickSplitOutputObserve(identity.display, identity.serial, identity.window)
                    as? [String: Any] ?? [:])
    }

    private func observation(_ identity: OutputBindingIdentity, raw: [String: Any]) -> OutputBindingObservation {
        let ownWindow = carrier.map { expected in
            expected.windowNumber == Int(identity.window) && expected.isVisible &&
                NSApp.windows.filter({ $0.isVisible }).allSatisfy { $0 === expected }
        } ?? false
        return OutputBindingObservation(
            identityMatches: raw["known"] as? Bool == true && raw["identity_matches"] as? Bool == true,
            sourceIsExclusive: ownWindow && raw["source_exclusive"] as? Bool == true,
            independent: raw["independent"] as? Bool,
            presentation: raw["presentation"] as? Bool,
            isDesktop: raw["desktop"] as? Bool == true,
            isMirrored: CGDisplayIsInMirrorSet(identity.display) != 0)
    }

    func attach(window: NSWindow, to display: CGDirectDisplayID, allowRoleReplay: Bool) async throws {
        let interval = RendererTrace.begin("AttachOutput")
        defer { RendererTrace.end("AttachOutput", interval) }
        guard available else { throw SplitError(preflight["error"] as? String ?? "Output ABI unavailable.") }
        guard !cleanupPending else { throw SplitError("Release the previous output before attaching another.") }
        let identity = OutputBindingIdentity(display: display, serial: CGDisplaySerialNumber(display),
                                             window: UInt32(window.windowNumber), pid: getpid())
        carrier = window
        let displaySize = CGDisplayBounds(display).size
        let carrierBacking = window.convertToBacking(window.contentView?.bounds ?? .zero).size
        guard displaySize.width >= 100, displaySize.height >= 100,
              carrierBacking == displaySize else {
            throw SplitError("Output attachment requires one exclusive carrier matching the target display size.")
        }
        try await session.attach(identity) {
            let raw = ScreenQuickSplitOutputObserve(display, identity.serial, identity.window) as? [String: Any] ?? [:]
            self.attachPreflight = raw
            self.attachPreflight["window_visible"] = window.isVisible
            let before = self.observation(identity, raw: raw)
            // isTV is absent while output-only. Eligibility was verified while
            // extended by the same Prepare, before its virtual displays existed.
            return before.canAcquire(allowRoleReplay: allowRoleReplay) &&
                (raw["tv"] as? Bool == true || (allowRoleReplay && before.unpresentedIndependent))
        }
    }

    func isBound(window: NSWindow, to display: CGDirectDisplayID) -> Bool {
        guard let identity = session.state.identity, identity.display == display,
              identity.window == UInt32(window.windowNumber), window === carrier else { return false }
        return session.isBound(observation(identity))
    }

    func detach(window: NSWindow, from display: CGDirectDisplayID) async throws {
        try await release(window: window, from: display, preservingNative: false)
    }

    func relinquish(window: NSWindow, from display: CGDirectDisplayID) async throws {
        try await release(window: window, from: display, preservingNative: true)
    }

    private func release(window: NSWindow, from display: CGDirectDisplayID, preservingNative: Bool) async throws {
        let interval = RendererTrace.begin("DetachOutput")
        defer { RendererTrace.end("DetachOutput", interval) }
        guard let identity = session.state.identity else { return }
        guard identity.display == display, window === carrier else {
            throw SplitError("Original output carrier is unavailable; cleanup is retained.")
        }
        try await session.release(preservingNative: preservingNative)
        carrier = nil
    }

    func invalidateDestination(_ display: CGDirectDisplayID) { session.invalidateDestination(display) }

    func destinationRemoved(window: NSWindow, from display: CGDirectDisplayID) throws {
        guard session.state.identity != nil else { carrier = nil; return }
        guard window === carrier else { throw SplitError("Removed destination carrier identity changed.") }
        try session.destinationRemoved(display)
        carrier = nil
    }
}
