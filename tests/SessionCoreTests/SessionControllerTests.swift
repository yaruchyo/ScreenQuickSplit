import XCTest
@testable import SessionCore

@MainActor
final class FakeSessionBackend: SessionBackend {
    var attachmentAvailable = true
    var restoreNativeOnSwitchFailure = false
    var requiresFreshRendererAfterRelease = false
    var observation = SessionObservation(attached: false, topology: nil, framesReady: false,
                                         resources: false, carrierID: nil, displayIDs: [])
    let gate = PublicationGate()
    var calls: [String] = []
    var failing: String?
    var pauseConfigure = false
    var configured: CheckedContinuation<Void, Never>?
    var pausePublish = false
    var publishing: CheckedContinuation<Void, Never>?
    var visible = false
    var stalePublish = false
    var staleGeometry = false
    var clock = 10.0
    var inputFinished = 0
    var arrangementSettling = false
    var needsArrangementPublication = false
    func pauseForArrangement() {
        invalidatePublication()
        observation.framesReady = false
        needsArrangementPublication = true
        arrangementSettling = true
    }
    var arrangementFailure = false
    var reconcileCalls = 0
    var outputLost = false
    var failAfterCreatingSources = false
    var pauseRelease = false
    var releasing: CheckedContinuation<Void, Never>?
    var observations = 0
    var invalidations = 0
    var pauseInspection = false
    var inspecting: CheckedContinuation<Void, Never>?
    var windowWarning: String?
    var pausePrepare = false
    var preparing: CheckedContinuation<Void, Never>?
    var prepareHasResources = true

    func beginPublication() { gate.open() }
    func invalidatePublication() { gate.invalidate(); visible = false; invalidations += 1 }
    func checkOutputOwnership() throws { if outputLost { throw SessionOutputOwnershipLost() } }
    func reconcileExternalArrangement() throws -> Bool {
        reconcileCalls += 1
        if arrangementFailure { throw SplitError("External arrangement could not be adopted") }
        return !arrangementSettling
    }
    func observe() -> SessionObservation { observations += 1; return observation }
    func step(_ name: String) throws {
        calls.append(name); clock += 0.1
        if name == failing { throw SplitError("injected \(name) failure") }
    }
    func prepare(_ initialMode: WorkspaceMode) async throws {
        try step("prepare")
        if pausePrepare {
            observation.resources = prepareHasResources
            let lease = try XCTUnwrap(gate.lease)
            await withCheckedContinuation { preparing = $0 }
            try gate.require(lease)
        }
        observation = SessionObservation(attached: true, topology: initialMode, framesReady: true,
                                         resources: true, carrierID: 123, displayIDs: [40, 41])
        if failAfterCreatingSources {
            observation.attached = false
            throw SplitError("source_exclusive=false during attach preflight")
        }
    }
    func placeBefore(_ mode: WorkspaceMode, geometry: Geometry.Resolved?) async throws { try step("place-before") }
    func inspectBefore(_ mode: WorkspaceMode, geometry: Geometry.Resolved?) async throws {
        if pauseInspection { await withCheckedContinuation { inspecting = $0 } }
        try step("inspect")
    }
    func freeze() async throws { try step("freeze"); observation.framesReady = false }
    func configure(_ mode: WorkspaceMode, geometry: Geometry.Resolved?) async throws {
        try step("configure")
        if pauseConfigure { await withCheckedContinuation { configured = $0 } }
        observation.topology = mode
        if let geometry, !staleGeometry { observation.geometry = geometry }
    }
    func placeAfter(_ mode: WorkspaceMode) async throws { try step("place-after") }
    func publish(_ mode: WorkspaceMode) async throws {
        try step("publish")
        let lease = try XCTUnwrap(gate.lease)
        if pausePublish { await withCheckedContinuation { publishing = $0 } }
        try gate.require(lease)
        needsArrangementPublication = false
        visible = true; observation.framesReady = !stalePublish
    }
    func release() async throws {
        try step("release")
        if pauseRelease { await withCheckedContinuation { releasing = $0 } }
        observation.resources = false; observation.attached = false
        observation.carrierID = nil; observation.displayIDs = []; observation.topology = nil
    }
    func startInputObservation() { calls.append("observe-input") }
    func sampleInput() {}
    func finishInputObservation() -> [String: Any] { inputFinished += 1; return ["samples": 3] }
}

