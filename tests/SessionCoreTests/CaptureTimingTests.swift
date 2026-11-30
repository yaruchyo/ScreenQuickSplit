import XCTest
@testable import SessionCore

final class CaptureTimingTests: XCTestCase {
    func testSeparatesSourceAgeFromCallbackProcessingTime() {
        var timing = CaptureTiming()
        timing.recordFrame(displayedAt: 10, receivedAt: 10.010, submittedAt: 10.012)
        timing.recordFrame(displayedAt: 10.020, receivedAt: 10.030, submittedAt: 10.033)
        XCTAssertEqual(timing.completeFrames, 2)
        XCTAssertEqual(timing.sourceTimestampSamples, 2)
        XCTAssertEqual(timing.sourceToLayerTotal, 0.025, accuracy: 0.000001)
        XCTAssertEqual(timing.sourceToLayerMaximum, 0.013, accuracy: 0.000001)
        XCTAssertEqual(timing.callbackTotal, 0.005, accuracy: 0.000001)
        XCTAssertEqual(timing.callbackMaximum, 0.003, accuracy: 0.000001)
        XCTAssertEqual(timing.maximumCallbackGap, 0.020, accuracy: 0.000001)
    }

    func testMissingOrInvalidSourceTimestampIsUnknownNotZeroLatency() {
        var timing = CaptureTiming()
        for timestamp: Double? in [nil, 0, -1, .nan, .infinity, 20] {
            timing.recordFrame(displayedAt: timestamp, receivedAt: 10, submittedAt: 10.001)
        }
        XCTAssertEqual(timing.completeFrames, 6)
        XCTAssertEqual(timing.sourceTimestampSamples, 0)
        XCTAssertTrue(timing.callbackMaximum > 0)
    }

    func testIdleAndLongGapsAreObservationsNotDroppedFrames() {
        var timing = CaptureTiming()
        timing.recordFrame(displayedAt: 1, receivedAt: 1.01, submittedAt: 1.011)
        for _ in 0..<100 { timing.recordIdle() }
        timing.recordFrame(displayedAt: 30, receivedAt: 30.01, submittedAt: 30.011)
        XCTAssertEqual(timing.completeFrames, 2)
        XCTAssertEqual(timing.idleCallbacks, 100)
        XCTAssertEqual(timing.maximumCallbackGap, 29, accuracy: 0.000001)
        XCTAssertEqual(timing.sourceToLayerMaximum, 0.011, accuracy: 0.000001)
    }

    func testInvalidCallbackClockCannotPoisonDiagnosticNumbers() {
        var timing = CaptureTiming()
        for (received, submitted) in [(Double.nan, 10.0), (10, Double.infinity), (-1, 0), (10, 9)] {
            timing.recordFrame(displayedAt: 1, receivedAt: received, submittedAt: submitted)
        }
        XCTAssertEqual(timing.completeFrames, 0)
        XCTAssertEqual(timing.sourceTimestampSamples, 0)
        timing.recordFrame(displayedAt: 10, receivedAt: 10.01, submittedAt: 10.02)
        XCTAssertEqual(timing.completeFrames, 1)
        XCTAssertEqual(timing.maximumCallbackGap, 0)
    }
}
