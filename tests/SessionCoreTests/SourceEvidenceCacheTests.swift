import XCTest
@testable import SessionCore

final class SourceEvidenceCacheTests: XCTestCase {
    func testPositiveEvidenceIsReusedOnlyWithinItsAgeForTheSameWindow() {
        var cache = SourceEvidenceCache(maximumAge: 2)
        var calls = 0
        let verify = { () -> Bool in calls += 1; return true }
        XCTAssertTrue(cache.exclusive(window: 7, now: 10, verify: verify))
        XCTAssertTrue(cache.exclusive(window: 7, now: 11.9, verify: verify))
        XCTAssertEqual(calls, 1)
        XCTAssertTrue(cache.exclusive(window: 7, now: 12.1, verify: verify))
        XCTAssertEqual(calls, 2)
        XCTAssertTrue(cache.exclusive(window: 8, now: 12.2, verify: verify))
        XCTAssertEqual(calls, 3)
    }

    func testNegativeEvidenceIsNeverReusedAndClearsPositiveEvidence() {
        var cache = SourceEvidenceCache(maximumAge: 2)
        var answer = true
        var calls = 0
        let verify = { () -> Bool in calls += 1; return answer }
        XCTAssertTrue(cache.exclusive(window: 7, now: 0, verify: verify))
        answer = false
        XCTAssertFalse(cache.exclusive(window: 7, now: 0.5, fresh: true, verify: verify))
        XCTAssertFalse(cache.exclusive(window: 7, now: 0.6, verify: verify))
        XCTAssertEqual(calls, 3)
    }

    func testFreshExpiryAndClockRegressionForceVerification() {
        var cache = SourceEvidenceCache(maximumAge: 2)
        var calls = 0
        let verify = { () -> Bool in calls += 1; return true }
        _ = cache.exclusive(window: 7, now: 5, verify: verify)
        _ = cache.exclusive(window: 7, now: 5.1, fresh: true, verify: verify)
        cache.expire()
        _ = cache.exclusive(window: 7, now: 5.2, verify: verify)
        _ = cache.exclusive(window: 7, now: 4, verify: verify)
        XCTAssertEqual(calls, 4)
    }

    func testPrefetchRenewsEvidenceFromItsStartTimeWithoutBlocking() {
        var cache = SourceEvidenceCache(maximumAge: 2, prefetchAge: 1)
        var calls = 0
        let verify = { () -> Bool in calls += 1; return true }
        _ = cache.exclusive(window: 7, now: 0, verify: verify)
        XCTAssertNil(cache.beginPrefetch(window: 7, now: 0.5))
        let token = cache.beginPrefetch(window: 7, now: 1.2)
        XCTAssertNotNil(token)
        XCTAssertNil(cache.beginPrefetch(window: 7, now: 1.3), "One prefetch at a time")
        cache.finishPrefetch(token!, window: 7, startedAt: 1.2, result: true)
        // Valid until 1.2 + 2, without another synchronous inventory.
        XCTAssertTrue(cache.exclusive(window: 7, now: 3.1, verify: verify))
        XCTAssertEqual(calls, 1)
        _ = cache.exclusive(window: 7, now: 3.3, verify: verify)
        XCTAssertEqual(calls, 2)
    }

    func testNegativePrefetchClearsEvidenceAndExpiryDiscardsStaleResults() {
        var cache = SourceEvidenceCache(maximumAge: 2, prefetchAge: 1)
        var calls = 0
        let verify = { () -> Bool in calls += 1; return true }
        _ = cache.exclusive(window: 7, now: 0, verify: verify)
        let negative = cache.beginPrefetch(window: 7, now: 1)!
        cache.finishPrefetch(negative, window: 7, startedAt: 1, result: false)
        _ = cache.exclusive(window: 7, now: 1.1, verify: verify)
        XCTAssertEqual(calls, 2, "A failed inventory must force verification")
        let stale = cache.beginPrefetch(window: 7, now: 2.2)!
        cache.expire()
        cache.finishPrefetch(stale, window: 7, startedAt: 2.2, result: true)
        _ = cache.exclusive(window: 7, now: 2.3, verify: verify)
        XCTAssertEqual(calls, 3, "A prefetch started before expiry cannot renew evidence")
        XCTAssertNil(cache.beginPrefetch(window: 8, now: 3.4), "No prefetch for an unverified window")
    }

    func testMissingWindowIsNeverExclusive() {
        var cache = SourceEvidenceCache(maximumAge: 2)
        XCTAssertFalse(cache.exclusive(window: 0, now: 1) { XCTFail("No inventory without a window"); return true })
    }
}
