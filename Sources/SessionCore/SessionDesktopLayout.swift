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

    public init(mode: WorkspaceMode, presentation: CGRect, privateDesktop: CGRect,
                laptop: CGRect, primary: SessionDesktopRole) {
        self.mode = mode; self.presentation = presentation; self.privateDesktop = privateDesktop
        self.laptop = laptop; self.primary = primary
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

    public static func compositionRects(in bounds: CGRect, split: Bool, privateFirst: Bool) -> [CGRect] {
        guard split else { return [bounds] }
        let primaryWidth = bounds.width * 2560 / 3440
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

    public func converted(to desired: WorkspaceMode) -> SessionDesktopLayout {
        guard mode != desired else { return self }
        var next = self
        if desired == .full {
            let left = privateFirst && privateDesktop.minY == presentation.minY
                ? privateDesktop.origin : presentation.origin
            next.presentation = CGRect(origin: left, size: CGSize(width: 3440, height: 1440))
            next.privateDesktop = next.presentation
        } else {
            next.presentation.size = CGSize(width: 2560, height: 1440)
            next.privateDesktop = CGRect(x: next.presentation.maxX, y: next.presentation.minY,
                                         width: 880, height: 1440)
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

    public func target(_ mode: WorkspaceMode) -> SessionDesktopLayout? {
        guard let current else { return nil }
        return (mode == .full ? full : split) ?? current.converted(to: mode)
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
