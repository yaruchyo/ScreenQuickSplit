import XCTest
@testable import SessionCore

@MainActor
final class CaptureLifecycleTests: XCTestCase {
    func testInvalidatedLeaseCannotPublishEvenAfterReopen() throws {
        let gate = PublicationGate()
        let old = gate.open()
        XCTAssertNoThrow(try gate.require(old))
        gate.invalidate()
        XCTAssertThrowsError(try gate.require(old))
        let new = gate.open()
        XCTAssertNotEqual(old, new)
        XCTAssertThrowsError(try gate.require(old))
        XCTAssertNoThrow(try gate.require(new))
    }

    func testCompleteFrameBeforeWaitIsNotLost() async throws {
        let signal = FirstFrameSignal()
        signal.finish(.success(()))
        try await signal.wait(timeoutNanoseconds: 1)
        // A late failure cannot replace the successful complete-frame event.
        signal.finish(.failure(SplitError("late failure")))
        try await signal.wait()
    }

    func testCompleteFrameResumesWaitExactlyOnce() async throws {
        let signal = FirstFrameSignal()
        let task = Task { try await signal.wait() }
        await Task.yield()
        signal.finish(.success(()))
        signal.finish(.success(()))
        signal.finish(.failure(SplitError("late failure")))
        try await task.value
    }

    func testFirstFrameTimeoutAndLateCompletion() async {
        let signal = FirstFrameSignal()
        do { try await signal.wait(timeoutNanoseconds: 1_000_000); XCTFail("Expected timeout") }
        catch { XCTAssertTrue(error.localizedDescription.contains("frames did not arrive")) }
        signal.finish(.success(()))
        do { try await signal.wait(); XCTFail("Timeout was overwritten") } catch {}
    }

    func testCancellationBeforeAndDuringWait() async {
        for cancelBefore in [true, false] {
            let signal = FirstFrameSignal()
            let task = Task { try await signal.wait() }
            if !cancelBefore { await Task.yield() }
            task.cancel()
            do { try await task.value; XCTFail("Expected cancellation") }
            catch { XCTAssertTrue(error is CancellationError) }
            signal.finish(.success(()))
        }
    }

    func testCaptureFailureWinsOverLateCompleteFrame() async {
        let signal = FirstFrameSignal()
        let task = Task { try await signal.wait() }
        await Task.yield()
        signal.finish(.failure(SplitError("terminal capture error")))
        signal.finish(.success(()))
        do { try await task.value; XCTFail("Expected terminal error") }
        catch { XCTAssertEqual(error.localizedDescription, "terminal capture error") }
    }

    func testStopFailureRetainsExactResourceUntilRetry() async throws {
        let owner = StreamOwnership<NSObject>()
        var resource: NSObject? = NSObject()
        weak var weakResource = resource
        try owner.acquire(try XCTUnwrap(resource)); resource = nil
        do { try await owner.retire { _ in throw SplitError("stop uncertain") }; XCTFail("Expected stop error") }
        catch { XCTAssertEqual(error.localizedDescription, "stop uncertain") }
        XCTAssertNotNil(weakResource)
        XCTAssertTrue(owner.resource === weakResource)
        XCTAssertThrowsError(try owner.acquire(NSObject()))
        var retries = 0
        try await owner.retire { current in
            retries += 1; XCTAssertTrue(current === weakResource)
        }
        XCTAssertEqual(retries, 1)
        XCTAssertNil(owner.resource); XCTAssertNil(weakResource)
    }

    func testTerminalDelegateEventResolvesRacingStopError() async throws {
        let owner = StreamOwnership<NSObject>(), resource = NSObject(), stale = NSObject()
        try owner.acquire(resource)
        owner.didTerminate(stale)
        do { try await owner.retire { _ in throw SplitError("still owned") }; XCTFail("Wrong stream retired") } catch {}
        XCTAssertTrue(owner.resource === resource)
        try await owner.retire { current in
            owner.didTerminate(current)
            throw SplitError("stop raced terminal callback")
        }
        XCTAssertNil(owner.resource)
    }
}
