import Foundation

public enum Geometry {
    public static let widths = [2560, 880]
    public static let height = 1440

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

    /// Applications may enforce their own size. A placement is usable when the
    /// whole window is on the requested desktop, even if the exact size differs.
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
