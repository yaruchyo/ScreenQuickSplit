import Foundation

public enum WorkspaceMode: String { case full, split }
public enum SessionPhase: String {
    case idle, preparing, attachmentUnavailable = "attachment-unavailable"
    case ready, switching, recoveryRequired = "recovery-required", releasing
}

public struct SessionObservation {
    public var attached: Bool
    public var topology: WorkspaceMode?
    public var framesReady: Bool
    public var resources: Bool
    public var carrierID: UInt32?
    public var displayIDs: [UInt32]
    public var geometry: Geometry.Resolved?

    public init(attached: Bool, topology: WorkspaceMode?, framesReady: Bool, resources: Bool,
                 carrierID: UInt32?, displayIDs: [UInt32], geometry: Geometry.Resolved? = nil) {
        self.attached = attached; self.topology = topology; self.framesReady = framesReady
        self.resources = resources; self.carrierID = carrierID; self.displayIDs = displayIDs
        self.geometry = geometry
    }

    public func ready(for mode: WorkspaceMode) -> Bool {
        attached && topology == mode && framesReady && carrierID != nil && displayIDs.count == 2
    }
}

public struct SessionOutputOwnershipLost: LocalizedError {
    public init() {}
    public var errorDescription: String? {
        "The output connection changed outside Screen Quick Split. Composition has stopped."
    }
}

/// All mutation is serialized by SessionController, including health invalidation.
/// A backend must throw if its exact carrier-to-physical-output binding is unknown.
@MainActor
public protocol SessionBackend: AnyObject {
    var attachmentAvailable: Bool { get }
    var restoreNativeOnSwitchFailure: Bool { get }
    var requiresFreshRendererAfterRelease: Bool { get }
    /// Synchronous, non-suspending decision scopes only. Never cache across awaits.
    func beginObservationDecision()
    func endObservationDecision()
    func beginPublication()
    /// Must close publication and hide output synchronously, before any await.
    func invalidatePublication()
    func checkOutputOwnership() throws
    func reconcileExternalArrangement() throws -> Bool
    func observe() -> SessionObservation
    func prepare() async throws
    /// Read-only planning. Must not alter windows, topology or capture publication.
    func inspectBefore(_ mode: WorkspaceMode, geometry: Geometry.Resolved?) async throws
    func placeBefore(_ mode: WorkspaceMode, geometry: Geometry.Resolved?) async throws
    func freeze() async throws
    func configure(_ mode: WorkspaceMode, geometry: Geometry.Resolved?) async throws
    func placeAfter(_ mode: WorkspaceMode) async throws
    func publish(_ mode: WorkspaceMode) async throws
    func release() async throws
    func startInputObservation()
    func sampleInput()
    func finishInputObservation() -> [String: Any]
    var windowWarning: String? { get }
}

public extension SessionBackend {
    var restoreNativeOnSwitchFailure: Bool { false }
    var requiresFreshRendererAfterRelease: Bool { false }
    func checkOutputOwnership() throws {}
    func reconcileExternalArrangement() throws -> Bool { true }
    func beginObservationDecision() {}
    func endObservationDecision() {}
    var windowWarning: String? { nil }
}

@MainActor
public final class SessionController {
    let backend: any SessionBackend
    let now: () -> Double
    public private(set) var phase: SessionPhase = .idle
    public private(set) var mode: WorkspaceMode?
    public private(set) var busy = false
    public private(set) var fault: String?
    public private(set) var stage = "idle"
    public private(set) var timing: [String: Any]?
    private var generation = 0
    private var sessionCarrier: UInt32?
    private var sessionDisplays: [UInt32] = []
    private var arrangementRecoveryRequested = false
    private var externalOutputRecovery = false
    public private(set) var rendererRestartRequired = false
    private var recoveryCause: String?
    private var recoveryNotBefore = 0.0
    private var recoveryRetryPending = false

    public func screenParametersChanged() {
        // Only retry cleanup. Reconnection never silently starts composition.
        if phase == .recoveryRequired, backend.restoreNativeOnSwitchFailure {
            recoveryRetryPending = true
            recoveryNotBefore = min(recoveryNotBefore, now() + 0.25)
        }
    }

