import XCTest
import CoreGraphics
@testable import ScreenQuickSplitHelper

final class PhysicalConfigurationTests: XCTestCase {
    private func config(dx: CGFloat = 0, dy: CGFloat = 0, mirror: UInt32 = 0,
                        serial: UInt32 = 123, extra: Bool = false, relativeMove: CGFloat = 0) -> PhysicalConfiguration {
        var entries = [
            PhysicalConfiguration.Entry(id: 1, serial: 1, vendor: 1552,
                bounds: CGRect(x: dx, y: dy, width: 1512, height: 982), mirror: 0, mode: nil),
            PhysicalConfiguration.Entry(id: 4, serial: serial, vendor: 4268,
                bounds: CGRect(x: 1512 + dx + relativeMove, y: -666 + dy, width: 3440, height: 1440),
                mirror: mirror, mode: nil)]
        if extra { entries.append(.init(id: 9, serial: 9, vendor: 9, bounds: .zero, mirror: 0, mode: nil)) }
        return PhysicalConfiguration(entries: entries)
    }

    func testVirtualMainOriginShiftIsNotAChangedPhysicalArrangement() {
        let saved = config(dx: -1512, dy: 666)
        XCTAssertFalse(saved.preserved(comparedTo: config()))
        XCTAssertTrue(saved.preserved(comparedTo: config(), relativeTo: 1))
    }

    func testLateNativeChangesRevokeRestorationEvidence() {
        let saved = config()
        XCTAssertFalse(saved.preserved(comparedTo: config(mirror: 1), relativeTo: 1))
        XCTAssertFalse(saved.preserved(comparedTo: config(serial: 456), relativeTo: 1))
        XCTAssertFalse(saved.preserved(comparedTo: config(extra: true), relativeTo: 1))
        XCTAssertFalse(saved.preserved(comparedTo: config(relativeMove: 100), relativeTo: 1))
        XCTAssertFalse(saved.preserved(comparedTo: config(), relativeTo: 99))
    }
}
