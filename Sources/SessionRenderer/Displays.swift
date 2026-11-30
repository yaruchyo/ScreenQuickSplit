import AppKit
import CoreGraphics
import SessionCore
import OutputBridge
import ScreenQuickSplitProtocol

let virtualVendor: UInt32 = 0xD051

func onlineDisplays() -> [CGDirectDisplayID] {
    var ids = [CGDirectDisplayID](repeating: 0, count: 32)
    var count: UInt32 = 0
    guard CGGetOnlineDisplayList(32, &ids, &count) == .success else { return [] }
    return Array(ids.prefix(Int(count)))
}

func displayJSON(_ id: CGDirectDisplayID) -> [String: Any] {
    let b = CGDisplayBounds(id)
    let mode = CGDisplayCopyDisplayMode(id)
    return ["id": id, "serial": CGDisplaySerialNumber(id), "vendor": CGDisplayVendorNumber(id),
            "width": CGDisplayPixelsWide(id), "height": CGDisplayPixelsHigh(id),
            "logical_width": b.width, "logical_height": b.height,
            "x": b.minX, "y": b.minY, "hz": mode?.refreshRate ?? 0,
            "active": CGDisplayIsActive(id) != 0, "mirrored": CGDisplayIsInMirrorSet(id) != 0]
}

func cocoaRect(_ rect: CGRect) -> CGRect {
    CGRect(x: rect.minX, y: CGDisplayBounds(CGMainDisplayID()).height - rect.maxY,
           width: rect.width, height: rect.height)
}

struct PhysicalConfiguration {
    struct Entry {
        let id: CGDirectDisplayID
        let serial: UInt32
        let vendor: UInt32
        let bounds: CGRect
        let mirror: CGDirectDisplayID
        let mode: CGDisplayMode?
    }
    let entries: [Entry]

    init(entries: [Entry]) { self.entries = entries }

    init() {
        entries = onlineDisplays().filter { CGDisplayVendorNumber($0) != virtualVendor }.map {
            Entry(id: $0, serial: CGDisplaySerialNumber($0), vendor: CGDisplayVendorNumber($0),
                  bounds: CGDisplayBounds($0), mirror: CGDisplayMirrorsDisplay($0),
                  mode: CGDisplayCopyDisplayMode($0))
        }
    }

    func restore() throws {
        let online = Set(onlineDisplays())
        guard entries.allSatisfy({ online.contains($0.id) &&
            CGDisplaySerialNumber($0.id) == $0.serial && CGDisplayVendorNumber($0.id) == $0.vendor }) else {
            throw SplitError("A physical display changed during preparation. Reconnect and Prepare again.")
        }
        var transaction: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&transaction) == .success, let config = transaction else {
            throw SplitError("macOS could not start a display arrangement transaction.")
        }
        var completed = false
        defer { if !completed { CGCancelDisplayConfiguration(config) } }
        func check(_ error: CGError) throws {
            if error != .success { throw SplitError("macOS display arrangement failed (\(error.rawValue)).") }
        }
        for entry in entries {
            if let mode = entry.mode, let now = CGDisplayCopyDisplayMode(entry.id),
               now.width != mode.width || now.height != mode.height ||
               now.pixelWidth != mode.pixelWidth || now.pixelHeight != mode.pixelHeight ||
               abs(now.refreshRate - mode.refreshRate) > 0.1 {
                try check(CGConfigureDisplayWithDisplayMode(config, entry.id, mode, nil))
            }
            try check(CGConfigureDisplayOrigin(config, entry.id, Int32(entry.bounds.minX), Int32(entry.bounds.minY)))
            if CGDisplayMirrorsDisplay(entry.id) != entry.mirror {
                try check(CGConfigureDisplayMirrorOfDisplay(config, entry.id, entry.mirror))
            }
        }
        let result = CGCompleteDisplayConfiguration(config, .forSession)
        completed = true // Completion consumes the transaction even on failure.
        try check(result)
    }

    func preserved(relativeTo anchor: CGDirectDisplayID? = nil) -> Bool {
        preserved(comparedTo: PhysicalConfiguration(), relativeTo: anchor)
    }

    func preserved(comparedTo current: PhysicalConfiguration, relativeTo anchor: CGDirectDisplayID? = nil) -> Bool {
        guard Set(entries.map(\.id)) == Set(current.entries.map(\.id)) else { return false }
        var savedOrigin = CGPoint.zero, currentOrigin = CGPoint.zero
        if let anchor {
            guard let saved = entries.first(where: { $0.id == anchor }),
                  let now = current.entries.first(where: { $0.id == anchor }) else { return false }
            savedOrigin = saved.bounds.origin; currentOrigin = now.bounds.origin
        }
        return entries.allSatisfy { e in
            guard let now = current.entries.first(where: { $0.id == e.id }),
                  now.serial == e.serial, now.vendor == e.vendor,
                  Geometry.close(now.bounds.offsetBy(dx: -currentOrigin.x, dy: -currentOrigin.y),
                                 e.bounds.offsetBy(dx: -savedOrigin.x, dy: -savedOrigin.y)),
                  now.mirror == e.mirror else { return false }
            guard let expected = e.mode else { return now.mode == nil }
            guard let actual = now.mode else { return false }
            return actual.pixelWidth == expected.pixelWidth && actual.pixelHeight == expected.pixelHeight &&
                actual.width == expected.width && actual.height == expected.height &&
                abs(actual.refreshRate - expected.refreshRate) < 0.1
        }
    }
}

