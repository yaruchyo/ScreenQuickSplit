import Foundation
import CoreGraphics

/// The target-display group keeps the same outline in Full and Split.
/// Offset is measured along the shared edge, in desktop points.
public struct SessionLayout {
    public enum Side: String, CaseIterable { case left, right, above, below }
    public var side: Side
    public var offset: CGFloat

    public init(side: Side, offset: CGFloat) { self.side = side; self.offset = offset }

    public func origin(laptop: CGSize, targetSize: CGSize) throws -> CGPoint {
        let span = side == .left || side == .right ? targetSize.height : targetSize.width
        let laptopSpan = side == .left || side == .right ? laptop.height : laptop.width
        guard offset.isFinite, offset >= -laptopSpan + 64, offset <= span - 64 else {
            throw SplitError("Keep at least 64 points of shared edge between MacBook and the target display.")
        }
        switch side {
        case .left: return CGPoint(x: -laptop.width, y: offset)
        case .right: return CGPoint(x: targetSize.width, y: offset)
        case .above: return CGPoint(x: offset, y: -laptop.height)
        case .below: return CGPoint(x: offset, y: targetSize.height)
        }
    }

    public static func infer(laptop: CGRect, target: CGRect) -> SessionLayout {
        let local = laptop.offsetBy(dx: -target.minX, dy: -target.minY)
        let targetSize = target.size
        let candidates: [(Side, CGFloat, CGFloat)] = [
            (.left, abs(local.maxX), local.minY),
            (.right, abs(local.minX - targetSize.width), local.minY),
            (.above, abs(local.maxY), local.minX),
            (.below, abs(local.minY - targetSize.height), local.minX),
        ]
        let best = candidates.min { $0.1 < $1.1 }!
        let layout = SessionLayout(side: best.0, offset: best.2)
        return (try? layout.origin(laptop: laptop.size, targetSize: targetSize)) != nil
            ? layout : SessionLayout(side: .left, offset: 0)
    }

    /// Compare the AppKit carrier against both Quartz source bounds using one
    /// main-display height. Missing geometry must never count as separation.
    public static func isolatesCarrier(_ frame: CGRect, mainHeight: CGFloat,
                                       presentation: CGRect, privateDesktop: CGRect) -> Bool {
        func valid(_ rect: CGRect) -> Bool {
            !rect.isInfinite && rect.width > 0 && rect.height > 0 && rect.minX.isFinite &&
                rect.minY.isFinite && rect.maxX.isFinite && rect.maxY.isFinite
        }
        guard mainHeight.isFinite, mainHeight > 0, valid(frame),
              valid(presentation), valid(privateDesktop) else { return false }
        let carrier = CGRect(x: frame.minX, y: mainHeight - frame.maxY,
                             width: frame.width, height: frame.height)
        return valid(carrier) && !carrier.intersects(presentation) && !carrier.intersects(privateDesktop)
    }

    /// An 8-point corner intersection keeps the native stream live. Every candidate
    /// must remain outside usable MacBook space AND all independently shared sources.
    public static func carrierFrame(screen: CGRect, visible: CGRect, size: CGSize,
                             sources: [CGRect]) -> CGRect? {
        let overlap: CGFloat = 8
        let corners = [
            CGPoint(x: screen.minX - size.width + overlap, y: screen.maxY - overlap),
            CGPoint(x: screen.maxX - overlap, y: screen.maxY - overlap),
            CGPoint(x: screen.minX - size.width + overlap, y: screen.minY - size.height + overlap),
            CGPoint(x: screen.maxX - overlap, y: screen.minY - size.height + overlap),
        ]
        return corners.map { CGRect(origin: $0, size: size) }.first { rect in
            !rect.intersects(visible) && !sources.contains(where: { rect.intersects($0) })
        }
    }
}
