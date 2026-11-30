import XCTest
@testable import SessionCore

final class SessionRefreshRateTests: XCTestCase {
    func testPreferenceUsesPhysicalRateWithoutInventingUnknownSupport() {
        for hz: Double? in [nil, 0, -120, .nan, .infinity, 60, 90] {
            XCTAssertEqual(SessionRefreshRate.preferred(physicalHz: hz), .hz60)
        }
        for hz in [119.88, 120, 144] {
            XCTAssertEqual(SessionRefreshRate.preferred(physicalHz: hz), .hz120)
        }
    }

    func testCommonRateCoversBothSplitAndFullModes() {
        let modes = [[60.0, 120], [120, 60], [60, 119.88], [120, 60]]
        XCTAssertEqual(SessionRefreshRate.hz120.select(availableRates: modes), .hz120)
        // A 60 Hz physical session must not select 120 just because it is offered.
        XCTAssertEqual(SessionRefreshRate.hz60.select(availableRates: modes), .hz60)
    }

    func testOneUnsupportedModeFallsBackForTheWholeSession() {
        let modes = [[60.0, 120], [60, 120], [60], [60, 120]]
        XCTAssertEqual(SessionRefreshRate.hz120.select(availableRates: modes), .hz60)
    }

    func testMissingOrIncompatibleModeReadbackCannotAuthorizeFallback() {
        for modes: [[Double]] in [[], [[120], [60]], [[60, 120], []], [[0], [60]], [[.nan], [60]]] {
            XCTAssertNil(SessionRefreshRate.hz120.select(availableRates: modes))
        }
    }

    func testRateReadbackRejectsDriftAndNonFiniteValues() {
        XCTAssertTrue(SessionRefreshRate.hz120.matches(119.88))
        XCTAssertTrue(SessionRefreshRate.hz60.matches(59.94))
        for hz in [0.0, 60, 119, 121, .nan, .infinity] {
            XCTAssertFalse(SessionRefreshRate.hz120.matches(hz))
        }
    }
}