@MainActor
final class SessionControllerTests: XCTestCase {
    private func rejects(_ operation: () async throws -> Void,
                         file: StaticString = #filePath, line: UInt = #line) async {
        do { try await operation(); XCTFail("Expected rejection", file: file, line: line) } catch {}
    }

    func testPrepareDirectlyIntoSplitAndRelease() async throws {
        let backend = FakeSessionBackend()
        let controller = SessionController(backend: backend)
        try await controller.prepare(.split)
        XCTAssertTrue(controller.ready)
        XCTAssertEqual(controller.mode, .split)
        try await controller.prepare(.split)
        await rejects { try await controller.prepare(.full) }
        XCTAssertEqual(controller.mode, .split)
        XCTAssertTrue(controller.ready)
        XCTAssertEqual(backend.calls, ["prepare"])
        try await controller.release()
        XCTAssertFalse(backend.observation.resources)
        XCTAssertEqual(controller.phase, .idle)
    }

    func testBuildGuardRefusesBeforeAllocating() async {
        let backend = FakeSessionBackend(); backend.attachmentAvailable = false
        let controller = SessionController(backend: backend)
        await rejects { try await controller.prepare() }
        XCTAssertTrue(backend.calls.isEmpty)
        XCTAssertEqual(controller.phase, .attachmentUnavailable)
        XCTAssertFalse(controller.ready)
        XCTAssertEqual(controller.status()["mode"] as? String, "unknown")
    }

    func testRetainedIdentitySequenceTimingAndNoOp() async throws {
        let backend = FakeSessionBackend()
        let controller = SessionController(backend: backend, now: { backend.clock })
        try await controller.prepare()
        let carrier = backend.observation.carrierID, ids = backend.observation.displayIDs
        try await controller.switchMode(.split, receivedAt: backend.clock - 0.25)
        XCTAssertTrue(controller.ready)
        XCTAssertEqual(controller.mode, .split)
        XCTAssertEqual(backend.calls, ["prepare", "observe-input", "inspect", "place-before", "freeze",
                                       "configure", "place-after", "publish"])
        XCTAssertEqual(try XCTUnwrap(controller.timing?["helper_total_ms"] as? Double), 850, accuracy: 0.01)
        XCTAssertEqual(controller.timing?["physical_output_verified"] as? Bool, false)
        try await controller.switchMode(.full)
        XCTAssertEqual(backend.observation.carrierID, carrier)
        XCTAssertEqual(backend.observation.displayIDs, ids)
        let calls = backend.calls
        try await controller.switchMode(.full)
        XCTAssertEqual(backend.calls, calls)
        XCTAssertEqual(controller.timing?["no_op"] as? Bool, true)
    }

    func testSameModeResizeRunsTransitionAndIdenticalGeometryIsNoOp() async throws {
        let backend = FakeSessionBackend(), geo = Geometry.Resolved(totalWidth: 3440, totalHeight: 1440, presentationWidth: 1720)
        let controller = SessionController(backend: backend)
        try await controller.prepare(); try await controller.switchMode(.split)
        backend.calls = []
        try await controller.switchMode(.split, geometry: geo)
        XCTAssertTrue(backend.calls.contains("configure"))
        XCTAssertEqual(backend.observation.geometry, geo)
        XCTAssertTrue(controller.ready)
        let count = backend.calls.count
        try await controller.switchMode(.split, geometry: geo)
        XCTAssertEqual(backend.calls.count, count)
    }

    func testSameModeCannotSucceedWithOldGeometry() async throws {
        let backend = FakeSessionBackend(), controller: SessionController
        controller = SessionController(backend: backend)
        try await controller.prepare(); try await controller.switchMode(.split)
        backend.staleGeometry = true
        await rejects { try await controller.switchMode(.split,
            geometry: Geometry.Resolved(totalWidth: 3440, totalHeight: 1440, presentationWidth: 1720)) }
        XCTAssertFalse(controller.ready)
        XCTAssertEqual(controller.phase, .recoveryRequired)
    }

