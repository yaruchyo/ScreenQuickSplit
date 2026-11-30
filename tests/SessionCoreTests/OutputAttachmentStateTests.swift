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
}
