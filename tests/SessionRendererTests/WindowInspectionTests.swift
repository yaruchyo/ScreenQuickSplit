import XCTest
import ApplicationServices
@testable import ScreenQuickSplitHelper

final class WindowInspectionTests: XCTestCase {
    private enum Failure: Error { case noValue, cannotComplete }

    func testFinderScrollAreaDoesNotRequireAWindowSubrole() throws {
        var attributes: [String] = []
        let managed = try AXWindowClassification.isManaged { key in
            attributes.append(key)
            if key == kAXRoleAttribute { return kAXScrollAreaRole }
            throw Failure.noValue
        }
        XCTAssertFalse(managed)
        XCTAssertEqual(attributes, [kAXRoleAttribute])
    }

    func testStandardWindowsAndDialogsRemainManaged() throws {
        for subrole in [kAXStandardWindowSubrole, kAXDialogSubrole] {
            XCTAssertTrue(try AXWindowClassification.isManaged {
                $0 == kAXRoleAttribute ? kAXWindowRole : subrole
            })
        }
    }

    func testUnreadableRealWindowSubroleStillFailsClosed() {
        XCTAssertThrowsError(try AXWindowClassification.isManaged { key in
            if key == kAXRoleAttribute { return kAXWindowRole }
            throw Failure.noValue
        })
    }

    func testUnreadableRoleIsNotTreatedAsANonWindow() {
        XCTAssertThrowsError(try AXWindowClassification.isManaged { _ in throw Failure.cannotComplete })
    }

    func testNonstandardWindowIsNotMoved() throws {
        XCTAssertFalse(try AXWindowClassification.isManaged {
            $0 == kAXRoleAttribute ? kAXWindowRole : kAXFloatingWindowSubrole
        })
    }
}