    func testSelectingCurrentLayoutClearsPreviousDeclinedResize() async throws {
        let backend = FakeSessionBackend(), controller: SessionController
        controller = SessionController(backend: backend)
        try await controller.prepare(); try await controller.switchMode(.split)
        backend.failing = "inspect"
        await rejects { try await controller.switchMode(.split,
            geometry: Geometry.Resolved(totalWidth: 3440, totalHeight: 1440, presentationWidth: 1720)) }
        XCTAssertTrue(controller.ready)
        XCTAssertNotNil(controller.fault)
        backend.failing = nil
        try await controller.switchMode(.split)
        XCTAssertNil(controller.fault)
        XCTAssertEqual(controller.stage, "ready")
    }

    func testEveryFailureBoundaryInvalidatesAndRetains() async throws {
        for stage in ["place-before", "freeze", "configure", "place-after", "publish"] {
            let backend = FakeSessionBackend()
            // Use one backend per case; a failure must never be hidden by another test's cleanup.
            let session = SessionController(backend: backend)
            try await session.prepare(); backend.failing = stage
            await rejects { try await session.switchMode(.split) }
            XCTAssertEqual(session.phase, .recoveryRequired, stage)
            XCTAssertFalse(session.ready); XCTAssertFalse(session.busy)
            XCTAssertTrue(backend.observation.resources)
            XCTAssertFalse(backend.calls.contains("release"))
            XCTAssertEqual(backend.inputFinished, 1)
            XCTAssertNil(backend.gate.lease)
        }
    }

    func testInspectionFailureKeepsLiveLeaseAndAllowsRetry() async throws {
        let backend = FakeSessionBackend()
        backend.restoreNativeOnSwitchFailure = true
        let controller = SessionController(backend: backend)
        try await controller.prepare()
        try await controller.switchMode(.split)
        let lease = try XCTUnwrap(backend.gate.lease)
        backend.calls = []; backend.failing = "inspect"; backend.pauseInspection = true
        let task = Task { try await controller.switchMode(.full) }
        while backend.inspecting == nil { await Task.yield() }
        XCTAssertTrue(backend.gate.permits(lease))
        XCTAssertTrue(backend.visible)
        backend.inspecting?.resume()
        await rejects { try await task.value }
        XCTAssertTrue(controller.ready); XCTAssertEqual(controller.mode, .split)
        XCTAssertTrue(backend.visible); XCTAssertTrue(backend.gate.permits(lease))
        XCTAssertFalse(backend.calls.contains("place-before"))
        XCTAssertFalse(backend.calls.contains("release"))
        XCTAssertEqual(controller.timing?["session_preserved"] as? Bool, true)
        backend.pauseInspection = false; backend.failing = nil
        backend.windowWarning = "Workspace ready. Optional position not restored."
        try await controller.switchMode(.full)
        XCTAssertTrue(controller.ready); XCTAssertNil(controller.fault)
        XCTAssertEqual(controller.status()["message"] as? String, backend.windowWarning)
    }

    func testOutputLossDuringInspectionNeverPreservesSession() async throws {
        let backend = FakeSessionBackend(), controller: SessionController
        controller = SessionController(backend: backend)
        try await controller.prepare()
        backend.pauseInspection = true; backend.failing = "inspect"
        let task = Task { try await controller.switchMode(.split) }
        while backend.inspecting == nil { await Task.yield() }
        controller.healthCheck(reason: "capture lost during inspection")
        backend.inspecting?.resume()
        await rejects { try await task.value }
        XCTAssertFalse(controller.ready); XCTAssertNil(backend.gate.lease)
        XCTAssertEqual(controller.phase, .recoveryRequired)
    }

