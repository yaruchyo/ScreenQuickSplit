import AppKit
import SessionCore

/// Retains both virtual objects. Full mirrors Private into Presentation; Split
/// unmirrors before selecting its smaller modes. No pointer or physical-role APIs.
@MainActor
enum SessionTopology {
    private static func allModes(_ desktop: VirtualDesktop) -> [CGDisplayMode] {
        CGDisplayCopyAllDisplayModes(desktop.id, nil) as? [CGDisplayMode] ?? []
    }

    private static func matchingModes(in inventory: [CGDisplayMode], width: Int, height: Int) -> [CGDisplayMode] {
        inventory.filter {
            $0.width == width && $0.pixelWidth == width && $0.height == height && $0.pixelHeight == height
        }
    }

    private static func unsupportedMode(width: Int, height: Int, roleIndex: Int) -> SplitError {
        SplitError("macOS does not provide a usable \(width) × \(height) desktop for " +
            "\(roleIndex == 0 ? "Presentation" : "Private"). Move the divider to give that workspace more room.")
    }

    static func modeInventoryReady(_ desktops: [VirtualDesktop], resolved: Geometry.Resolved) -> Bool {
        guard desktops.count == 2 else { return false }
        return desktops.enumerated().allSatisfy { index, desktop in
            let inventory = allModes(desktop)
            return Set([resolved.widths[index], resolved.totalWidth]).allSatisfy { width in
                !matchingModes(in: inventory, width: width, height: resolved.totalHeight).isEmpty
            }
        }
    }
    static func screens() -> Set<CGDirectDisplayID> {
        Set(NSScreen.screens.compactMap {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        })
    }

    static func availableRates(_ desktops: [VirtualDesktop], resolved: Geometry.Resolved) -> [[Double]] {
        guard desktops.count == 2 else { return [] }
        let h = resolved.totalHeight
        return desktops.enumerated().flatMap { index, desktop in
            let inventory = allModes(desktop)
            return Set([resolved.widths[index], resolved.totalWidth]).map { width in
                matchingModes(in: inventory, width: width, height: h)
                    .filter { $0.isUsableForDesktopGUI() }.map(\.refreshRate)
            }
        }
    }

    static func validateModes(_ desktops: [VirtualDesktop], resolved: Geometry.Resolved) throws {
        for (index, desktop) in desktops.enumerated() {
            let inventory = allModes(desktop)
            for width in Set([resolved.widths[index], resolved.totalWidth]) {
                let matches = matchingModes(in: inventory, width: width, height: resolved.totalHeight)
                guard matches.contains(where: { $0.isUsableForDesktopGUI() }) else {
                    let available = inventory.map {
                        ["width": $0.width, "height": $0.height, "pixel_width": $0.pixelWidth,
                         "pixel_height": $0.pixelHeight, "hz": $0.refreshRate,
                         "usable": $0.isUsableForDesktopGUI(), "flags": $0.ioFlags] as [String: Any]
                    }
                    Diagnostics.record("unsupported-workspace-mode", ["display_id": desktop.id,
                        "requested_width": width, "requested_height": resolved.totalHeight, "modes": available])
                    throw unsupportedMode(width: width, height: resolved.totalHeight, roleIndex: index)
                }
            }
        }
    }

    /// Enumeration is read-only here. Known-unusable preset modes can be rejected
    /// during inspection, before fitting windows or retiring a healthy feed.
    static func rejectKnownUnsupportedModes(_ desktops: [VirtualDesktop], resolved: Geometry.Resolved) throws {
        for (index, desktop) in desktops.enumerated() {
            let width = resolved.widths[index]
            let matching = matchingModes(in: allModes(desktop), width: width, height: resolved.totalHeight)
            if !matching.isEmpty && !matching.contains(where: { $0.isUsableForDesktopGUI() }) {
                throw unsupportedMode(width: width, height: resolved.totalHeight, roleIndex: index)
            }
        }
    }

