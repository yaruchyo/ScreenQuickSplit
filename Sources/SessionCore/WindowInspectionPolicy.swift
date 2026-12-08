import Foundation

/// A desktop that will shrink, move or disappear. A window already wholly in
/// unchanged usable space does not need AX setters to survive the transition.
public struct WindowRelocationRequirement: Sendable {
    public let source: CGRect
    public let unchanged: CGRect?

    public init(source: CGRect, unchanged: CGRect? = nil) {
        self.source = source
        self.unchanged = unchanged
    }

    public func requiresMove(_ frame: CGRect) -> Bool {
        let overlap = source.intersection(frame)
        guard !overlap.isNull, overlap.width > 0, overlap.height > 0 else { return false }
        return unchanged.map { !Geometry.contained(frame, in: $0, tolerance: 0) } ?? true
    }
}