    func testFailedPreparationWithoutResourcesDoesNotAttemptRecovery() async {
        let backend = FakeSessionBackend(); backend.restoreNativeOnSwitchFailure = true
        backend.failing = "prepare"
        let controller = SessionController(backend: backend)
        await rejects { try await controller.prepare() }
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertFalse(backend.calls.contains("release"))
        XCTAssertFalse(controller.rendererRestartRequired)
    }

    func testInvalidationDuringConfigureRejectsCompletion() async throws {
        let backend = FakeSessionBackend(), controller: SessionController
        controller = SessionController(backend: backend)
        try await controller.prepare(); backend.pauseConfigure = true
        let task = Task { try await controller.switchMode(.split) }
        while backend.configured == nil { await Task.yield() }
        await rejects { try await controller.release() }
        backend.observation.attached = false
        controller.healthCheck()
        XCTAssertNil(backend.gate.lease)
        backend.configured?.resume()
        await rejects { try await task.value }
        XCTAssertFalse(backend.calls.contains("publish"))
        XCTAssertEqual(controller.phase, .recoveryRequired)
    }

    func testInvalidationInsidePublishCannotUnhide() async throws {
        let backend = FakeSessionBackend()
        let controller = SessionController(backend: backend)
        try await controller.prepare(); backend.pausePublish = true
        let task = Task { try await controller.switchMode(.split) }
        while backend.publishing == nil { await Task.yield() }
        controller.healthCheck(reason: "sleep during first-frame wait")
        XCTAssertNil(backend.gate.lease)
        XCTAssertFalse(backend.visible)
        backend.publishing?.resume()
        await rejects { try await task.value }
        XCTAssertFalse(backend.visible)
        XCTAssertEqual(controller.phase, .recoveryRequired)
    }

    func testCarrierReplacementAndIncompleteFramesFailClosed() async throws {
        let backend = FakeSessionBackend(), controller: SessionController
        controller = SessionController(backend: backend)
        try await controller.prepare()
        backend.observation.carrierID = 456; controller.healthCheck()
        XCTAssertEqual(controller.phase, .recoveryRequired)
        XCTAssertFalse(controller.ready)
        let stale = FakeSessionBackend(), session: SessionController
        session = SessionController(backend: stale)
        try await session.prepare(); stale.stalePublish = true
        await rejects { try await session.switchMode(.split) }
        XCTAssertFalse(session.ready)
        stale.failing = "release"
        await rejects { try await session.release() }
        XCTAssertTrue(stale.observation.resources)
        stale.failing = nil; try await session.release()
        XCTAssertEqual(session.phase, .idle)
        XCTAssertFalse(stale.observation.resources)
    }

    func testSwitchRollbackPreservesOriginalFailureAndCleanupObligation() async throws {
        for stopFails in [false, true] {
            let backend = FakeSessionBackend(); backend.restoreNativeOnSwitchFailure = true
            let controller = SessionController(backend: backend)
            try await controller.prepare()
            if stopFails { backend.stalePublish = true; backend.failing = "release" }
            else { backend.failing = "configure" }
            await rejects { try await controller.switchMode(.split) }
            XCTAssertEqual(backend.calls.last, "release")
            XCTAssertEqual(controller.phase, stopFails ? .recoveryRequired : .idle)
            XCTAssertEqual(backend.observation.resources, stopFails)
            XCTAssertEqual(controller.timing?["native_desktops_restored"] as? Bool, !stopFails)
            XCTAssertTrue(controller.fault?.contains(stopFails ? "Fresh correctly sized frames" : "injected configure failure") == true)
            if stopFails { XCTAssertTrue(controller.fault?.contains("injected release failure") == true) }
        }
    }

    func testSettingsDebounceAndNativeRestore() async throws {
        let backend = FakeSessionBackend(); backend.restoreNativeOnSwitchFailure = true
        let controller = SessionController(backend: backend)
        try await controller.prepare()
        backend.arrangementSettling = true; backend.observation.attached = false
        controller.healthCheck()
        XCTAssertEqual(controller.phase, .ready)
        backend.arrangementSettling = false; backend.observation.attached = true
        await controller.maintenance()
        XCTAssertTrue(controller.ready); XCTAssertFalse(backend.calls.contains("freeze"))
        backend.arrangementFailure = true
        await controller.maintenance()
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertTrue(controller.fault?.contains("Native desktops were restored") == true)
    }

