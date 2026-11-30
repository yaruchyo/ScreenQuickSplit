import XCTest
import SessionCore
@testable import ScreenQuickSplitHelper

@MainActor
private final class AttachmentFixture {
    let identity = OutputBindingIdentity(display: 4, serial: 123, window: 81, pid: 50)
    var current = OutputBindingObservation(identityMatches: true, sourceIsExclusive: true,
        independent: false, presentation: false, isDesktop: true)
    var calls: [String] = []
    var time = 0.0
    var delayDisable = false
    var delayRole = false
    var failClear = false
    var failRole = false
    var failAcquireRole = false
    var failAcquirePresentation = false
    var delayAcquireRole = false
    var onPause: (() -> Void)?
    lazy var session = OutputAttachmentSession(effects: OutputAttachmentEffects(
        observe: { [unowned self] _ in current },
        setIndependent: { [unowned self] _, enabled in
            calls.append("role:\(enabled)")
            if enabled && failAcquireRole { return -1 }
            if !enabled && failRole { return -1 }
            if enabled && delayAcquireRole { return 0 }
            if enabled || !delayRole {
                current.independent = enabled; current.isDesktop = !enabled
            }
            return 0
        },
        selectSource: { [unowned self] _, enabled in
            calls.append("source:\(enabled)")
            return enabled || !failClear
        },
        setPresentation: { [unowned self] _, enabled in
            calls.append("presentation:\(enabled)")
            if enabled && failAcquirePresentation { return -1 }
            if enabled || !delayDisable { current.presentation = enabled }
            return 0
        },
        pause: { [unowned self] in time += 1; onPause?() },
        now: { [unowned self] in time }))

    func attach() async throws {
        try await session.attach(identity) { self.current.restored }
        calls = []
    }

    func release(external: Bool = false, removed: Bool = false) async throws {
        switch OutputReleasePolicy.action(removed: removed, context: session.state.cleanupContext,
            externalChange: external, cleanupPending: session.state.cleanupPending,
            bound: session.state.isBound(current)) {
        case .remove: try session.destinationRemoved(identity.display)
        case .detach: try await session.release(preservingNative: false)
        case .relinquish: try await session.release(preservingNative: true)
        case .none: break
        }
    }

    func canRestore(failed: Bool = false, unchanged: Bool = true) -> Bool {
        OutputReleasePolicy.canRestore(removed: false, context: session.state.cleanupContext,
            externalChange: false, cleanupPending: session.state.cleanupPending,
            inverseFailed: failed, physicalStateUnchanged: unchanged)
    }
}

@MainActor
final class OutputAttachmentSessionTests: XCTestCase {
    func testReplayedRoleUsesNormalAcquisitionAndVerifiedInverse() async throws {
        let f = AttachmentFixture()
        f.current.independent = true; f.current.isDesktop = false
        XCTAssertFalse(f.session.isBound(f.current))
        try await f.session.attach(f.identity) { f.current.canAcquire(allowRoleReplay: true) }
        XCTAssertEqual(f.calls, ["role:true", "source:true", "presentation:true"])
        XCTAssertTrue(f.session.isBound(f.current))
        XCTAssertTrue(f.session.state.cleanupPending)
        f.calls = []
        try await f.release()
        XCTAssertEqual(f.calls, ["presentation:false", "source:false", "role:false"])
        XCTAssertTrue(f.current.restored)
        XCTAssertFalse(f.session.state.cleanupPending)
    }

    func testReplayedRoleAcquisitionFailureStillOwnsItsInverse() async throws {
        let f = AttachmentFixture()
        f.current.independent = true; f.current.isDesktop = false
        f.failAcquireRole = true
        do {
            try await f.session.attach(f.identity) { f.current.canAcquire(allowRoleReplay: true) }
            XCTFail("Expected failed acquisition")
        } catch {}
        XCTAssertTrue(f.session.state.roleMayBeChanged)
        XCTAssertTrue(f.session.state.cleanupPending)
        f.failAcquireRole = false; f.calls = []
        try await f.release()
        XCTAssertEqual(f.calls, ["role:false"])
        XCTAssertTrue(f.current.restored)
        XCTAssertFalse(f.session.state.cleanupPending)
    }

