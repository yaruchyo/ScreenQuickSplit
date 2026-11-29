import XCTest
import CoreGraphics
@testable import SessionCore

final class SessionTopologySequenceTests: XCTestCase {
    func testUnmirrorChecksOwnershipButDefersGeometryUntilFinalLayout() throws {
        let laptop = CGRect(x: -1512, y: -208, width: 1512, height: 982)
        let usable = CGRect(x: laptop.minX, y: laptop.minY, width: laptop.width, height: laptop.height - 24)
        let size = CGSize(width: 1720, height: 720)
        var sources = [CGRect(x: 0, y: 0, width: 3440, height: 1440),
                       CGRect(x: -4952, y: 330, width: 3440, height: 1440)]
        var log: [String] = []
        try SessionTopologySequence.run(unmirror: true, mirror: false,
            checkOwnership: { log.append("ownership") }, commit: { step in
                switch step {
                case .unmirror:
                    log.append("unmirror")
                    XCTAssertNil(SessionLayout.carrierFrame(screen: laptop, visible: usable, size: size, sources: sources))
                case .modesAndOrigins:
                    log.append("modes")
                    sources = [CGRect(x: 0, y: 0, width: 2560, height: 1440),
                               CGRect(x: 2560, y: 0, width: 880, height: 1440)]
                case .mirror: XCTFail("Split must not mirror")
                }
            }, settleCarrier: {
                log.append("carrier")
                XCTAssertNotNil(SessionLayout.carrierFrame(screen: laptop, visible: usable, size: size, sources: sources))
            })
        XCTAssertEqual(log, ["ownership", "unmirror", "ownership", "modes", "ownership", "carrier"])
    }

    func testOwnershipLossStopsBeforeRemainingCommits() {
        var log: [String] = [], owned = true
        XCTAssertThrowsError(try SessionTopologySequence.run(unmirror: true, mirror: false,
            checkOwnership: { if !owned { throw SplitError("output replaced") } },
            commit: { step in
                XCTAssertEqual(step, .unmirror); log.append("unmirror"); owned = false
            }, settleCarrier: { XCTFail("Lost output was treated as geometry") }))
        XCTAssertEqual(log, ["unmirror"])
    }

    func testFullMirrorsOnlyAfterModesAndOrigins() throws {
        var log: [String] = []
        try SessionTopologySequence.run(unmirror: false, mirror: true,
            checkOwnership: { log.append("ownership") },
            commit: { log.append($0 == .mirror ? "mirror" : "modes") },
            settleCarrier: { log.append("carrier") })
        XCTAssertEqual(log, ["ownership", "modes", "ownership", "mirror", "ownership", "carrier"])
    }
}
