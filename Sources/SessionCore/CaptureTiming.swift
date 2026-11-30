import Foundation

/// Constant-space observations in seconds from one monotonic clock. No frame
/// storage or health decisions: gaps can simply mean unchanged desktop content.
public struct CaptureTiming {
    public private(set) var completeFrames = 0
    public private(set) var idleCallbacks = 0
    public private(set) var sourceTimestampSamples = 0
    public private(set) var sourceToLayerTotal = 0.0
    public private(set) var sourceToLayerMaximum = 0.0
    public private(set) var callbackTotal = 0.0
    public private(set) var callbackMaximum = 0.0
    public private(set) var maximumCallbackGap = 0.0
    private var lastReceived: Double?

    public init() {}

    /// Start a new reporting interval without losing a gap that spans reports.
    /// A new stream uses a new instance so timing never crosses stream lifetimes.
    public mutating func resetInterval() {
        let previousReceived = lastReceived
        self = Self()
        lastReceived = previousReceived
    }

    public mutating func recordIdle() { idleCallbacks += 1 }

    public mutating func recordFrame(displayedAt: Double?, receivedAt: Double, submittedAt: Double) {
        guard receivedAt.isFinite, submittedAt.isFinite, receivedAt >= 0,
              submittedAt >= receivedAt else { return }
        completeFrames += 1
        let callback = submittedAt - receivedAt
        callbackTotal += callback
        callbackMaximum = max(callbackMaximum, callback)
        if let lastReceived, receivedAt >= lastReceived {
            maximumCallbackGap = max(maximumCallbackGap, receivedAt - lastReceived)
        }
        lastReceived = receivedAt
        guard let displayedAt, displayedAt.isFinite, displayedAt > 0,
              displayedAt <= receivedAt else { return }
        sourceTimestampSamples += 1
        let age = submittedAt - displayedAt
        sourceToLayerTotal += age
        sourceToLayerMaximum = max(sourceToLayerMaximum, age)
    }
}