    func testRemovalWhileWaitingForReplayCannotAcquireReplacement() async throws {
        let f = AttachmentFixture()
        f.current.independent = true; f.current.isDesktop = false; f.current.presentation = nil
        f.onPause = {
            f.session.invalidateDestination(f.identity.display)
            f.current.presentation = false
        }
        do {
            try await f.session.attach(f.identity) { f.current.canAcquire(allowRoleReplay: true) }
            XCTFail("Expected cancelled acquisition")
        } catch {}
        XCTAssertTrue(f.calls.isEmpty)
        XCTAssertNil(f.session.state.identity)
    }

    func testReconnectedIdentityCannotReviveRemovedLease() async throws {
        let f = AttachmentFixture(); try await f.attach()
        f.session.invalidateDestination(f.identity.display)
        // The new endpoint happens to expose exactly the old metadata and role.
        XCTAssertFalse(f.session.isBound(f.current))
        try await f.release(removed: true)
        try await f.release(removed: true)
        XCTAssertTrue(f.calls.isEmpty)
        XCTAssertNil(f.session.state.identity)
        XCTAssertFalse(f.session.state.cleanupPending)
        XCTAssertFalse(f.canRestore())
    }

    func testNormalReleaseKeepsInverseOrdering() async throws {
        let f = AttachmentFixture(); try await f.attach()
        try await f.release()
        XCTAssertEqual(f.calls, ["presentation:false", "source:false", "role:false"])
        XCTAssertNil(f.session.state.identity)
        XCTAssertFalse(f.session.state.cleanupPending)
        XCTAssertTrue(f.canRestore())
    }

    func testPartialCleanupResumesDespiteFalsePresentation() async throws {
        for failRole in [false, true] {
            let f = AttachmentFixture(); try await f.attach()
            f.failClear = !failRole; f.failRole = failRole
            do { try await f.release(); XCTFail("Expected inverse failure") } catch {}
            XCTAssertTrue(f.session.state.cleanupPending)
            XCTAssertFalse(f.canRestore(failed: true))
            XCTAssertEqual(f.session.state.cleanupContext, .owned)
            f.calls = []; f.failClear = false; f.failRole = false
            try await f.release(external: true)
            XCTAssertEqual(f.calls, ["source:false", "role:false"])
            XCTAssertTrue(f.canRestore())
        }
    }

    func testRemovalDuringDisableStopsBeforeLaterSetters() async throws {
        let f = AttachmentFixture(); try await f.attach()
        f.delayDisable = true
        f.onPause = {
            f.session.invalidateDestination(4)
            f.current.presentation = false // Same ID/serial readback is not a new lease.
        }
        do { try await f.release(); XCTFail("Expected revoked destination") } catch {}
        XCTAssertEqual(f.calls, ["presentation:false"])
        XCTAssertFalse(f.session.isBound(f.current))
        XCTAssertTrue(f.session.state.cleanupPending)
        try await f.release(removed: true)
        XCTAssertFalse(f.session.state.cleanupPending)
        XCTAssertFalse(f.canRestore())
    }

    func testRemovalDuringPreflightPreventsAcquisition() async throws {
        let f = AttachmentFixture()
        var ready = false
        f.onPause = { f.session.invalidateDestination(4); ready = true }
        do { try await f.session.attach(f.identity) { ready }; XCTFail("Expected revoked preflight") } catch {}
        XCTAssertTrue(f.calls.isEmpty)
        XCTAssertNil(f.session.state.identity)
    }

    func testHandoffDuringDisablePreservesPhysicalSettingsEvenAfterClearFailure() async throws {
        let f = AttachmentFixture(); try await f.attach()
        f.delayDisable = true; f.failClear = true
        f.onPause = {
            f.current.presentation = false; f.current.independent = false; f.current.isDesktop = false
        }
        do { try await f.release(); XCTFail("Expected clear failure") } catch {}
        XCTAssertEqual(f.session.state.cleanupContext, .preserveNative)
        XCTAssertFalse(f.canRestore(failed: true))
        XCTAssertFalse(f.calls.contains("role:false"))
        f.calls = []; f.failClear = false
        try await f.release()
        XCTAssertEqual(f.calls, ["source:false"])
        XCTAssertFalse(f.canRestore())
        XCTAssertFalse(f.session.state.cleanupPending)
    }

