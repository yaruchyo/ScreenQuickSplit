import AppKit
import SessionCore
import OutputBridge

/// Build-pinned implementation of the process-name output route.
/// Name matching is constrained by process/window inventory; no server-issued
/// exact-window token or physical-output confirmation is claimed.
@MainActor
final class ProcessNameOutputAttachment: NativeOutputAttachment {
    let preflight: [String: Any]
    private var state = OutputAttachmentState()
    private weak var carrier: NSWindow?
    private var attachPreflight: [String: Any] = [:]

    init() { preflight = ScreenQuickSplitOutputPreflight() as? [String: Any] ?? [:] }
    var available: Bool { preflight["available"] as? Bool == true }
    var cleanupPending: Bool { state.cleanupPending }
    let restoreNativeOnSwitchFailure = true
    let requiresFreshRendererAfterRelease = true

    func snapshot() -> AttachmentSnapshot {
        guard let identity = state.identity else {
            return AttachmentSnapshot(identity: nil, bound: false, detail:
                ["cleanup_pending": state.cleanupPending, "last_attach_preflight": attachPreflight])
        }
        var result = ScreenQuickSplitOutputObserve(identity.display, identity.serial, identity.window) as? [String: Any] ?? [:]
        result["cleanup_pending"] = state.cleanupPending
        result["window_visible"] = carrier?.isVisible ?? false
        let bound = state.isBound(observation(identity, raw: result))
        result["binding_verified"] = bound
        return AttachmentSnapshot(identity: identity, bound: bound, detail: result)
    }

    private func observation(_ identity: OutputBindingIdentity) -> OutputBindingObservation {
        let raw = ScreenQuickSplitOutputObserve(identity.display, identity.serial, identity.window) as? [String: Any] ?? [:]
        return observation(identity, raw: raw)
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
            isDesktop: raw["desktop"] as? Bool == true)
    }

    func attach(window: NSWindow, to display: CGDirectDisplayID) async throws {
        let interval = RendererTrace.begin("AttachOutput")
        defer { RendererTrace.end("AttachOutput", interval) }
        guard available else { throw SplitError(preflight["error"] as? String ?? "Output ABI unavailable.") }
        let identity = OutputBindingIdentity(display: display, serial: CGDisplaySerialNumber(display),
                                             window: UInt32(window.windowNumber), pid: getpid())
        carrier = window
        guard CGDisplayBounds(display).size == CGSize(width: 3440, height: 1440),
              window.convertToBacking(window.contentView?.bounds ?? .zero).size ==
                CGSize(width: 3440, height: 1440) else {
            throw SplitError("Output attachment requires one exclusive carrier and the full-width extended TV-role Dell.")
        }
        // An earlier release can precede WindowServer/MonitorPanel's inventory
        // refresh. Wait for the exact precondition without claiming success from a
        // stale false/unknown getter or invoking any role/binding setter yet.
        let preflightFailure = "Output attachment preflight failed: the Dell must be extended and " +
            "the renderer must own exactly one eligible carrier window."
        try await wait(failure: preflightFailure) {
            let raw = ScreenQuickSplitOutputObserve(display, identity.serial, identity.window) as? [String: Any] ?? [:]
            let before = self.observation(identity, raw: raw)
            self.attachPreflight = raw
            self.attachPreflight["window_visible"] = window.isVisible
            return before.restored && before.sourceIsExclusive && raw["tv"] as? Bool == true
        }
        try state.begin(identity)
        state.attemptingRole()
        guard ScreenQuickSplitOutputSetIndependent(display, true) == 0 else {
            throw SplitError("Independent-output transaction failed; release is required.")
        }
        try await wait {
            let current = self.observation(identity)
            return current.identityMatches && current.independent == true && !current.isDesktop
        }
        guard observation(identity).sourceIsExclusive else {
            throw SplitError("Renderer source set changed before binding; release is required.")
        }
        state.attemptingName()
        guard ScreenQuickSplitOutputSelectOwnProcess(display, true) else { throw SplitError("No output connection.") }
        state.attemptingPresentation()
        guard ScreenQuickSplitOutputSetPresentation(display, true) == 0 else {
            throw SplitError("Output enable failed; cleanup remains pending.")
        }
        try await wait { self.observation(identity).bound }
        try state.confirmAttach(observation(identity))
    }

    func isBound(window: NSWindow, to display: CGDirectDisplayID) -> Bool {
        guard let identity = state.identity, identity.display == display,
              identity.window == UInt32(window.windowNumber), window === carrier else { return false }
        return state.isBound(observation(identity))
    }

    func detach(window: NSWindow, from display: CGDirectDisplayID) async throws {
        let interval = RendererTrace.begin("DetachOutput")
        defer { RendererTrace.end("DetachOutput", interval) }
        guard let identity = state.identity else { return }
        guard identity.display == display, window === carrier,
              observation(identity).identityMatches else {
            throw SplitError("Original Dell identity unavailable; attachment cleanup is retained.")
        }
        // Do not require a healthy source set for cleanup of the owned destination.
        if state.presentationMayBeChanged {
            let status = ScreenQuickSplitOutputSetPresentation(display, false)
            guard status == 0 else { throw SplitError("Output disable failed; retry release.") }
            try await wait { self.observation(identity).presentation == false }
            try state.presentationDisabled(status: status, readback: observation(identity).presentation)
        }
        if state.nameMayBeChanged {
            guard ScreenQuickSplitOutputSelectOwnProcess(display, false) else { throw SplitError("Cannot clear output source.") }
            state.nameCleared()
        }
        if state.roleMayBeChanged {
            let status = ScreenQuickSplitOutputSetIndependent(display, false)
            guard status == 0 else { throw SplitError("Extended-role restore failed; retry release.") }
            try await wait { self.observation(identity).restored }
            try state.roleRestored(status: status, observed: observation(identity))
        }
        try state.finishRelease(observation(identity))
        carrier = nil
    }

    func relinquish(window: NSWindow, from display: CGDirectDisplayID) async throws {
        guard let identity = state.identity else { return }
        guard identity.display == display, window === carrier else {
            throw SplitError("Original output owner is unavailable; cleanup remains pending.")
        }
        try await wait(failure: "External output handoff is not yet verified. Finish the display change, then Release.") {
            self.observation(identity).relinquished
        }
        // Control Center already ended our output role. Clear only the old source
        // selector; do not set the display's presentation, mirror or extended role.
        if state.nameMayBeChanged {
            guard ScreenQuickSplitOutputSelectOwnProcess(display, false) else {
                throw SplitError("Cannot clear the old output source; retry Release.")
            }
            state.nameCleared()
        }
        try state.finishExternalRelease(observation(identity))
        carrier = nil
    }

    func destinationRemoved(window: NSWindow, from display: CGDirectDisplayID) throws {
        guard state.identity != nil else { carrier = nil; return }
        guard window === carrier else { throw SplitError("Removed destination carrier identity changed.") }
        try state.destinationRemoved(display)
        carrier = nil
    }

    private func wait(failure: String = "Output readback did not settle; cleanup remains pending.",
                      _ check: () -> Bool) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 4
        repeat {
            if check() { return }
            try await Task.sleep(nanoseconds: 25_000_000)
        } while ProcessInfo.processInfo.systemUptime < deadline
        throw SplitError(failure)
    }
}
