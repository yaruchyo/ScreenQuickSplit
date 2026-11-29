import Foundation

/// A single monotonic deadline and call count cover an entire AX operation,
/// including retries and time spent waiting for its serial executor.
public struct WindowOperationBudget: Sendable {
    public let deadline: Double
    public let maximumCalls: Int
    public private(set) var calls = 0

    public init(start: Double, duration: Double, maximumCalls: Int) {
        deadline = start + max(0, duration)
        self.maximumCalls = max(0, maximumCalls)
    }

    public mutating func nextCallTimeout(at now: Double, ceiling: Double = 0.15,
                                        cancelled: Bool = false) -> Double? {
        let remaining = deadline - now
        guard !cancelled, now.isFinite, remaining.isFinite, remaining > 0,
              ceiling.isFinite, ceiling > 0, calls < maximumCalls else { return nil }
        calls += 1
        // Never pass zero to AX: zero restores the system's unbounded default.
        return min(ceiling, remaining)
    }
}

/// Identity, rather than PID/app name or array position, owns retries. Accepted
/// windows leave the worklist permanently; cancellation retains unresolved IDs.
public struct WindowPlacementPolicy<ID: Hashable & Sendable>: Sendable {
    public let deadline: Double
    public let maximumAttempts: Int
    public private(set) var pending: [ID]
    public private(set) var attempts: [ID: Int] = [:]
    public private(set) var cancelled = false

    public init(ids: [ID], start: Double, duration: Double, maximumAttempts: Int = 4) {
        var seen = Set<ID>()
        pending = ids.filter { seen.insert($0).inserted }
        deadline = start + max(0, duration)
        self.maximumAttempts = max(0, maximumAttempts)
    }

    public mutating func beginAttempt(_ id: ID, at now: Double) -> Bool {
        guard !cancelled, now.isFinite, now < deadline, pending.contains(id),
              attempts[id, default: 0] < maximumAttempts else { return false }
        attempts[id, default: 0] += 1
        return true
    }

    public mutating func accept(_ id: ID) { pending.removeAll { $0 == id } }
    public mutating func cancel() { cancelled = true }
}

public enum WindowPlacementAcceptance: Equatable, Sendable {
    case exact
    case constrainedSize

    /// Constrained size never licenses arbitrary coordinates or a different
    /// desktop. The caller must also establish a stable size after repeated
    /// requests before setting allowConstrainedSize.
    public static func evaluate(actual: CGRect, requested: CGRect, destination: CGRect? = nil,
                                allowConstrainedSize: Bool = false) -> Self? {
        guard valid(actual), valid(requested) else { return nil }
        if let destination {
            guard valid(destination), Geometry.contained(actual, in: destination) else { return nil }
        }
        if Geometry.close(actual, requested) { return .exact }
        guard allowConstrainedSize, let destination,
              actual.width <= destination.width, actual.height <= destination.height,
              abs(actual.width - requested.width) > 3 || abs(actual.height - requested.height) > 3 else { return nil }
        let adjusted = Geometry.clamp(CGRect(origin: requested.origin, size: actual.size), to: destination)
        return Geometry.close(actual, adjusted) ? .constrainedSize : nil
    }

    private static func valid(_ frame: CGRect) -> Bool {
        frame.origin.x.isFinite && frame.origin.y.isFinite && frame.width.isFinite &&
            frame.height.isFinite && frame.width > 0 && frame.height > 0 && !frame.isNull
    }
}