    func testExternalMoveWaitsForStableLayoutThenPublishesFreshFrames() async throws {
        let backend = FakeSessionBackend()
        let controller = SessionController(backend: backend)
        try await controller.prepare()
        try await controller.switchMode(.split)
        let oldLease = try XCTUnwrap(backend.gate.lease)
        backend.calls.removeAll()
        backend.pauseForArrangement()
        await controller.maintenance()
        XCTAssertFalse(controller.ready)
        XCTAssertFalse(backend.visible)
        XCTAssertTrue(backend.calls.isEmpty)
        backend.arrangementSettling = false
        await controller.maintenance()
        await controller.maintenance()
        XCTAssertEqual(backend.calls, ["publish"])
        XCTAssertFalse(backend.gate.permits(oldLease))
        XCTAssertTrue(controller.ready)
        XCTAssertTrue(backend.visible)
        XCTAssertEqual(controller.mode, .split)
    }

    func testArrangementRejectsMissingFramesOrReplacedSource() async throws {
        for replaced in [false, true] {
            let backend = FakeSessionBackend(); backend.restoreNativeOnSwitchFailure = true
            let controller = SessionController(backend: backend)
            try await controller.prepare()
            try await controller.switchMode(.split)
            backend.calls.removeAll()
            backend.pauseForArrangement()
            backend.arrangementSettling = false
            if replaced { backend.observation.displayIDs = [40, 42] }
            else { backend.stalePublish = true }
            await controller.maintenance()
            XCTAssertEqual(backend.calls, replaced ? ["release"] : ["publish", "release"])
            XCTAssertFalse(backend.visible)
            XCTAssertEqual(controller.phase, .idle)
        }
    }

    func testRemovalDuringArrangementCannotReopenOutput() async throws {
        let backend = FakeSessionBackend(); backend.restoreNativeOnSwitchFailure = true
        let controller = SessionController(backend: backend)
        try await controller.prepare()
        try await controller.switchMode(.split)
        backend.pauseForArrangement()
        backend.arrangementSettling = false
        backend.pausePublish = true
        let refresh = Task { await controller.maintenance() }
        while backend.publishing == nil { await Task.yield() }
        XCTAssertTrue(controller.busy)
        XCTAssertFalse(controller.ready)
        controller.destinationRemoved()
        backend.publishing?.resume()
        await refresh.value
        XCTAssertFalse(backend.visible)
        XCTAssertEqual(controller.endReason, .displayDisconnected)
        XCTAssertEqual(controller.phase, .idle)
    }

    func testControlCenterHandoffOutranksArrangementAndRequiresFreshRenderer() async throws {
        let backend = FakeSessionBackend(); backend.restoreNativeOnSwitchFailure = true
        backend.requiresFreshRendererAfterRelease = true
        let controller = SessionController(backend: backend)
        try await controller.prepare()
        backend.arrangementSettling = true; backend.outputLost = true
        backend.observation.attached = false; backend.observation.topology = nil
        let reconciles = backend.reconcileCalls
        controller.healthCheck(reason: "capture stopped during Extend")
        XCTAssertEqual(backend.reconcileCalls, reconciles)
        await controller.maintenance()
        XCTAssertEqual(controller.stage, "native-released-after-output-change")
        XCTAssertEqual(controller.endReason, .outputChanged)
        XCTAssertNil(controller.fault)
        XCTAssertTrue(controller.rendererRestartRequired)
        XCTAssertEqual(controller.status()["renderer_restart_required"] as? Bool, true)
        await controller.maintenance()
        XCTAssertEqual(backend.calls.filter { $0 == "release" }.count, 1)
        let calls = backend.calls
        await rejects { try await controller.prepare() }
        XCTAssertEqual(backend.calls, calls)
    }

