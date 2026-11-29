import XCTest
@testable import SessionCore

final class WindowPlacementPolicyTests: XCTestCase {
    func testGlobalDeadlineBoundsCallsAndCountsRetries() throws {
        var budget = WindowOperationBudget(start: 10, duration: 0.5, maximumCalls: 3)
        XCTAssertEqual(try XCTUnwrap(budget.nextCallTimeout(at: 10)), 0.15, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(budget.nextCallTimeout(at: 10.45)), 0.05, accuracy: 0.0001)
        XCTAssertNil(budget.nextCallTimeout(at: 10.5))
        XCTAssertEqual(budget.calls, 2)
        // Expired operations do not get a fresh budget for the next window.
        XCTAssertNil(budget.nextCallTimeout(at: 11))
    }

    func testCallLimitAndCancellationDoNotSpendMoreBudget() {
        var budget = WindowOperationBudget(start: 0, duration: 10, maximumCalls: 2)
        XCTAssertNil(budget.nextCallTimeout(at: 0, cancelled: true))
        XCTAssertEqual(budget.calls, 0)
        XCTAssertNotNil(budget.nextCallTimeout(at: 0))
        XCTAssertNotNil(budget.nextCallTimeout(at: 0))
        XCTAssertNil(budget.nextCallTimeout(at: 0))
        XCTAssertEqual(budget.calls, 2)
        XCTAssertNil(budget.nextCallTimeout(at: .nan))
    }

    func testOnlyPendingWindowIdentityIsRetried() {
        let mail = UUID(), secondMailWindow = UUID(), pycharm = UUID()
        var policy = WindowPlacementPolicy(ids: [mail, secondMailWindow, mail, pycharm],
                                           start: 0, duration: 2, maximumAttempts: 2)
        XCTAssertEqual(policy.pending, [mail, secondMailWindow, pycharm])
        XCTAssertTrue(policy.beginAttempt(mail, at: 0))
        XCTAssertTrue(policy.beginAttempt(secondMailWindow, at: 0))
        XCTAssertTrue(policy.beginAttempt(pycharm, at: 0))
        policy.accept(mail)
        XCTAssertFalse(policy.beginAttempt(mail, at: 0.1))
        XCTAssertTrue(policy.beginAttempt(secondMailWindow, at: 0.1))
        XCTAssertFalse(policy.beginAttempt(secondMailWindow, at: 0.2))
        XCTAssertEqual(policy.pending, [secondMailWindow, pycharm])
        // Closure is explicit acceptance, not an unreadable observation.
        policy.accept(pycharm)
        XCTAssertEqual(policy.pending, [secondMailWindow])
    }

    func testDeadlineAndCancelRetainUnresolvedRecoveryIdentity() {
        var expired = WindowPlacementPolicy(ids: [1, 2], start: 5, duration: 1)
        XCTAssertFalse(expired.beginAttempt(1, at: 6))
        XCTAssertEqual(expired.pending, [1, 2])
        var cancelled = WindowPlacementPolicy(ids: [1, 2], start: 5, duration: 1)
        cancelled.accept(1)
        cancelled.cancel()
        XCTAssertFalse(cancelled.beginAttempt(2, at: 5.1))
        XCTAssertEqual(cancelled.pending, [2])
    }

    func testRestorationCannotAcceptConstrainedDimensions() {
        let target = CGRect(x: 100, y: 100, width: 600, height: 400)
        let constrained = CGRect(x: 100, y: 100, width: 700, height: 500)
        XCTAssertEqual(WindowPlacementAcceptance.evaluate(actual: target, requested: target), .exact)
        XCTAssertNil(WindowPlacementAcceptance.evaluate(actual: constrained, requested: target))
        XCTAssertNil(WindowPlacementAcceptance.evaluate(actual: constrained, requested: target,
                                                         allowConstrainedSize: true))
    }

    func testConstrainedSizeRequiresIntendedSourceAndOrigin() {
        let source = CGRect(x: 2000, y: -300, width: 1000, height: 800)
        let target = CGRect(x: 2500, y: -200, width: 400, height: 400)
        let constrained = CGRect(x: 2400, y: -200, width: 600, height: 500)
        XCTAssertNil(WindowPlacementAcceptance.evaluate(actual: constrained, requested: target, destination: source))
        XCTAssertEqual(WindowPlacementAcceptance.evaluate(actual: constrained, requested: target,
            destination: source, allowConstrainedSize: true), .constrainedSize)
        XCTAssertNil(WindowPlacementAcceptance.evaluate(actual: constrained.offsetBy(dx: -50, dy: 0), requested: target,
            destination: source, allowConstrainedSize: true))
        XCTAssertNil(WindowPlacementAcceptance.evaluate(actual: constrained.offsetBy(dx: -2000, dy: 0), requested: target,
            destination: source, allowConstrainedSize: true))
        XCTAssertNil(WindowPlacementAcceptance.evaluate(actual: CGRect(x: 2000, y: -300, width: 1200, height: 500),
            requested: target, destination: source, allowConstrainedSize: true))
    }

    func testEvenExactGeometryCannotOverrideDestinationBoundary() {
        let wrong = CGRect(x: -500, y: 0, width: 400, height: 400)
        XCTAssertNil(WindowPlacementAcceptance.evaluate(actual: wrong, requested: wrong,
            destination: CGRect(x: 0, y: 0, width: 1000, height: 1000), allowConstrainedSize: true))
        XCTAssertNil(WindowPlacementAcceptance.evaluate(actual: CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 400),
            requested: wrong))
    }
}