    static func mode(_ desktop: VirtualDesktop, width: Int, height: Int,
                     refreshRate: SessionRefreshRate) throws -> CGDisplayMode {
        guard let found = matchingModes(in: allModes(desktop), width: width, height: height)
            .first(where: { $0.isUsableForDesktopGUI() && refreshRate.matches($0.refreshRate) }) else {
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
                          mode desired: WorkspaceMode, resolved: Geometry.Resolved,
                          refreshRate: SessionRefreshRate, laptopOrigin: CGPoint? = nil,
                          placement: SessionDesktopLayout? = nil,
                          settleCarrier: () throws -> Void = {},
                          checkAttachment: () throws -> Void) throws {
        guard desktops.count == 2, CGDisplayIsBuiltin(laptop) != 0,
              desktops.allSatisfy({ CGDisplayIsOnline($0.id) != 0 }) else {
            throw SplitError("Retained display ownership is incomplete.")
        }
        let primary = desktops[0].id, side = desktops[1].id
        let split = desired == .split
        let tw = resolved.totalWidth, th = resolved.totalHeight
        let pw = resolved.presentationWidth, prw = resolved.privateWidth
        try validateModes(desktops, resolved: resolved)
        let selected = placement?.normalized()
        try SessionTopologySequence.run(unmirror: CGDisplayMirrorsDisplay(side) != 0,
            mirror: !split, checkOwnership: checkAttachment, commit: { step in
            switch step {
            case .unmirror:
                try transaction { try check(CGConfigureDisplayMirrorOfDisplay($0, side, 0)) }
            case .mirror:
                try transaction { try check(CGConfigureDisplayMirrorOfDisplay($0, side, primary)) }
            case .modesAndOrigins:
                // Unmirroring can rebuild the mode inventory. Resolve current mode
                // objects after that transaction, not while Private is a follower.
                let mainMode = try mode(desktops[0], width: split ? pw : tw, height: th, refreshRate: refreshRate)
                let privateMode = try mode(desktops[1], width: split ? prw : tw, height: th, refreshRate: refreshRate)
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
                        let origin = selected?.privateDesktop.origin ?? CGPoint(x: CGFloat(pw), y: 0)
                        try check(CGConfigureDisplayOrigin(config, side, Int32(origin.x), Int32(origin.y)))
                    }
                }
            }
        }, settleCarrier: settleCarrier)
    }

    static func observed(_ desktops: [VirtualDesktop], laptop: CGDirectDisplayID,
                         resolved: Geometry.Resolved,
                         refreshRate: SessionRefreshRate) -> WorkspaceMode? {
        guard desktops.count == 2 else { return nil }
        let primary = desktops[0].id, side = desktops[1].id
        let tw = resolved.totalWidth, th = resolved.totalHeight
        let pw = resolved.presentationWidth, prw = resolved.privateWidth
        let online = Set(onlineDisplays())
        guard online.contains(laptop), online.contains(primary), online.contains(side),
              [laptop, primary, side].contains(CGMainDisplayID()), CGDisplayMirrorsDisplay(primary) == 0,
              CGDisplayIsInMirrorSet(laptop) == 0,
              let actual = CGDisplayCopyDisplayMode(primary),
              actual.pixelWidth == actual.width, actual.height == th,
               actual.pixelHeight == th, refreshRate.matches(actual.refreshRate),
               let privateMode = CGDisplayCopyDisplayMode(side),
               refreshRate.matches(privateMode.refreshRate) else { return nil }
        let usableScreens = screens()
        if usableScreens.contains(laptop), usableScreens.contains(primary),
           !usableScreens.contains(side), actual.width == tw,
            CGDisplayBounds(primary).size == CGSize(width: tw, height: th),
            CGDisplayMirrorsDisplay(side) == primary,
            privateMode.width == tw, privateMode.pixelWidth == tw,
            privateMode.height == th, privateMode.pixelHeight == th { return .full }
        if usableScreens.contains(laptop), usableScreens.contains(primary), usableScreens.contains(side),
            actual.width == pw,
           CGDisplayIsInMirrorSet(primary) == 0, CGDisplayIsInMirrorSet(side) == 0,
            CGDisplayBounds(primary).size == CGSize(width: pw, height: th),
            CGDisplayBounds(side).size == CGSize(width: prw, height: th),
             privateMode.width == prw, privateMode.height == th,
             privateMode.pixelWidth == prw, privateMode.pixelHeight == th { return .split }
        return nil
    }

    static func layout(_ desktops: [VirtualDesktop], laptop: CGDirectDisplayID,
                       resolved: Geometry.Resolved,
                       refreshRate: SessionRefreshRate) -> SessionDesktopLayout? {
        guard let mode = observed(desktops, laptop: laptop, resolved: resolved, refreshRate: refreshRate) else { return nil }
        let primary: SessionDesktopRole = CGMainDisplayID() == laptop ? .laptop :
            (CGMainDisplayID() == desktops[1].id ? .privateDesktop : .presentation)
        return SessionDesktopLayout(mode: mode, presentation: desktops[0].bounds,
            privateDesktop: desktops[1].bounds, laptop: CGDisplayBounds(laptop),
            primary: primary, resolved: resolved)
    }

    static func usable(_ id: CGDirectDisplayID) -> CGRect {
        let screen = NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
        }
        return screen.map { cocoaRect($0.visibleFrame) } ?? CGDisplayBounds(id).insetBy(dx: 0, dy: 28)
    }
}
