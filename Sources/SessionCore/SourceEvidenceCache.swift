import Foundation

/// Positive output-source exclusivity evidence may be reused briefly between
/// display changes; negative or unknown evidence is never reused. Callers expire
/// it before mutations and whenever another process may have launched or quit.
/// A background prefetch can renew evidence before it ages out; its result is
/// dated from when the inventory started and is discarded after any expiry.
public struct SourceEvidenceCache: Sendable {
    public let maximumAge: Double
    public let prefetchAge: Double
    private var key: UInt32?
    private var verifiedAt = 0.0
    private var generation: UInt64 = 0
    private var prefetching = false

    public init(maximumAge: Double, prefetchAge: Double? = nil) {
        self.maximumAge = max(0, maximumAge)
        self.prefetchAge = min(self.maximumAge, max(0, prefetchAge ?? maximumAge))
    }

    public mutating func expire() {
        key = nil
        generation &+= 1
        prefetching = false
    }

    public mutating func exclusive(window: UInt32, now: Double, fresh: Bool = false,
                                   verify: () -> Bool) -> Bool {
        if !fresh, valid(window: window, now: now) { return true }
        let result = window != 0 && verify()
        record(window: window, at: now, result: result)
        return result
    }

    /// Returns a token when a background renewal of valid evidence should start.
    public mutating func beginPrefetch(window: UInt32, now: Double) -> UInt64? {
        guard !prefetching, valid(window: window, now: now), now - verifiedAt >= prefetchAge else { return nil }
        prefetching = true
        return generation
    }

    public mutating func finishPrefetch(_ token: UInt64, window: UInt32, startedAt: Double, result: Bool) {
        guard token == generation else { return }
        prefetching = false
        // A newer synchronous verification already supersedes this inventory.
        if result, key == window, verifiedAt > startedAt { return }
        record(window: window, at: startedAt, result: result)
    }

    private func valid(window: UInt32, now: Double) -> Bool {
        window != 0 && key == window && now >= verifiedAt && now - verifiedAt <= maximumAge
    }

    private mutating func record(window: UInt32, at time: Double, result: Bool) {
        if result && window != 0 { key = window; verifiedAt = time } else { key = nil }
    }
}