    func testPartialPrepareRollbackIsSerialized() async throws {
        let backend = FakeSessionBackend(); backend.restoreNativeOnSwitchFailure = true
        backend.requiresFreshRendererAfterRelease = true
        backend.failAfterCreatingSources = true; backend.pauseRelease = true
        let controller = SessionController(backend: backend)
        let task = Task { try await controller.prepare() }
        while backend.releasing == nil { await Task.yield() }
        XCTAssertTrue(controller.busy)
        XCTAssertEqual(controller.stage, "rolling-back-preparation")
        await rejects { try await controller.prepare() }
        await rejects { try await controller.release() }
        backend.releasing?.resume()
        await rejects { try await task.value }
        XCTAssertEqual(controller.phase, .idle); XCTAssertFalse(controller.busy)
        XCTAssertTrue(controller.rendererRestartRequired)
        XCTAssertTrue(backend.observation.displayIDs.isEmpty)
        XCTAssertTrue(controller.fault?.contains("source_exclusive=false") == true)
    }

    func testFailedRollbackRetriesAndReconnectNeverPrepares() async throws {
        for partialPrepare in [false, true] {
            let backend = FakeSessionBackend(); backend.restoreNativeOnSwitchFailure = true
            backend.requiresFreshRendererAfterRelease = true
            let controller = SessionController(backend: backend, now: { backend.clock })
            if partialPrepare {
                backend.failAfterCreatingSources = true; backend.failing = "release"
                await rejects { try await controller.prepare() }
            } else {
                try await controller.prepare()
                backend.outputLost = true; backend.failing = "release"
                await controller.maintenance()
            }
            XCTAssertEqual(controller.phase, .recoveryRequired)
            XCTAssertFalse(controller.rendererRestartRequired)
            let calls = backend.calls, fault = controller.fault
            await controller.maintenance(); _ = controller.status()
            XCTAssertEqual(backend.calls, calls)
            backend.clock += 3; await controller.maintenance()
            XCTAssertEqual(controller.fault, fault)
            backend.failing = nil; controller.screenParametersChanged(); backend.clock += 0.3
            await controller.maintenance()
            XCTAssertEqual(controller.phase, .idle); XCTAssertTrue(controller.rendererRestartRequired)
            XCTAssertEqual(backend.calls.filter { $0 == "prepare" }.count, 1)
            let releases = backend.calls.filter { $0 == "release" }.count
            backend.clock += 10; await controller.maintenance()
            XCTAssertEqual(backend.calls.filter { $0 == "release" }.count, releases)
        }
    }

    func testIdleMaintenanceDoesNoObservationAndStatusUsesOne() async throws {
        let backend = FakeSessionBackend(), controller: SessionController
        controller = SessionController(backend: backend)
        await controller.maintenance()
        XCTAssertEqual(backend.observations, 0)
        try await controller.prepare()
        backend.observations = 0
        let status = controller.status()
        XCTAssertEqual(backend.observations, 1)
        XCTAssertEqual(status["protocol"] as? Int, 1)
        XCTAssertEqual(status["backend"] as? String, "native-session")
        XCTAssertEqual(status["physical_output_verified"] as? Bool, false)
        XCTAssertEqual(status["ready"] as? Bool, true)
    }

    func testDisconnectReleasesFullAndSplitExactlyOnceAndStaysIdle() async throws {
        for split in [false, true] {
            let backend = FakeSessionBackend()
            backend.restoreNativeOnSwitchFailure = true
            backend.requiresFreshRendererAfterRelease = true
            let controller = SessionController(backend: backend)
            try await controller.prepare()
            if split { try await controller.switchMode(.split) }
            controller.destinationRemoved()
            let invalidations = backend.invalidations
            controller.destinationRemoved()
            XCTAssertEqual(backend.invalidations, invalidations)
            XCTAssertNil(backend.gate.lease)
            XCTAssertFalse(backend.visible)
            await controller.maintenance()
            XCTAssertEqual(controller.phase, .idle)
            XCTAssertEqual(controller.endReason, .displayDisconnected)
            XCTAssertNil(controller.fault)
            XCTAssertFalse(backend.observation.resources)
            XCTAssertTrue(backend.observation.displayIDs.isEmpty)
            XCTAssertTrue(controller.rendererRestartRequired)
            controller.screenParametersChanged() // Replug, including reused ID/serial.
            await controller.maintenance()
            await rejects { try await controller.prepare() }
            XCTAssertEqual(backend.calls.filter { $0 == "release" }.count, 1)
            XCTAssertEqual(backend.calls.filter { $0 == "prepare" }.count, 1)
        }
    }

