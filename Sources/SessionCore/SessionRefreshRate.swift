import Foundation

/// One rate for every retained mode and capture stream in a session. A mode's
/// advertised rate is configuration evidence, not proof of physical frame delivery.
public enum SessionRefreshRate: Int, CaseIterable, Sendable {
    case hz60 = 60
    case hz120 = 120

    public static func preferred(physicalHz: Double?) -> Self {
        guard let physicalHz, physicalHz.isFinite, physicalHz >= 119.5 else { return .hz60 }
        return .hz120
    }

    public func matches(_ hz: Double) -> Bool {
        hz.isFinite && abs(hz - Double(rawValue)) < 0.5
    }

    public var candidates: [Self] { self == .hz120 ? [.hz120, .hz60] : [.hz60] }

    /// Each entry is the available rates for one required resolution. Select a
    /// common rate before any topology mutation; missing readback is not support.
    public func select(availableRates: [[Double]]) -> Self? {
        guard !availableRates.isEmpty else { return nil }
        return candidates.first { candidate in
            availableRates.allSatisfy { $0.contains(where: candidate.matches) }
        }
    }
}
