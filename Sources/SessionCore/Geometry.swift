import Foundation

public enum Geometry {
    /// Resolved dimensions for one session, derived from the target display and
    /// the requested split configuration. One instance drives topology, capture,
    /// composition and window placement for the entire session.
    public struct Resolved: Equatable {
        public let totalWidth: Int
        public let totalHeight: Int
        public let presentationWidth: Int
        public let privateWidth: Int

        public init(totalWidth: Int, totalHeight: Int, presentationWidth: Int) {
            self.totalWidth = totalWidth
            self.totalHeight = totalHeight
            self.presentationWidth = presentationWidth
            self.privateWidth = totalWidth - presentationWidth
        }

        public var widths: [Int] { [presentationWidth, privateWidth] }

        public var fullSize: CGSize { CGSize(width: totalWidth, height: totalHeight) }
        public var presentationSize: CGSize { CGSize(width: presentationWidth, height: totalHeight) }
        public var privateSize: CGSize { CGSize(width: privateWidth, height: totalHeight) }

        public var presentationFraction: CGFloat { CGFloat(presentationWidth) / CGFloat(totalWidth) }

        public var valid: Bool {
            totalWidth >= 128 && totalWidth <= 16_384 && totalHeight >= 100 && totalHeight <= 16_384 &&
                presentationWidth >= 64 && privateWidth >= 64
        }
    }

    public static func map(_ point: CGPoint, from source: CGRect, to target: CGRect) -> CGPoint {
        CGPoint(x: target.minX + (point.x - source.minX) * target.width / source.width,
                y: target.minY + (point.y - source.minY) * target.height / source.height)
    }

    public static func fit(_ frame: CGRect, from source: CGRect, to target: CGRect) -> CGRect {
        let size = CGSize(width: min(frame.width, target.width), height: min(frame.height, target.height))
        let center = map(CGPoint(x: frame.midX, y: frame.midY), from: source, to: target)
        return CGRect(x: max(target.minX, min(center.x - size.width / 2, target.maxX - size.width)),
                      y: max(target.minY, min(center.y - size.height / 2, target.maxY - size.height)),
                      width: size.width, height: size.height)
    }

    public static func containsCenter(_ region: CGRect, _ frame: CGRect) -> Bool {
        region.contains(CGPoint(x: frame.midX, y: frame.midY))
    }

    public static func close(_ a: CGRect, _ b: CGRect, tolerance: CGFloat = 3) -> Bool {
        abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance &&
        abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
    }

    public static func contained(_ frame: CGRect, in desktop: CGRect, tolerance: CGFloat = 3) -> Bool {
        !frame.isNull && !frame.isInfinite && frame.width > 0 && frame.height > 0 &&
        desktop.insetBy(dx: -tolerance, dy: -tolerance).contains(frame)
    }

    public static func clamp(_ frame: CGRect, to desktop: CGRect) -> CGRect {
        CGRect(x: max(desktop.minX, min(frame.minX, desktop.maxX - frame.width)),
               y: max(desktop.minY, min(frame.minY, desktop.maxY - frame.height)),
               width: frame.width, height: frame.height)
    }
}
