import XCTest
import CoreGraphics
import SessionCore
@testable import ScreenQuickSplitHelper

@MainActor
final class InitialPlacementTests: XCTestCase {
    func testRecordedOverflowRequestsTheVerifiedClampedPosition() {
        let desktop = CGRect(x: 0, y: 0, width: 3440, height: 1440)
        let frame = SessionWindowMemory.initialFrame(local: CGRect(x: 1961, y: 30, width: 1499, height: 1195),
                                                     destination: desktop, relocating: true)
        XCTAssertEqual(frame, CGRect(x: 1941, y: 30, width: 1499, height: 1195))
        XCTAssertEqual(WindowPlacementAcceptance.evaluate(actual: frame, requested: frame, destination: desktop), .exact)
    }

    func testOptionalLaptopIntentAndContainedTargetsArePreserved() {
        let desktop = CGRect(x: -1512, y: 666, width: 1512, height: 982)
        let local = CGRect(x: -20, y: 15, width: 800, height: 600)
        XCTAssertEqual(SessionWindowMemory.initialFrame(local: local, destination: desktop, relocating: false),
                       local.offsetBy(dx: desktop.minX, dy: desktop.minY))
        let contained = CGRect(x: 20, y: 15, width: 800, height: 600)
        XCTAssertEqual(SessionWindowMemory.initialFrame(local: contained, destination: desktop, relocating: true),
                       contained.offsetBy(dx: desktop.minX, dy: desktop.minY))
    }

    func testOversizedRequiredWindowStillFailsContainment() {
        let desktop = CGRect(x: 0, y: 0, width: 3440, height: 1440)
        let frame = SessionWindowMemory.initialFrame(local: CGRect(x: 100, y: 20, width: 4000, height: 1600),
                                                     destination: desktop, relocating: true)
        XCTAssertEqual(frame.size, CGSize(width: 4000, height: 1600))
        XCTAssertNil(WindowPlacementAcceptance.evaluate(actual: frame, requested: frame, destination: desktop))
    }
}