    func testDisconnectDuringPrepareCancelsBeforeAndAfterResourceAllocation() async throws {
        for resources in [false, true] {
            let backend = FakeSessionBackend()
            backend.restoreNativeOnSwitchFailure = true
            backend.requiresFreshRendererAfterRelease = true
            backend.pausePrepare = true; backend.prepareHasResources = resources
            let controller = SessionController(backend: backend)
            let task = Task { try await controller.prepare() }
            while backend.preparing == nil { await Task.yield() }
            controller.destinationRemoved()
            await controller.maintenance()
            XCTAssertFalse(backend.calls.contains("release"), "The in-flight operation owns rollback")
            backend.preparing?.resume()
            do { try await task.value; XCTFail("Expected cancelled preparation") }
            catch { XCTAssertEqual(error as? SessionEndReason, .displayDisconnected) }
            XCTAssertEqual(controller.phase, .idle)
            XCTAssertNil(controller.fault)
            XCTAssertFalse(backend.observation.resources)
            XCTAssertTrue(controller.rendererRestartRequired)
            await controller.maintenance()
            XCTAssertEqual(backend.calls.filter { $0 == "release" }.count, 1)
        }
    }

    func testDisconnectDuringSwitchCannotPublishAndCleanupRemainsSerialized() async throws {
        let backend = FakeSessionBackend()
        backend.restoreNativeOnSwitchFailure = true
        backend.requiresFreshRendererAfterRelease = true
        let controller = SessionController(backend: backend)
        try await controller.prepare()
        backend.pauseConfigure = true; backend.pauseRelease = true
        let task = Task { try await controller.switchMode(.split) }
        while backend.configured == nil { await Task.yield() }
        controller.destinationRemoved()
        backend.configured?.resume()
        while backend.releasing == nil { await Task.yield() }
        controller.screenParametersChanged()
        await controller.maintenance()
        await rejects { try await controller.prepare() }
        XCTAssertTrue(controller.busy)
        XCTAssertEqual(controller.phase, .releasing)
        XCTAssertFalse(backend.calls.contains("publish"))
        backend.releasing?.resume()
        do { try await task.value; XCTFail("Expected cancelled switch") }
        catch { XCTAssertEqual(error as? SessionEndReason, .displayDisconnected) }
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertNil(controller.fault)
        XCTAssertNil(controller.timing)
        XCTAssertEqual(backend.calls.filter { $0 == "release" }.count, 1)
    }

    func testDisconnectCleanupFailureRetriesAndClearsOnlyAfterConfirmedRelease() async throws {
        let backend = FakeSessionBackend()
        backend.restoreNativeOnSwitchFailure = true
        backend.requiresFreshRendererAfterRelease = true
        let controller = SessionController(backend: backend, now: { backend.clock })
        try await controller.prepare()
        controller.destinationRemoved(); backend.failing = "release"
        await controller.maintenance()
        XCTAssertEqual(controller.phase, .recoveryRequired)
        XCTAssertTrue(backend.observation.resources)
        XCTAssertTrue(controller.fault?.contains("injected release failure") == true)
        XCTAssertFalse(controller.rendererRestartRequired)
        let fault = controller.fault, calls = backend.calls
        await controller.maintenance()
        XCTAssertEqual(backend.calls, calls)
        backend.clock += 3; await controller.maintenance()
        XCTAssertEqual(controller.fault, fault)
        backend.failing = nil
        controller.screenParametersChanged(); backend.clock += 0.3
        await controller.maintenance()
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertNil(controller.fault)
        XCTAssertTrue(controller.rendererRestartRequired)
        XCTAssertEqual(backend.calls.filter { $0 == "prepare" }.count, 1)
    }

