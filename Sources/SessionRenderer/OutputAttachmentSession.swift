import Foundation
import SessionCore

/// Native effects are supplied by the adapter. Tests execute this same lifecycle
/// with deterministic readbacks, without windows, permissions or display setters.
@MainActor
struct OutputAttachmentEffects {
    var observe: (OutputBindingIdentity) -> OutputBindingObservation
    var setIndependent: (UInt32, Bool) -> Int32
    var selectSource: (UInt32, Bool) -> Bool
    var setPresentation: (UInt32, Bool) -> Int32
    var pause: () async throws -> Void = { try await Task.sleep(nanoseconds: 25_000_000) }
    var now: () -> Double = { ProcessInfo.processInfo.systemUptime }
}

/// Owns one attachment operation and its inverse. Publication has a separate
/// lifetime: closing capture must never erase authority to clean up this lease.
@MainActor
final class OutputAttachmentSession {
    private(set) var state = OutputAttachmentState()
    private let effects: OutputAttachmentEffects
    private var generation: UInt64 = 0
    private var leaseGeneration: UInt64?
    private var pendingDisplay: UInt32?

    init(effects: OutputAttachmentEffects) { self.effects = effects }

    func invalidateDestination(_ display: UInt32) {
        if pendingDisplay == display || state.identity?.display == display { generation &+= 1 }
    }

    func isBound(_ observed: OutputBindingObservation) -> Bool {
        leaseGeneration == generation && state.isBound(observed)
    }

    private func requireGeneration(_ token: UInt64) throws {
        guard token == generation else {
            throw SplitError("Output destination changed; cleanup is retained.")
        }
    }

    private func observeCurrent(_ identity: OutputBindingIdentity) throws -> OutputBindingObservation {
        guard state.identity == identity, let leaseGeneration else {
            throw SplitError("Original output lease is unavailable; cleanup is retained.")
        }
        try requireGeneration(leaseGeneration)
        let current = effects.observe(identity)
        guard current.identityMatches else {
            throw SplitError("Original display identity unavailable; cleanup is retained.")
        }
        return current
    }

    func attach(_ identity: OutputBindingIdentity, preflight: () throws -> Bool) async throws {
        guard state.identity == nil, pendingDisplay == nil else {
            throw SplitError("Release the previous output before attaching another.")
        }
        let token = generation
        pendingDisplay = identity.display
        defer { pendingDisplay = nil }
        try await wait {
            try self.requireGeneration(token)
            return try preflight()
        }
        try requireGeneration(token)
        try state.begin(identity)
        leaseGeneration = token
        state.attemptingRole()
        guard effects.setIndependent(identity.display, true) == 0 else {
            throw SplitError("Independent-output transaction failed; release is required.")
        }
        try await wait {
            let current = try self.observeCurrent(identity)
            return current.independent == true && !current.isDesktop
        }
        guard try observeCurrent(identity).sourceIsExclusive else {
            throw SplitError("Renderer source set changed before binding; release is required.")
        }
        state.attemptingName()
        guard effects.selectSource(identity.display, true) else { throw SplitError("No output connection.") }
        _ = try observeCurrent(identity)
        state.attemptingPresentation()
        guard effects.setPresentation(identity.display, true) == 0 else {
            throw SplitError("Output enable failed; cleanup remains pending.")
        }
        try await wait { try self.observeCurrent(identity).bound }
        try state.confirmAttach(observeCurrent(identity))
    }

    /// The caller's external-change hint applies only before our inverse starts.
    /// Retrying an owned inverse must not reinterpret its own readbacks as takeover.
    func release(preservingNative: Bool) async throws {
        guard let identity = state.identity else { return }
        let current = try observeCurrent(identity)
        if state.cleanupContext == .preserveNative ||
            (state.cleanupContext == .notStarted && preservingNative) {
            try await wait { try self.observeCurrent(identity).relinquished }
            try finishHandoff(identity)
            return
        }
        try state.beginCleanup()
        if current.relinquished {
            // An uncertain previous inverse and a native handoff can be
            // indistinguishable. Preserve current native settings in either case.
            try finishHandoff(identity)
            return
        }
        if state.presentationMayBeChanged {
            let status = effects.setPresentation(identity.display, false)
            guard status == 0 else { throw SplitError("Output disable failed; retry release.") }
            try await wait { try self.observeCurrent(identity).presentation == false }
            try state.presentationDisabled(status: status, readback: observeCurrent(identity).presentation)
        }
        if try observeCurrent(identity).relinquished {
            try finishHandoff(identity)
            return
        }
        if state.nameMayBeChanged {
            guard effects.selectSource(identity.display, false) else {
                throw SplitError("Cannot clear output source; retry release.")
            }
            // This void-like API confirms submission only. Keep retry intent
            // until the complete inverse settles; no source-effect getter exists.
        }
        _ = try observeCurrent(identity)
        if state.roleMayBeChanged {
            let status = effects.setIndependent(identity.display, false)
            guard status == 0 else { throw SplitError("Extended-role restore failed; retry release.") }
            try await wait {
                let observed = try self.observeCurrent(identity)
                // Native mirroring during this wait must not be overwritten by
                // either another inverse or the backend's saved-layout restore.
                return observed.restored || (observed.relinquished && observed.isMirrored)
            }
            let observed = try observeCurrent(identity)
            if !observed.restored {
                try finishHandoff(identity)
                return
            }
            state.nameCleared()
            try state.roleRestored(status: status, observed: observed)
        }
        try state.finishRelease(observeCurrent(identity))
    }

    private func finishHandoff(_ identity: OutputBindingIdentity) throws {
        try state.preserveNativeSettings(observeCurrent(identity))
        if state.nameMayBeChanged {
            guard effects.selectSource(identity.display, false) else {
                throw SplitError("Cannot clear the old output source; retry release.")
            }
        }
        try state.finishExternalRelease(observeCurrent(identity))
    }

    func destinationRemoved(_ display: UInt32) throws {
        if state.identity != nil { try state.destinationRemoved(display) }
    }

    private func wait(_ check: () throws -> Bool) async throws {
        let deadline = effects.now() + 4
        repeat {
            if try check() { return }
            try await effects.pause()
        } while effects.now() < deadline
        throw SplitError("Output readback did not settle; cleanup remains pending.")
    }
}
