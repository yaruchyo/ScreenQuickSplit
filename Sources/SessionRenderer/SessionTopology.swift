import AppKit
import SessionCore

/// Retains both virtual objects. Full mirrors Private into Presentation; Split
/// unmirrors before selecting its smaller modes. No pointer or physical-role APIs.
@MainActor
enum SessionTopology {
    static func screens() -> Set<CGDirectDisplayID> {
        Set(NSScreen.screens.compactMap {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        })
    }

    private static func modes(_ desktop: VirtualDesktop, width: Int) -> [CGDisplayMode] {
        (CGDisplayCopyAllDisplayModes(desktop.id, nil) as? [CGDisplayMode] ?? []).filter {
            $0.width == width && $0.pixelWidth == width && $0.height == 1440 && $0.pixelHeight == 1440
        }
    }

    static func availableRates(_ desktops: [VirtualDesktop]) -> [[Double]] {
        guard desktops.count == 2 else { return [] }
        return desktops.flatMap { desktop in
            [desktop.width, 3440].map { width in modes(desktop, width: width).map(\.refreshRate) }
        }
    }

    static func mode(_ desktop: VirtualDesktop, width: Int, refreshRate: SessionRefreshRate) throws -> CGDisplayMode {
        guard let found = modes(desktop, width: width).first(where: { refreshRate.matches($0.refreshRate) }) else {
            throw SplitError("A required \(refreshRate.rawValue) Hz native virtual-display mode is unavailable.")
        }
        return found
    }

    private static func transaction(_ configure: (CGDisplayConfigRef) throws -> Void) throws {
        var ref: CGDisplayConfigRef?
        try check(CGBeginDisplayConfiguration(&ref))
        guard let ref else { throw SplitError("Missing display transaction.") }
        do { try configure(ref) }
        catch { CGCancelDisplayConfiguration(ref); throw error }
        // Complete consumes the transaction even when it returns an error.
        try check(CGCompleteDisplayConfiguration(ref, .forSession))
    }

    static func check(_ error: CGError) throws {
        guard error == .success else { throw SplitError("Display configuration returned \(error.rawValue).") }
    }

    static func configure(_ desktops: [VirtualDesktop], laptop: CGDirectDisplayID,
                          mode desired: WorkspaceMode, refreshRate: SessionRefreshRate, laptopOrigin: CGPoint? = nil,
                          placement: SessionDesktopLayout? = nil,
                          settleCarrier: () throws -> Void = {},
                          checkAttachment: () throws -> Void) throws {
        guard desktops.count == 2, CGDisplayIsBuiltin(laptop) != 0,
              desktops.allSatisfy({ CGDisplayIsOnline($0.id) != 0 }) else {
            throw SplitError("Retained display ownership is incomplete.")
        }
        let primary = desktops[0].id, side = desktops[1].id
        let split = desired == .split
        // Resolve both modes before the first mutation.
        let mainMode = try mode(desktops[0], width: split ? 2560 : 3440, refreshRate: refreshRate)
        let privateMode = try mode(desktops[1], width: split ? 880 : 3440, refreshRate: refreshRate)
        let selected = placement?.normalized()
        try SessionTopologySequence.run(unmirror: CGDisplayMirrorsDisplay(side) != 0,
            mirror: !split, checkOwnership: checkAttachment, commit: { step in
            switch step {
            case .unmirror:
                try transaction { try check(CGConfigureDisplayMirrorOfDisplay($0, side, 0)) }
            case .mirror:
                try transaction { try check(CGConfigureDisplayMirrorOfDisplay($0, side, primary)) }
            case .modesAndOrigins:
                try transaction { config in
                    try check(CGConfigureDisplayWithDisplayMode(config, primary, mainMode, nil))
                    try check(CGConfigureDisplayWithDisplayMode(config, side, privateMode, nil))
                    let primaryOrigin = selected?.presentation.origin ?? .zero
                    if CGDisplayBounds(primary).origin != primaryOrigin {
                        try check(CGConfigureDisplayOrigin(config, primary,
                            Int32(primaryOrigin.x), Int32(primaryOrigin.y)))
                    }
                    let origin = selected?.laptop.origin ?? laptopOrigin ??
                        CGPoint(x: -CGDisplayBounds(laptop).width, y: 0)
                    if CGDisplayBounds(laptop).origin != origin {
                        try check(CGConfigureDisplayOrigin(config, laptop, Int32(origin.x), Int32(origin.y)))
                    }
                    if split {
                        let origin = selected?.privateDesktop.origin ?? CGPoint(x: 2560, y: 0)
                        try check(CGConfigureDisplayOrigin(config, side, Int32(origin.x), Int32(origin.y)))
                    }
                }
            }
        }, settleCarrier: settleCarrier)
    }

    static func observed(_ desktops: [VirtualDesktop], laptop: CGDirectDisplayID,
                         refreshRate: SessionRefreshRate) -> WorkspaceMode? {
        guard desktops.count == 2 else { return nil }
        let primary = desktops[0].id, side = desktops[1].id
        guard Set(onlineDisplays()) == Set([laptop, primary, side]),
              [laptop, primary, side].contains(CGMainDisplayID()), CGDisplayMirrorsDisplay(primary) == 0,
              CGDisplayIsInMirrorSet(laptop) == 0,
              let actual = CGDisplayCopyDisplayMode(primary),
              actual.pixelWidth == actual.width, actual.height == 1440,
               actual.pixelHeight == 1440, refreshRate.matches(actual.refreshRate),
               let privateMode = CGDisplayCopyDisplayMode(side),
               refreshRate.matches(privateMode.refreshRate) else { return nil }
        let usableScreens = screens()
        if usableScreens == Set([laptop, primary]), actual.width == 3440,
            CGDisplayBounds(primary).size == CGSize(width: 3440, height: 1440),
            CGDisplayMirrorsDisplay(side) == primary,
            privateMode.width == 3440, privateMode.pixelWidth == 3440,
            privateMode.height == 1440, privateMode.pixelHeight == 1440 { return .full }
        if usableScreens == Set([laptop, primary, side]), actual.width == 2560,
           CGDisplayIsInMirrorSet(primary) == 0, CGDisplayIsInMirrorSet(side) == 0,
            CGDisplayBounds(primary).size == CGSize(width: 2560, height: 1440),
            CGDisplayBounds(side).size == CGSize(width: 880, height: 1440),
             privateMode.width == 880, privateMode.height == 1440,
             privateMode.pixelWidth == 880, privateMode.pixelHeight == 1440 { return .split }
        return nil
    }

    static func layout(_ desktops: [VirtualDesktop], laptop: CGDirectDisplayID,
                       refreshRate: SessionRefreshRate) -> SessionDesktopLayout? {
        guard let mode = observed(desktops, laptop: laptop, refreshRate: refreshRate) else { return nil }
        let primary: SessionDesktopRole = CGMainDisplayID() == laptop ? .laptop :
            (CGMainDisplayID() == desktops[1].id ? .privateDesktop : .presentation)
        return SessionDesktopLayout(mode: mode, presentation: desktops[0].bounds,
            privateDesktop: desktops[1].bounds, laptop: CGDisplayBounds(laptop), primary: primary)
    }

    static func usable(_ id: CGDirectDisplayID) -> CGRect {
        let screen = NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
        }
        return screen.map { cocoaRect($0.visibleFrame) } ?? CGDisplayBounds(id).insetBy(dx: 0, dy: 28)
    }
}