    func testRemovalDuringExplicitReleaseUsesTheRunningCleanup() async throws {
        let backend = FakeSessionBackend()
        backend.restoreNativeOnSwitchFailure = true
        backend.requiresFreshRendererAfterRelease = true
        let controller = SessionController(backend: backend)
        try await controller.prepare(); backend.pauseRelease = true
        let task = Task { try await controller.release() }
        while backend.releasing == nil { await Task.yield() }
        controller.destinationRemoved()
        await controller.maintenance()
        XCTAssertEqual(controller.phase, .releasing)
        XCTAssertTrue(controller.busy)
        backend.releasing?.resume()
        try await task.value
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertNil(controller.fault)
        XCTAssertEqual(controller.endReason, .displayDisconnected)
        XCTAssertEqual(backend.calls.filter { $0 == "release" }.count, 1)
    }

    func testLateRemovalDoesNotEraseOriginalPreparationFailure() async throws {
        let backend = FakeSessionBackend()
        backend.restoreNativeOnSwitchFailure = true
        backend.failAfterCreatingSources = true; backend.failing = "release"
        let controller = SessionController(backend: backend, now: { backend.clock })
        await rejects { try await controller.prepare() }
        controller.destinationRemoved()
        XCTAssertTrue(controller.fault?.contains("source_exclusive=false") == true)
        backend.failing = nil
        await controller.maintenance()
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertTrue(controller.fault?.contains("source_exclusive=false") == true)
    }

    func testOutputLossAtSwitchEntryCancelsWithoutMutatingThenReleases() async throws {
        let backend = FakeSessionBackend()
        backend.restoreNativeOnSwitchFailure = true
        let controller = SessionController(backend: backend)
        try await controller.prepare(); backend.outputLost = true
        do { try await controller.switchMode(.split); XCTFail("Expected cancelled switch") }
        catch { XCTAssertEqual(error as? SessionEndReason, .outputChanged) }
        XCTAssertFalse(backend.calls.contains("configure"))
        await controller.maintenance()
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertNil(controller.fault)
    }

    func testInterruptedPrepareAndSwitchRetainFailedCleanupForRetry() async throws {
        for duringPrepare in [true, false] {
            let backend = FakeSessionBackend()
            backend.restoreNativeOnSwitchFailure = true
            backend.requiresFreshRendererAfterRelease = true
            let controller = SessionController(backend: backend, now: { backend.clock })
            if duringPrepare { backend.pausePrepare = true }
            else { try await controller.prepare(); backend.pauseConfigure = true }
            let task = Task {
                if duringPrepare { try await controller.prepare() }
                else { try await controller.switchMode(.split) }
            }
            while duringPrepare ? backend.preparing == nil : backend.configured == nil { await Task.yield() }
            controller.destinationRemoved()
            backend.failing = "release"
            if duringPrepare { backend.preparing?.resume() }
            else { backend.configured?.resume() }
            await rejects { try await task.value }
            XCTAssertEqual(controller.phase, .recoveryRequired)
            XCTAssertFalse(controller.busy)
            XCTAssertTrue(backend.observation.resources)
            XCTAssertNil(backend.gate.lease)
            XCTAssertFalse(controller.rendererRestartRequired)
            XCTAssertTrue(controller.fault?.contains("injected release failure") == true)
            XCTAssertEqual(backend.inputFinished, duringPrepare ? 0 : 1)
            await controller.maintenance()
            XCTAssertEqual(backend.calls.filter { $0 == "release" }.count, 1, "Respect retry backoff")
            backend.failing = nil; backend.clock += 3
            await controller.maintenance()
            XCTAssertEqual(controller.phase, .idle)
            XCTAssertNil(controller.fault)
            XCTAssertFalse(backend.observation.resources)
            XCTAssertTrue(controller.rendererRestartRequired)
            XCTAssertEqual(backend.calls.filter { $0 == "release" }.count, 2)
            XCTAssertEqual(backend.calls.filter { $0 == "prepare" }.count, 1)
        }
    }
}
