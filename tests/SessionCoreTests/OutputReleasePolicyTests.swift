import XCTest
@testable import SessionCore

final class OutputReleasePolicyTests: XCTestCase {
    func testPartialOwnedInverseIsRetriedEvenWhenPresentationLooksExternal() {
        XCTAssertEqual(OutputReleasePolicy.action(removed: false, context: .owned,
            externalChange: true, cleanupPending: true, bound: false), .detach)
        XCTAssertEqual(OutputReleasePolicy.action(removed: false, context: .notStarted,
            externalChange: true, cleanupPending: true, bound: false), .relinquish)
    }

    func testRemovalAndLatchedHandoffTakePrecedence() {
        XCTAssertEqual(OutputReleasePolicy.action(removed: true, context: .owned,
            externalChange: false, cleanupPending: true, bound: true), .remove)
        XCTAssertEqual(OutputReleasePolicy.action(removed: false, context: .preserveNative,
            externalChange: false, cleanupPending: true, bound: false), .relinquish)
        XCTAssertEqual(OutputReleasePolicy.action(removed: false, context: .owned,
            externalChange: false, cleanupPending: false, bound: false), .none)
    }

    func testRestorationRequiresCompletedInverseAndFreshPhysicalEvidence() {
        XCTAssertTrue(OutputReleasePolicy.canRestore(removed: false, context: .owned,
            externalChange: false, cleanupPending: false, inverseFailed: false, physicalStateUnchanged: true))
        for cause in 0..<5 {
            XCTAssertFalse(OutputReleasePolicy.canRestore(removed: cause == 0,
                context: cause == 1 ? .preserveNative : .owned, externalChange: cause == 2,
                cleanupPending: cause == 3, inverseFailed: cause == 4, physicalStateUnchanged: true))
        }
        XCTAssertFalse(OutputReleasePolicy.canRestore(removed: false, context: .owned,
            externalChange: false, cleanupPending: false, inverseFailed: false, physicalStateUnchanged: false))
    }

    func testHandoffContextSurvivesFailureAndRetirementUntilNextAcquisition() throws {
        let identity = OutputBindingIdentity(display: 4, serial: 123, window: 81, pid: 50)
        let native = OutputBindingObservation(identityMatches: true, sourceIsExclusive: false,
            independent: false, presentation: false, isDesktop: false)
        var state = OutputAttachmentState()
        try state.begin(identity)
        state.attemptingRole(); state.attemptingName(); state.attemptingPresentation()
        try state.beginCleanup()
        XCTAssertEqual(state.cleanupContext, .owned)
        try state.preserveNativeSettings(native)
        XCTAssertTrue(state.cleanupPending)
        try state.beginCleanup()
        XCTAssertEqual(state.cleanupContext, .preserveNative)
        try state.finishExternalRelease(native)
        XCTAssertFalse(state.cleanupPending)
        XCTAssertEqual(state.cleanupContext, .preserveNative)
        try state.begin(identity)
        XCTAssertEqual(state.cleanupContext, .notStarted)
    }
}
