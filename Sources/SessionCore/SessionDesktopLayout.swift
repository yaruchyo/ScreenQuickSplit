import Foundation
import CoreGraphics

public enum SessionDesktopRole: String { case presentation, privateDesktop, laptop }

/// Logical desktop positions are user intent, not proof of physical attachment.
/// The panel still consumes two native-sized horizontal feeds; Settings can place
/// those source desktops anywhere in the extended desktop coordinate space.
public struct SessionDesktopLayout: Equatable {
    public var mode: WorkspaceMode
    public var presentation: CGRect
    public var privateDesktop: CGRect
    public var laptop: CGRect
    public var primary: SessionDesktopRole
    /// Resolved geometry used for this layout. Needed for mode conversions and
    /// composition rectangles when the session's split is not globally known.
    public var resolved: Geometry.Resolved?

    public init(mode: WorkspaceMode, presentation: CGRect, privateDesktop: CGRect,
                laptop: CGRect, primary: SessionDesktopRole, resolved: Geometry.Resolved? = nil) {
        self.mode = mode; self.presentation = presentation; self.privateDesktop = privateDesktop
        self.laptop = laptop; self.primary = primary; self.resolved = resolved
    }

    public func rect(_ role: SessionDesktopRole) -> CGRect {
        switch role {
        case .presentation: return presentation
        case .privateDesktop: return privateDesktop
        case .laptop: return laptop
        }
    }

    public func owner(of frame: CGRect) -> SessionDesktopRole? {
        let center = CGPoint(x: frame.midX, y: frame.midY)
        if mode == .split, privateDesktop.contains(center) { return .privateDesktop }
        if presentation.contains(center) { return .presentation }
        if laptop.contains(center) { return .laptop }
        return nil
    }

    public var privateFirst: Bool { mode == .split && privateDesktop.midX < presentation.midX }

    public static func compositionRects(in bounds: CGRect, split: Bool, privateFirst: Bool,
                                         resolved: Geometry.Resolved? = nil) -> [CGRect] {
        guard split else { return [bounds] }
        let fraction = resolved?.presentationFraction ?? 0.5
        let primaryWidth = bounds.width * fraction
        let sideWidth = bounds.width - primaryWidth
        return [
            CGRect(x: bounds.minX + (privateFirst ? sideWidth : 0), y: bounds.minY,
                   width: primaryWidth, height: bounds.height),
            CGRect(x: bounds.minX + (privateFirst ? 0 : primaryWidth), y: bounds.minY,
                   width: sideWidth, height: bounds.height),
        ]
    }

    public func normalized() -> SessionDesktopLayout {
        var next = self
        if mode == .full && primary == .privateDesktop { next.primary = .presentation }
        let origin = next.rect(next.primary).origin
        next.presentation = next.presentation.offsetBy(dx: -origin.x, dy: -origin.y)
        next.privateDesktop = next.privateDesktop.offsetBy(dx: -origin.x, dy: -origin.y)
        next.laptop = next.laptop.offsetBy(dx: -origin.x, dy: -origin.y)
        return next
    }

    public func converted(to desired: WorkspaceMode, resolved: Geometry.Resolved? = nil) -> SessionDesktopLayout {
        let geo = resolved ?? self.resolved
        guard mode != desired || geo != self.resolved else { return self }
        let tw = geo.map { CGFloat($0.totalWidth) } ?? CGFloat(3440)
        let th = geo.map { CGFloat($0.totalHeight) } ?? CGFloat(1440)
        let pw = geo.map { CGFloat($0.presentationWidth) } ?? CGFloat(2560)
        let prw = tw - pw
        var next = self
        next.resolved = geo
        if desired == .full {
            let left = privateFirst && privateDesktop.minY == presentation.minY
                ? privateDesktop.origin : presentation.origin
            next.presentation = CGRect(origin: left, size: CGSize(width: tw, height: th))
            next.privateDesktop = next.presentation
        } else {
            let wasPrivateFirst = privateFirst
            let oldWidth = presentation.width
            next.presentation.size = CGSize(width: pw, height: th)
            if mode == .split {
                next.privateDesktop.size = CGSize(width: prw, height: th)
                if wasPrivateFirst {
                    next.presentation.origin.x = privateDesktop.minX + prw
                } else {
                    next.privateDesktop.origin.x += pw - oldWidth
                }
            } else {
                next.privateDesktop = CGRect(x: next.presentation.maxX, y: next.presentation.minY,
                                             width: prw, height: th)
            }
        }
        next.mode = desired
        return next.normalized()
    }

    public func rebased(_ frame: CGRect, role: SessionDesktopRole, to next: SessionDesktopLayout) -> CGRect {
        let old = rect(role), new = next.rect(role)
        return frame.offsetBy(dx: new.minX - old.minX, dy: new.minY - old.minY)
    }

    /// Growing a desktop at the same origin needs no mandatory window moves.
    /// A disappearing Private desktop, shrink or origin change needs verification.
    public func requiresWindowRelocation(_ role: SessionDesktopRole, to next: SessionDesktopLayout) -> Bool {
        let old = rect(role), new = next.rect(role)
        return (role == .privateDesktop && mode == .split && next.mode == .full) ||
            old.origin != new.origin || new.width < old.width || new.height < old.height
    }

    public func windowRequirement(_ role: SessionDesktopRole, to next: SessionDesktopLayout) -> WindowRelocationRequirement? {
        guard requiresWindowRelocation(role, to: next) else { return nil }
        let old = rect(role), new = next.rect(role)
        // Only a desktop retained at the same origin has provably unchanged
        // content space. A disappearing Private desktop always requires moves.
        let retained = old.origin == new.origin && !(role == .privateDesktop && next.mode == .full)
        let unchanged = retained ? CGRect(x: new.minX, y: new.minY + 28,
                                          width: new.width, height: max(0, new.height - 28)) : nil
        return WindowRelocationRequirement(source: old, unchanged: unchanged)
    }
}

public struct SessionLayoutMemory {
    public private(set) var current: SessionDesktopLayout?
    private var full: SessionDesktopLayout?
    private var split: SessionDesktopLayout?

    public init() {}

    public mutating func record(_ layout: SessionDesktopLayout) {
        current = layout
        if layout.mode == .full { full = layout } else { split = layout }
    }

    public func target(_ mode: WorkspaceMode, resolved: Geometry.Resolved? = nil) -> SessionDesktopLayout? {
        guard let current else { return nil }
        return ((mode == .full ? full : split) ?? current).converted(to: mode, resolved: resolved)
    }

    /// Carry laptop moves across modes without replacing the user's independent
    /// Presentation/Private arrangement saved for the other mode.
    public mutating func acceptExternal(_ next: SessionDesktopLayout) {
        if let old = current, old.mode == next.mode {
            let dx = (next.laptop.minX - next.presentation.minX) -
                (old.laptop.minX - old.presentation.minX)
            let dy = (next.laptop.minY - next.presentation.minY) -
                (old.laptop.minY - old.presentation.minY)
            if next.mode == .split, var other = full {
                other.laptop = other.laptop.offsetBy(dx: dx, dy: dy)
                full = other.normalized()
            } else if next.mode == .full, var other = split {
                other.laptop = other.laptop.offsetBy(dx: dx, dy: dy)
                split = other.normalized()
            }
        }
        record(next)
    }
}