    func testHandoffDuringRoleRestoreWaitDoesNotAuthorizePhysicalRestore() async throws {
        let f = AttachmentFixture(); try await f.attach()
        f.delayRole = true
        f.onPause = {
            f.current.independent = false; f.current.isDesktop = false; f.current.isMirrored = true
        }
        try await f.release()
        XCTAssertEqual(f.session.state.cleanupContext, .preserveNative)
        XCTAssertFalse(f.canRestore())
    }

    func testLatePhysicalChangeAfterDetachPreventsSavedRestore() async throws {
        let f = AttachmentFixture(); try await f.attach()
        try await f.release()
        XCTAssertTrue(f.canRestore())
        // Backend rechecks physical evidence after its teardown awaits.
        XCTAssertFalse(f.canRestore(unchanged: false))
    }

    func testTransientDesktopEnumerationDuringRoleRestoreIsNotAHandoff() async throws {
        let f = AttachmentFixture(); try await f.attach()
        f.delayRole = true
        var observations = 0
        f.onPause = {
            observations += 1
            f.current.independent = false
            f.current.isDesktop = observations >= 2
        }
        try await f.release()
        XCTAssertEqual(observations, 2)
        XCTAssertEqual(f.session.state.cleanupContext, .owned)
        XCTAssertTrue(f.canRestore())
    }

    func testUnknownReadbackRetainsCleanupAndDoesNotRestore() async throws {
        let f = AttachmentFixture(); try await f.attach()
        f.delayDisable = true
        f.onPause = { f.current.presentation = nil }
        do { try await f.release(); XCTFail("Expected bounded timeout") } catch {}
        XCTAssertEqual(f.calls, ["presentation:false"])
        XCTAssertTrue(f.session.state.cleanupPending)
        XCTAssertFalse(f.canRestore(failed: true))
    }

    func testUnhealthySourceDoesNotPreventOwnedCleanup() async throws {
        let f = AttachmentFixture(); try await f.attach()
        f.current.sourceIsExclusive = false
        try await f.release()
        XCTAssertFalse(f.session.state.cleanupPending)
    }

    func testPartialAcquisitionFailureRetainsAndReleasesObligations() async throws {
        for early in [true, false] {
            let f = AttachmentFixture()
            f.failAcquireRole = early; f.failAcquirePresentation = !early
            do { try await f.attach(); XCTFail("Expected acquisition failure") } catch {}
            XCTAssertTrue(f.session.state.cleanupPending)
            f.failAcquireRole = false; f.failAcquirePresentation = false
            try await f.release()
            XCTAssertFalse(f.session.state.cleanupPending)
            XCTAssertNil(f.session.state.identity)
        }
    }

    func testRemovalDuringAcquisitionCannotSelectAReconnectedDestination() async throws {
        let f = AttachmentFixture()
        f.delayAcquireRole = true
        f.onPause = {
            f.session.invalidateDestination(4)
            f.current.independent = true; f.current.isDesktop = false
        }
        do { try await f.attach(); XCTFail("Expected revoked acquisition") } catch {}
        XCTAssertEqual(f.calls, ["role:true"])
        XCTAssertTrue(f.session.state.cleanupPending)
        try await f.release(removed: true)
        XCTAssertFalse(f.session.state.cleanupPending)
    }

    func testRemovalDuringRelinquishmentDoesNotClearNewSource() async throws {
        let f = AttachmentFixture(); try await f.attach()
        f.current.presentation = false
        f.onPause = {
            f.session.invalidateDestination(4)
            f.current.independent = false; f.current.isDesktop = true
        }
        do { try await f.release(external: true); XCTFail("Expected revoked handoff") } catch {}
        XCTAssertTrue(f.calls.isEmpty)
        XCTAssertTrue(f.session.state.cleanupPending)
    }
}
