import XCTest
@testable import SessionCore

final class OutputAttachmentStateTests: XCTestCase {
    let identity = OutputBindingIdentity(display: 4, serial: 123, window: 81, pid: 50)
    let attached = OutputBindingObservation(identityMatches: true, sourceIsExclusive: true,
        independent: true, presentation: true, isDesktop: false)
    let extended = OutputBindingObservation(identityMatches: true, sourceIsExclusive: true,
        independent: false, presentation: false, isDesktop: true)

    func testPartialAcquisitionRetainsCleanupUntilVerifiedInverse() throws {
        for stage in 0..<3 {
            var state = OutputAttachmentState()
            try state.begin(identity); state.attemptingRole()
            if stage >= 1 { state.attemptingName() }
            if stage >= 2 { state.attemptingPresentation() }
            if stage < 2 { XCTAssertThrowsError(try state.confirmAttach(attached)) }
            XCTAssertTrue(state.cleanupPending); XCTAssertFalse(state.isBound(attached))
            XCTAssertThrowsError(try state.begin(identity))
            if stage >= 2 {
                XCTAssertThrowsError(try state.presentationDisabled(status: -1, readback: false))
                XCTAssertTrue(state.presentationMayBeChanged)
                XCTAssertThrowsError(try state.presentationDisabled(status: 0, readback: nil))
                XCTAssertTrue(state.presentationMayBeChanged)
                XCTAssertThrowsError(try state.presentationDisabled(status: 0, readback: true))
                try state.presentationDisabled(status: 0, readback: false)
            }
            if stage >= 1 { state.nameCleared() }
            XCTAssertThrowsError(try state.roleRestored(status: -1, observed: extended))
            XCTAssertTrue(state.roleMayBeChanged)
            var unknown = extended; unknown.independent = nil
            XCTAssertThrowsError(try state.roleRestored(status: 0, observed: unknown))
            XCTAssertTrue(state.roleMayBeChanged)
            try state.roleRestored(status: 0, observed: extended)
            try state.finishRelease(extended)
            XCTAssertFalse(state.cleanupPending); XCTAssertNil(state.identity)
            try state.begin(identity)
        }
    }

    func testExclusiveIdentityAndEveryReadbackRequired() throws {
        var state = OutputAttachmentState()
        try state.begin(identity)
        state.attemptingRole(); state.attemptingName(); state.attemptingPresentation()
        try state.confirmAttach(attached)
        XCTAssertTrue(state.isBound(attached))
        var conflict = attached; conflict.sourceIsExclusive = false
        XCTAssertFalse(state.isBound(conflict))
        conflict = attached; conflict.identityMatches = false
        XCTAssertFalse(state.isBound(conflict))
        conflict = attached; conflict.independent = nil
        XCTAssertFalse(state.isBound(conflict))
        conflict = attached; conflict.isDesktop = true
        XCTAssertFalse(state.isBound(conflict))
        conflict = attached; conflict.presentation = false
        XCTAssertFalse(state.isBound(conflict))
        XCTAssertThrowsError(try state.roleRestored(status: 0, observed: extended))
        XCTAssertThrowsError(try state.presentationDisabled(status: 1, readback: false))
        XCTAssertFalse(state.isBound(attached)); XCTAssertTrue(state.presentationMayBeChanged)
        try state.presentationDisabled(status: 0, readback: false)
        XCTAssertThrowsError(try state.roleRestored(status: 0, observed: extended))
        state.nameCleared()
        try state.roleRestored(status: 0, observed: extended)
        try state.finishRelease(extended)
        XCTAssertFalse(state.isBound(attached))
    }

    func testExternalMirrorHandoffRequiresNoExtendMutation() throws {
        var state = OutputAttachmentState()
        try state.begin(identity)
        state.attemptingRole(); state.attemptingName(); state.attemptingPresentation()
        try state.confirmAttach(attached)
        XCTAssertThrowsError(try state.finishExternalRelease(attached))
        var unknown = extended; unknown.independent = nil
        XCTAssertThrowsError(try state.finishExternalRelease(unknown))
        var wrong = extended; wrong.identityMatches = false
        XCTAssertThrowsError(try state.finishExternalRelease(wrong))
        XCTAssertTrue(state.cleanupPending)
        var mirrored = extended; mirrored.isDesktop = false
        try state.finishExternalRelease(mirrored)
        XCTAssertFalse(state.cleanupPending); XCTAssertNil(state.identity)
    }

    func testOnlyMatchingRemovalRetiresDestinationGeneration() throws {
        var state = OutputAttachmentState()
        try state.begin(identity)
        state.attemptingRole(); state.attemptingName(); state.attemptingPresentation()
        try state.confirmAttach(attached)
        XCTAssertThrowsError(try state.destinationRemoved(999))
        XCTAssertTrue(state.cleanupPending)
        try state.destinationRemoved(identity.display)
        XCTAssertNil(state.identity); XCTAssertFalse(state.cleanupPending)
        XCTAssertFalse(state.isBound(attached))
    }

    func testRoleReplayRequiresExplicitCheckpointAndFreshUnpresentedIdentity() {
        var replay = attached
        replay.presentation = false
        XCTAssertTrue(replay.unpresentedIndependent)
        XCTAssertFalse(replay.bound)
        XCTAssertFalse(replay.canAcquire(allowRoleReplay: false))
        XCTAssertTrue(replay.canAcquire(allowRoleReplay: true))
        XCTAssertTrue(extended.canAcquire(allowRoleReplay: false))
        for invalid in 0..<6 {
            var observation = replay
            switch invalid {
            case 0: observation.identityMatches = false
            case 1: observation.independent = nil
            case 2: observation.presentation = nil
            case 3: observation.presentation = true
            case 4: observation.isMirrored = true
            default: observation.isDesktop = true
            }
            XCTAssertFalse(observation.unpresentedIndependent)
            XCTAssertFalse(observation.canAcquire(allowRoleReplay: true))
        }
        replay.sourceIsExclusive = false
        XCTAssertTrue(replay.unpresentedIndependent)
        XCTAssertFalse(replay.canAcquire(allowRoleReplay: true))
    }
}
