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
    /// Steady-state health and status replies reuse positive exclusivity evidence
    /// for at most this interval. Attach and release always verify it fresh.
    private var sourceEvidence = SourceEvidenceCache(maximumAge: 2, prefetchAge: 1)
    private let inventoryQueue = DispatchQueue(label: "local.screenquicksplit.source-inventory", qos: .userInitiated)
    private var workspaceObservers: [NSObjectProtocol] = []
    private lazy var session = OutputAttachmentSession(effects: OutputAttachmentEffects(
        observe: { [unowned self] identity in self.observation(identity, fresh: true) },
        setIndependent: { ScreenQuickSplitOutputSetIndependent($0, $1) },
        selectSource: { ScreenQuickSplitOutputSelectOwnProcess($0, $1) },
        setPresentation: { ScreenQuickSplitOutputSetPresentation($0, $1) }))

    init() {
        preflight = ScreenQuickSplitOutputPreflight() as? [String: Any] ?? [:]
        // Only another process can break exclusivity; expire on any launch/quit.
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers = [NSWorkspace.didLaunchApplicationNotification,
                              NSWorkspace.didTerminateApplicationNotification].map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.sourceEvidence.expire() }
            }
        }
    }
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
        var raw = observe(identity, fresh: false)
        raw["cleanup_pending"] = cleanupPending
        raw["cleanup_context"] = cleanupContext.rawValue
        raw["window_visible"] = carrier?.isVisible ?? false
        let bound = session.isBound(observation(identity, raw: raw))
        raw["binding_verified"] = bound
        raw["binding_evidence"] = "exclusive-process-window-set"
        return AttachmentSnapshot(identity: identity, bound: bound, detail: raw)
    }

    func expireSourceEvidence() { sourceEvidence.expire() }

    /// Cheap role/identity readback every time; the process/window inventory
    /// behind source_exclusive comes from the bounded evidence cache.
    private func observe(_ identity: OutputBindingIdentity, fresh: Bool) -> [String: Any] {
        var raw = ScreenQuickSplitOutputObserve(identity.display, identity.serial, 0) as? [String: Any] ?? [:]
        let now = ProcessInfo.processInfo.systemUptime
        raw["source_exclusive"] = sourceEvidence.exclusive(window: identity.window, now: now, fresh: fresh) {
            ScreenQuickSplitOutputSourceExclusive(identity.window)
        }
        prefetchSourceEvidence(window: identity.window, now: now)
        return raw
    }

    /// The process and window inventories are thread-safe and take tens of
    /// milliseconds; renew valid evidence off the main thread so steady-state
    /// health checks never block frame delivery. Mutations still verify inline.
    private func prefetchSourceEvidence(window: UInt32, now: Double) {
        guard let token = sourceEvidence.beginPrefetch(window: window, now: now) else { return }
        inventoryQueue.async { [weak self] in
            let result = ScreenQuickSplitOutputSourceExclusive(window)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.sourceEvidence.finishPrefetch(token, window: window, startedAt: now, result: result)
                }
            }
        }
    }

    private func observation(_ identity: OutputBindingIdentity, fresh: Bool = false) -> OutputBindingObservation {
        observation(identity, raw: observe(identity, fresh: fresh))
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
        sourceEvidence.expire()
        let displaySize = CGDisplayBounds(display).size
        let carrierBacking = window.convertToBacking(window.contentView?.bounds ?? .zero).size
        guard displaySize.width >= 100, displaySize.height >= 100,
              carrierBacking == displaySize else {
            throw SplitError("Output attachment requires one exclusive carrier matching the target display size.")
        }
        try await session.attach(identity) {
            let raw = self.observe(identity, fresh: true)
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
        sourceEvidence.expire()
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