@MainActor
final class VirtualDesktop {
    private static let eventQueue = DispatchQueue(label: "local.screenquicksplit.virtual-display-events")
    let display: CGVirtualDisplay
    let width: Int
    let name: String
    var id: CGDirectDisplayID { display.displayID }
    var bounds: CGRect { CGDisplayBounds(id) }

    static func checkRuntime() throws {
        let required: [String: [String]] = [
            "CGVirtualDisplayDescriptor": ["setName:", "setQueue:", "setMaxPixelsWide:",
                "setMaxPixelsHigh:", "setSizeInMillimeters:", "setVendorID:", "setProductID:", "setSerialNum:",
                "setWhitePoint:", "setRedPrimary:", "setGreenPrimary:", "setBluePrimary:"],
            "CGVirtualDisplay": ["initWithDescriptor:", "applySettings:", "displayID"],
            "CGVirtualDisplaySettings": ["setModes:", "setHiDPI:"],
            "CGVirtualDisplayMode": ["initWithWidth:height:refreshRate:"]
        ]
        for (name, selectors) in required {
            guard let type = NSClassFromString(name) else { throw SplitError("Virtual displays are unavailable on this macOS (\(name)).") }
            for selector in selectors where class_getInstanceMethod(type, NSSelectorFromString(selector)) == nil {
                throw SplitError("This macOS changed its virtual-display API (\(name).\(selector)).")
            }
        }
    }

    init(index: Int, supportsFullWidth: Bool = false,
         refreshRate: SessionRefreshRate) throws {
        width = Geometry.widths[index]
        name = index == 0 ? ProductIdentity.presentationName : ProductIdentity.privateName
        let descriptor = CGVirtualDisplayDescriptor()
        descriptor.name = name
        descriptor.queue = Self.eventQueue
        // Explicit SDR chromaticities; avoid underspecified colour metadata during
        // virtual-display registration. IOSurfaces still use SCK's colour handling.
        descriptor.whitePoint = CGPoint(x: 0.3127, y: 0.3290)
        descriptor.redPrimary = CGPoint(x: 0.64, y: 0.33)
        descriptor.greenPrimary = CGPoint(x: 0.30, y: 0.60)
        descriptor.bluePrimary = CGPoint(x: 0.15, y: 0.06)
        descriptor.maxPixelsWide = UInt32(supportsFullWidth ? 3440 : width)
        descriptor.maxPixelsHigh = UInt32(Geometry.height)
        descriptor.sizeInMillimeters = CGSize(width: Double(width) * 0.2325, height: 334.8)
        descriptor.vendorID = virtualVendor
        // Persistent monitor identity, distinct per role and stable across helper
        // launches and Full/Split. Random IDs accumulate ICC profiles in ColorSync.
        descriptor.productID = 0x5351 + UInt32(index)
        descriptor.serialNum = UInt32(index + 1)
        guard let created = CGVirtualDisplay(descriptor: descriptor) else {
            throw SplitError("macOS refused to create \(name).")
        }
        display = created
        let settings = CGVirtualDisplaySettings()
        settings.hiDPI = 0
        let widths = supportsFullWidth ? [width, 3440] : [width]
        // The private declaration imports modes as [Any]; explicitly flatten the
        // typed list rather than selecting Swift's optional flatMap overload.
        let modes: [CGVirtualDisplayMode] = refreshRate.candidates.flatMap { rate -> [CGVirtualDisplayMode] in
            widths.map { CGVirtualDisplayMode(width: UInt32($0), height: 1440,
                                             refreshRate: Double(rate.rawValue)) }
        }
        settings.modes = modes
        if display.apply(settings) { return }
        // Retry only mode registration, on the same owned object, before attach
        // or window placement. Other preparation failures use normal rollback.
        if refreshRate == .hz120 {
            settings.modes = widths.map {
                CGVirtualDisplayMode(width: UInt32($0), height: 1440, refreshRate: 60)
            }
            if display.apply(settings) {
                Diagnostics.record("virtual-refresh-rate-fallback", ["display_id": id,
                    "requested_hz": refreshRate.rawValue, "registered_hz": 60,
                    "reason": "macOS rejected the high-refresh mode list"])
                return
            }
        }
        throw SplitError("macOS rejected the virtual display mode.")
    }

}