    private func scheduleRecovery(_ cause: String) {
        guard backend.restoreNativeOnSwitchFailure, backend.observe().resources else { return }
        recoveryCause = recoveryCause ?? cause
        recoveryRetryPending = true
        recoveryNotBefore = now() + 2
    }

    public init(backend: any SessionBackend,
         now: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }) {
        self.backend = backend
        self.now = now
    }

    public var ready: Bool {
        guard phase == .ready else { return false }
        return isReady(backend.observe())
    }

    private func isReady(_ observed: SessionObservation) -> Bool {
        phase == .ready && sameSession(observed) &&
            mode.map { observed.ready(for: $0) } == true
    }

    @discardableResult
    public func healthCheck(reason: String? = nil) -> SessionObservation? {
        guard phase == .ready || phase == .switching || phase == .preparing else { return nil }
        backend.beginObservationDecision()
        defer { backend.endObservationDecision() }
        if phase == .ready, !busy {
            do { try backend.checkOutputOwnership() }
            catch {
                externalOutputRecovery = error is SessionOutputOwnershipLost
                invalidate(error.localizedDescription)
                arrangementRecoveryRequested = backend.restoreNativeOnSwitchFailure
                return nil
            }
        }
        if let reason {
            let wasReady = phase == .ready
            invalidate(reason)
            arrangementRecoveryRequested = wasReady && backend.restoreNativeOnSwitchFailure
            return nil
        }
        if phase == .ready, !busy {
            do {
                // Settings can publish several intermediate layouts. Keep capture
                // alive while the backend waits for a stable, owned source set.
                guard try backend.reconcileExternalArrangement() else { return nil }
            } catch {
                invalidate(error.localizedDescription)
                arrangementRecoveryRequested = backend.restoreNativeOnSwitchFailure
                return nil
            }
        }
        let observed = backend.observe()
        if phase == .ready, let mode, (!observed.ready(for: mode) || !sameSession(observed)) {
            invalidate("Native attachment, source frames, or desktop topology was lost.")
            arrangementRecoveryRequested = backend.restoreNativeOnSwitchFailure
            return backend.observe()
        } else if phase == .switching && !sameSession(observed) {
            invalidate("The native output session changed during the switch.")
            return backend.observe()
        }
        return observed
    }

    public func maintenance() async {
        healthCheck()
        guard !busy, phase == .recoveryRequired,
              arrangementRecoveryRequested || (recoveryRetryPending && now() >= recoveryNotBefore) else { return }
        arrangementRecoveryRequested = false
        recoveryRetryPending = false
        let cause = recoveryCause ?? fault ?? "Display arrangement could not be reconciled."
        recoveryCause = cause
        let external = externalOutputRecovery
        do {
            try await release()
            fault = external ? "\(cause) Native display settings were preserved. Click Prepare to resume composition." :
                "\(cause) Native desktops were restored."
            stage = external ? "native-released-after-output-change" : "native-restored-after-arrangement-failure"
        } catch {
            fault = "\(cause) Restoration needs attention: \(error.localizedDescription)"
            scheduleRecovery(cause)
        }
    }

    private func invalidate(_ message: String) {
        backend.invalidatePublication()
        generation += 1
        phase = .recoveryRequired
        fault = message
        mode = backend.observe().topology
    }

    private func sameSession(_ observed: SessionObservation) -> Bool {
        observed.attached && observed.carrierID == sessionCarrier &&
            observed.displayIDs == sessionDisplays
    }

    private func check(_ token: Int) throws {
        backend.sampleInput()
        guard token == generation, sameSession(backend.observe()) else {
            throw SplitError(fault ?? "Native output attachment is no longer confirmed.")
        }
    }

    public func prepare() async throws {
        guard !busy else { throw SplitError("A native session operation is already in progress.") }
        guard !rendererRestartRequired else {
            throw SplitError("Restart the released renderer before preparing another session.")
        }
        healthCheck()
        if ready { return }
        guard !backend.observe().resources else {
            throw SplitError("Recover or release the retained session before preparing again.")
        }
        // Fail before creating desktops or moving any windows when cold attach is unavailable.
        guard backend.attachmentAvailable else {
            phase = .attachmentUnavailable
            stage = phase.rawValue
            fault = "Automatic native output attachment is unavailable. No desktops or windows were changed."
            throw SplitError(fault!)
        }
        busy = true
        phase = .preparing
        stage = "preparing"
        fault = nil
        recoveryCause = nil
        timing = nil
        generation += 1
        let token = generation
        backend.beginPublication()
        defer { busy = false }
        do {
            try await backend.prepare()
            let observed = backend.observe()
            guard token == generation, observed.ready(for: .full) else {
                throw SplitError("Preparation did not establish a verified full-width native session.")
            }
            sessionCarrier = observed.carrierID
            sessionDisplays = observed.displayIDs
            mode = .full
            phase = .ready
            stage = "ready"
        } catch {
            let failure = error.localizedDescription
            if !backend.observe().resources {
                backend.invalidatePublication()
                phase = .idle; mode = nil; stage = "preparation-declined"
                fault = failure
                throw error
            }
            invalidate(failure)
            // Preparation can have created sources and moved windows before the
            // output provider fails. Roll back under the same operation lock.
            if backend.restoreNativeOnSwitchFailure {
                stage = "rolling-back-preparation"
                do {
                    try await releaseBackend()
                    stage = "native-restored-after-failed-prepare"
                    fault = "\(failure) Native desktops were restored."
                } catch let cleanupError {
                    invalidate("\(failure) Restoration needs attention: \(cleanupError.localizedDescription)")
                    scheduleRecovery(failure)
                }
            }
            throw error
        }
    }

    public func switchMode(_ desired: WorkspaceMode, geometry: Geometry.Resolved? = nil,
                           receivedAt: Double? = nil) async throws {
        guard !busy else { throw SplitError("A native session operation is already in progress.") }
        guard geometry?.valid != false else { throw SplitError("The requested workspace dimensions are invalid.") }
        healthCheck()
        guard ready, let previousMode = mode else { throw SplitError(fault ?? "A verified native session is required.") }
        let start = receivedAt ?? now()
        timing = nil
        if desired == mode && (geometry == nil || backend.observe().geometry == geometry) {
            fault = nil; stage = "ready"
            timing = ["requested_mode": desired.rawValue, "no_op": true,
                      "helper_total_ms": (now() - start) * 1000,
                      "physical_output_verified": false]
            return
        }
        busy = true
        phase = .switching
        fault = nil
        let token = generation
        enum Progress { case inspection, windowChanges, displayChanges }
        var progress = Progress.inspection
        var marks: [[String: Any]] = []
        backend.startInputObservation()
        defer { busy = false }
        func mark(_ name: String) {
            stage = name
            backend.sampleInput()
            marks.append(["stage": name, "elapsed_ms": (now() - start) * 1000])
        }
        do {
            try check(token)
            mark("inspecting-windows")
            try await backend.inspectBefore(desired, geometry: geometry)
            try check(token)
            progress = .windowChanges // Set before the first possible AX setter.
            mark("placing-before-topology")
            try await backend.placeBefore(desired, geometry: geometry)
            try check(token)
            progress = .displayChanges
            mark("freezing-carrier")
            try await backend.freeze()
            try check(token)
            // Old streams keep their lease throughout read-only inspection. Only
            // rotate publication after they are frozen and retirement is known.
            backend.beginPublication()
            mark("configuring-retained-displays")
            try await backend.configure(desired, geometry: geometry)
            try check(token)
            guard backend.observe().topology == desired,
                  geometry == nil || backend.observe().geometry == geometry else {
                throw SplitError("The requested usable-desktop topology was not observed.")
            }
            mark("restoring-window-placement")
            try await backend.placeAfter(desired)
            try check(token)
            mark("waiting-for-fresh-composite")
            try await backend.publish(desired)
            try check(token)
            guard backend.observe().ready(for: desired),
                  geometry == nil || backend.observe().geometry == geometry else {
                throw SplitError("Fresh correctly sized frames and native attachment were not confirmed.")
            }
            mode = desired
            phase = .ready
            mark("carrier-frame-submitted")
            timing = ["requested_mode": desired.rawValue, "success": true,
                      "helper_total_ms": (now() - start) * 1000, "stages": marks,
                      "input_observation": backend.finishInputObservation(),
                      "physical_output_verified": false,
                      "measurement_end": "carrier-frame-submitted"]
            stage = "ready"
        } catch {
            let failedStage = stage
            timing = ["requested_mode": desired.rawValue, "success": false,
                      "failed_stage": failedStage, "helper_total_ms": (now() - start) * 1000,
                      "stages": marks, "input_observation": backend.finishInputObservation(),
                       "physical_output_verified": false]
            if progress == .inspection, token == generation, phase == .switching {
                var canPreserve = false
                do {
                    try backend.checkOutputOwnership()
                    let observed = backend.observe()
                    canPreserve = sameSession(observed) && observed.ready(for: previousMode)
                } catch { /* Lost output still requires recovery. */ }
                if canPreserve {
                    phase = .ready; mode = previousMode; stage = "switch-declined"
                    fault = "\(error.localizedDescription) Kept the current \(previousMode.rawValue) workspace."
                    timing?["session_preserved"] = true
                    throw error
                }
            }
            invalidate(error.localizedDescription)
            // Capture is deliberately frozen before a topology transition.
            // Preserve its failure evidence, then use the verified release path to
            // recover the physical desktop instead of leaving a stale panel image.
            if backend.restoreNativeOnSwitchFailure {
                let originalFailure = error.localizedDescription
                stage = "restoring-native-after-failed-switch"
                do {
                    try await releaseBackend()
                    stage = "native-restored-after-failed-switch"
                    fault = "\(originalFailure) Native desktops were restored."
                    timing?["native_desktops_restored"] = true
                } catch let recoveryError {
                    invalidate("\(originalFailure) Restoration needs attention: \(recoveryError.localizedDescription)")
                    scheduleRecovery(originalFailure)
                    timing?["native_desktops_restored"] = false
                    timing?["restoration_error"] = recoveryError.localizedDescription
                }
            }
            throw error
        }
    }

    public func release() async throws {
        guard !busy else { throw SplitError("Wait for the current session operation to finish.") }
        busy = true
        arrangementRecoveryRequested = false
        phase = .releasing
        stage = "releasing"
        defer { busy = false }
        do {
            try await releaseBackend()
            stage = "idle"
            fault = nil
            timing = nil
        } catch {
            invalidate(error.localizedDescription)
            scheduleRecovery(error.localizedDescription)
            throw error
        }
    }

    /// One verified cleanup boundary for explicit release, maintenance and rollback.
    /// The restart flag is latched for this process, including repeated idle status.
    private func releaseBackend() async throws {
        backend.invalidatePublication()
        let hadResources = backend.observe().resources
        try await backend.release()
        guard !backend.observe().resources else { throw SplitError("Session resources remain allocated.") }
        rendererRestartRequired = rendererRestartRequired ||
            (hadResources && backend.requiresFreshRendererAfterRelease)
        mode = nil; sessionCarrier = nil; sessionDisplays = []
        phase = .idle
        externalOutputRecovery = false
        recoveryCause = nil; recoveryRetryPending = false
    }

    public func status() -> [String: Any] {
        backend.beginObservationDecision()
        defer { backend.endObservationDecision() }
        // Status is a snapshot, not another maintenance trigger. Readiness still
        // requires fresh binding/topology evidence; the health loop owns recovery.
        let observed = backend.observe()
        let verified = isReady(observed)
        return ["protocol": 1, "backend": "native-session", "phase": phase.rawValue,
                "stage": stage, "busy": busy, "ready": verified,
                "mode": verified ? (mode?.rawValue ?? "unknown") : "unknown",
                "observed_mode": observed.topology?.rawValue ?? "unknown",
                "attachment": observed.attached ? "attached" : "unavailable",
                "attachment_available": backend.attachmentAvailable,
                "resources_retained": observed.resources, "frames_ready": observed.framesReady,
                "renderer_restart_required": rendererRestartRequired,
                "carrier_id": observed.carrierID as Any? ?? NSNull(),
                "virtual_ids": observed.displayIDs,
                "fault": fault as Any? ?? NSNull(),
                "switch_timing": timing as Any? ?? NSNull(),
                "physical_output_verified": false,
                "message": fault ?? (verified ? backend.windowWarning ?? "Native session ready." : "Native attachment is not established.")]
    }
}
