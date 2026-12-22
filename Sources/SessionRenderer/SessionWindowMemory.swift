import AppKit
import SessionCore

struct ParkedWindowRecord: Codable, Equatable, Sendable {
    let pid: Int32
    let windowID: UInt32
    let privateLocal: [Double]
    let laptopLocal: [Double]
    let monitorSerial: UInt32
    let bootSession: String

    var privateRect: CGRect? { Self.rect(privateLocal) }
    var laptopRect: CGRect? { Self.rect(laptopLocal) }

    static func encode(_ rect: CGRect) -> [Double] {
        [Double(rect.minX), Double(rect.minY), Double(rect.width), Double(rect.height)]
    }

    private static func rect(_ values: [Double]) -> CGRect? {
        guard values.count == 4, values.allSatisfy(\.isFinite), values[2] > 0, values[3] > 0 else { return nil }
        return CGRect(x: values[0], y: values[1], width: values[2], height: values[3])
    }
}

/// Ephemeral one-shot handoff across genuine native Off renderer restarts.
/// Never retains virtual displays or matches windows by title/PID alone.
struct ParkedWindowStore {
    let directory: URL
    let bootSession: () -> String?

    init(directory: URL = Diagnostics.directory, bootSession: @escaping () -> String? = Self.currentBootSession) {
        self.directory = directory; self.bootSession = bootSession
    }

    private var fileURL: URL { directory.appendingPathComponent("parked-windows.json") }

    static func currentBootSession() -> String? {
        var buffer = [CChar](repeating: 0, count: 128)
        var size = buffer.count
        guard sysctlbyname("kern.bootsessionuuid", &buffer, &size, nil, 0) == 0 else { return nil }
        let value = String(cString: buffer)
        return value.isEmpty ? nil : value
    }

    func save(_ records: [ParkedWindowRecord]) {
        clear()
        let bounded = Array(records.prefix(32))
        guard !bounded.isEmpty, let data = try? JSONEncoder().encode(bounded) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let fd = open(fileURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == getuid() else { return }
        data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(fd, base.advanced(by: offset), bytes.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { break }
                offset += count
            }
        }
    }

    func consume(monitorSerial: UInt32) -> [ParkedWindowRecord] {
        defer { clear() }
        guard monitorSerial != 0, let session = bootSession() else { return [] }
        let fd = open(fileURL.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return [] }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == getuid(),
              (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1,
              info.st_mode & 0o077 == 0, info.st_size > 0, info.st_size <= 65_536 else { return [] }
        var data = Data(count: Int(info.st_size))
        let readCount = data.withUnsafeMutableBytes { bytes -> Int in
            guard let base = bytes.baseAddress else { return -1 }
            return Darwin.read(fd, base, Int(info.st_size))
        }
        guard readCount == Int(info.st_size),
              let records = try? JSONDecoder().decode([ParkedWindowRecord].self, from: data) else { return [] }
        return records.filter { $0.monitorSerial == monitorSerial && $0.bootSession == session }
    }

    func clear() { _ = unlink(fileURL.path) }
}

/// Records intent per AX window, never per application. Temporary placement is
/// restored only if the user left the window at the accepted temporary rectangle.
@MainActor
final class SessionWindowMemory {
    struct Saved {
        let window: ManagedWindow
        let original: CGRect
        let temporary: CGRect
        var role: SessionDesktopRole = .presentation
    }
    struct Initial {
        let window: ManagedWindow
        let physicalID: CGDirectDisplayID
        let local: CGRect
    }
    var initial: [Initial] = []
    var parked: [Saved] = []
    var fitted: [Saved] = []
    var before: [(ManagedWindow, CGRect)] = []
    private var destinations: [WindowPlacementTarget] = []
    private var parkedPrivateBounds: CGRect?
    private var plannedWindows: [ManagedWindow] = []
    private var plannedCurrent: SessionDesktopLayout?
    private var plannedTarget: SessionDesktopLayout?
    private var warningApplications = Set<String>()
    var warning: String? {
        warningApplications.isEmpty ? nil : "Workspace ready. Some window positions could not be restored in \(warningApplications.sorted().joined(separator: ", "))."
    }

    func checkpoint(_ config: PhysicalConfiguration, dell: CGDirectDisplayID) async throws {
        warningApplications = []
        let required = config.entries.filter { $0.id == dell }.map(\.bounds)
        let inspection = try await WindowAccess.inspect(in: config.entries.map(\.bounds),
            requirements: required.map { WindowRelocationRequirement(source: $0) })
        noteSkipped(inspection.skippedApplications)
        let windows = inspection.windows
        try requireWindowed(windows.filter { window in required.contains { Geometry.containsCenter($0, window.frame) } })
        initial = windows.compactMap { window in
            guard let screen = config.entries.first(where: { Geometry.containsCenter($0.bounds, window.frame) }) else { return nil }
            return Initial(window: window, physicalID: screen.id,
                           local: window.frame.offsetBy(dx: -screen.bounds.minX, dy: -screen.bounds.minY))
        }
    }

    func initialPlacement(dell: CGDirectDisplayID, presentation: CGDirectDisplayID,
                          privateDesktop: CGDirectDisplayID? = nil, laptop: CGDirectDisplayID? = nil,
                          physicalWidth: Int, parked: [ParkedWindowRecord] = []) async throws {
        let parkedIndex: [(ParkedWindowRecord, CGRect, CGRect)] = parked.compactMap { record in
            guard let priv = record.privateRect, let lap = record.laptopRect else { return nil }
            return (record, priv, lap)
        }
        let targets = initial.map { entry -> WindowPlacementTarget in
            if entry.physicalID == laptop, let privateDesktop, let wid = entry.window.windowID {
                let matches = parkedIndex.filter { $0.0.pid == entry.window.pid && $0.0.windowID == wid }
                if matches.count == 1, let (_, privLocal, lapLocal) = matches.first,
                   Geometry.close(entry.local, lapLocal) {
                    let bounds = CGDisplayBounds(privateDesktop)
                    let restored = Self.restoredPrivateFrame(local: privLocal, destination: bounds)
                    return WindowPlacementTarget(window: entry.window, frame: restored,
                                                 destination: bounds, required: false)
                }
            }
            let id = entry.physicalID == dell ? presentation : entry.physicalID
            let bounds = CGDisplayBounds(id)
            let frame = Self.initialFrame(local: entry.local, destination: bounds,
                                          relocating: entry.physicalID == dell, physicalWidth: physicalWidth)
            return WindowPlacementTarget(window: entry.window,
                frame: frame,
                destination: bounds, required: entry.physicalID == dell)
        }
        let accepted = try await applyPlacement(targets)
        fitted = zip(initial, targets).compactMap { entry, target in
            guard entry.physicalID == dell, let bounds = target.destination,
                  bounds.width < CGFloat(physicalWidth),
                  let placed = accepted[entry.window.token.id] else { return nil }
            let original = entry.local.offsetBy(dx: bounds.minX, dy: bounds.minY)
            guard !Geometry.close(original, placed) else { return nil }
            return Saved(window: entry.window, original: original, temporary: placed)
        }
    }

    /// Restore an evacuated Private window into the current Private desktop,
    /// clamping/fitting if the split ratio changed since Off.
    static func restoredPrivateFrame(local: CGRect, destination: CGRect) -> CGRect {
        var translated = local.offsetBy(dx: destination.minX, dy: destination.minY)
        translated.size.width = min(local.width, destination.width)
        translated.size.height = min(local.height, destination.height)
        return Geometry.clamp(translated, to: destination)
    }

    /// Direct Split skips the Full-to-Split fitting pass. Shrink only windows
    /// that fit the physical width but cannot fit the narrower Presentation.
    static func initialFrame(local: CGRect, destination: CGRect, relocating: Bool,
                             physicalWidth: Int? = nil) -> CGRect {
        var translated = local.offsetBy(dx: destination.minX, dy: destination.minY)
        guard relocating else { return translated }
        if let physicalWidth, local.width <= CGFloat(physicalWidth) {
            translated.size.width = min(local.width, destination.width)
        }
        return Geometry.clamp(translated, to: destination)
    }

    private func requireWindowed(_ windows: [ManagedWindow]) throws {
        guard !windows.contains(where: { $0.fullScreen }) else {
            throw SplitError("Leave native fullscreen before changing workspace topology.")
        }
    }

    func inspectBefore(_ desired: WorkspaceMode, current: SessionDesktopLayout,
                       target: SessionDesktopLayout) async throws {
        plannedCurrent = nil; plannedTarget = nil; plannedWindows = []
        warningApplications = []
        let roles: [SessionDesktopRole] = current.mode == .split
            ? [.presentation, .privateDesktop, .laptop] : [.presentation, .laptop]
        let affected = roles.filter { current.requiresWindowRelocation($0, to: target) }
        let inspected = roles.filter { $0 != .laptop || affected.contains($0) || !parked.isEmpty }
        let requirements = affected.compactMap { current.windowRequirement($0, to: target) }
        let inspection = try await WindowAccess.inspect(in: inspected.map { current.rect($0) },
            requirements: requirements, requiredWindows: parked.map(\.window))
        noteSkipped(inspection.skippedApplications)
        try requireWindowed(inspection.windows.filter { window in
            requirements.contains { $0.requiresMove(window.frame) }
        })
        plannedWindows = inspection.windows
        plannedCurrent = current; plannedTarget = target
    }

    func beforeSwitch(_ desired: WorkspaceMode, desktops: [VirtualDesktop], laptop: CGDirectDisplayID,
                      currentLayout: SessionDesktopLayout, targetLayout: SessionDesktopLayout) async throws {
        guard plannedCurrent == currentLayout, plannedTarget == targetLayout else {
            throw SplitError("The desktop arrangement changed after window inspection. Retry the switch.")
        }
        let primary = desktops[0].bounds
        let side = desired == .full ? desktops[1].bounds : .zero
        let windows = plannedWindows
        plannedCurrent = nil; plannedTarget = nil; plannedWindows = []
        if currentLayout.mode == .split, desired == .split {
            try await resizeSplit(windows, current: currentLayout, target: targetLayout)
            return
        }
        before = windows.map { ($0, $0.frame) }
        destinations = before.map { window, frame in
            guard let role = currentLayout.owner(of: frame) else { return WindowPlacementTarget(window: window, frame: frame, required: false) }
            return WindowPlacementTarget(window: window,
                frame: currentLayout.rebased(frame, role: role, to: targetLayout), destination: targetLayout.rect(role),
                required: currentLayout.windowRequirement(role, to: targetLayout)?.requiresMove(frame) ?? false)
        }
        let restores = (desired == .split ? parked : fitted.filter { $0.role == .presentation }).filter { entry in
            windows.contains { WindowAccess.same($0, entry.window) && Geometry.close($0.frame, entry.temporary) }
        }
        let pw = targetLayout.presentation.width
        let fitting = CGRect(x: primary.minX, y: primary.minY + 28,
                              width: pw, height: primary.height - 28)
        let moving = windows.filter {
            desired == .full ? Geometry.containsCenter(side, $0.frame) :
                (Geometry.containsCenter(primary, $0.frame) &&
                    !Geometry.contained($0.frame, in: fitting))
        }
        // Only these windows can receive setters before topology changes. A failed
        // required move must not turn unrelated position memories into rollback work.
        before = moving.map { ($0, $0.frame) }
        let destination = desired == .full ? SessionTopology.usable(laptop) :
            fitting
        let placement = try await WindowAccess.place(moving, from: desired == .full ? side : primary, into: destination)
        if !placement.pending.isEmpty {
            try await restoreBeforeFailure("Window placement failed before topology change: \(WindowAccess.applications(placement.pending)).")
        }
        recordConstrained(placement, targets: moving)
        var saved: [Saved] = []
        for window in moving {
            if placement.closed.contains(window.token.id) { continue }
            guard let accepted = placement.accepted[window.token.id] else {
                try await restoreBeforeFailure("Cannot verify temporary window placement in \(window.appName).")
            }
            let role: SessionDesktopRole = desired == .full ? .laptop : .presentation
            let final = currentLayout.rebased(accepted, role: role, to: targetLayout)
            let original = desired == .split ? currentLayout.rebased(
                window.frame, role: .presentation, to: targetLayout) : window.frame
            saved.append(Saved(window: window, original: original, temporary: final))
            destinations.removeAll { WindowAccess.same($0.window, window) }
            destinations.append(WindowPlacementTarget(window: window, frame: final, destination: targetLayout.rect(role)))
        }
        for entry in restores {
            destinations.removeAll { WindowAccess.same($0.window, entry.window) }
            let original: CGRect
            if desired == .split, let old = parkedPrivateBounds {
                original = entry.original.offsetBy(dx: targetLayout.privateDesktop.minX - old.minX,
                                                   dy: targetLayout.privateDesktop.minY - old.minY)
            } else {
                original = currentLayout.rebased(entry.original, role: .presentation, to: targetLayout)
            }
            // Private recovery is mandatory and fitted to its possibly smaller
            // desktop. Presentation re-expansion remains best-effort.
            let restored = desired == .split ? Geometry.fit(original, from: targetLayout.privateDesktop,
                                                             to: targetLayout.privateDesktop) : original
            destinations.append(WindowPlacementTarget(window: entry.window, frame: restored,
                destination: desired == .split ? targetLayout.privateDesktop : targetLayout.presentation,
                required: desired == .split))
        }
        if desired == .full { parked = saved; parkedPrivateBounds = side; fitted = [] }
        else { fitted = saved; parked = [] }
    }

    /// Resize both existing desktops, retaining original intent only while the user
    /// leaves a constrained window at the position we accepted on the last switch.
    private func resizeSplit(_ windows: [ManagedWindow], current: SessionDesktopLayout,
                             target: SessionDesktopLayout) async throws {
        destinations = []; before = []
        var nextMemory: [Saved] = []
        var shrinks: [WindowPlacementTarget] = []
        for window in windows {
            guard let role = current.owner(of: window.frame), role != .laptop else { continue }
            let old = current.rect(role), new = target.rect(role)
            let remembered = fitted.first {
                $0.role == role && WindowAccess.same($0.window, window) && Geometry.close(window.frame, $0.temporary)
            }
            let intended = remembered?.original ?? window.frame
            let translated = current.rebased(intended, role: role, to: target)
            let usable = CGRect(x: new.minX, y: new.minY + 28, width: new.width, height: new.height - 28)
            let final = Geometry.fit(translated, from: usable, to: usable)
            if final.width < window.frame.width || final.height < window.frame.height {
                // Shrink before moving the desktop boundary; keep it on the old desktop.
                let temporary = Geometry.clamp(CGRect(origin: window.frame.origin, size: final.size), to: old)
                before.append((window, window.frame))
                shrinks.append(WindowPlacementTarget(window: window, frame: temporary, destination: old))
            }
            destinations.append(WindowPlacementTarget(window: window, frame: final, destination: new,
                required: current.windowRequirement(role, to: target)?.requiresMove(window.frame) ?? false))
            if !Geometry.close(final, translated) {
                nextMemory.append(Saved(window: window, original: translated, temporary: final, role: role))
            }
        }
        // One bounded AX operation for the batch, with rollback limited to the
        // windows that could receive setters. Planning above has no side effects.
        do {
            _ = try await applyPlacement(shrinks)
        } catch {
            try await restoreBeforeFailure(error.localizedDescription)
        }
        fitted = nextMemory
    }

    func afterSwitch() async throws {
        let accepted = try await applyPlacement(destinations)
        // Preserve the actual accepted rectangle, not a claimed exact target.
        // Otherwise a constrained application can never match restoration intent.
        parked = parked.map { Saved(window: $0.window, original: $0.original,
            temporary: accepted[$0.window.token.id] ?? $0.temporary) }
        fitted = fitted.map { Saved(window: $0.window, original: $0.original,
            temporary: accepted[$0.window.token.id] ?? $0.temporary, role: $0.role) }
    }

    func rebaseTemporaryLaptop(dx: CGFloat, dy: CGFloat) {
        parked = parked.map { Saved(window: $0.window, original: $0.original,
            temporary: $0.temporary.offsetBy(dx: dx, dy: dy)) }
    }

    /// Settings already moves user windows. Rebase memory only; never replay old
    /// global AX coordinates over the arrangement the user just chose.
    func rebaseForArrangement(from old: SessionDesktopLayout, to next: SessionDesktopLayout) {
        rebaseTemporaryLaptop(dx: next.laptop.minX - old.laptop.minX,
                              dy: next.laptop.minY - old.laptop.minY)
        fitted = fitted.map { Saved(window: $0.window,
            original: old.rebased($0.original, role: $0.role, to: next),
            temporary: old.rebased($0.temporary, role: $0.role, to: next), role: $0.role) }
    }

    /// Avoid proportionally stretching Presentation windows across the wider Dell
    /// during Off evacuation; restore unchanged fitted widths and keep display-local
    /// coordinates (clamped into usable bounds) instead of drifting across cycles.
    static func evacuationFrame(windowFrame: CGRect, sourceBounds: CGRect, targetDisplayBounds: CGRect,
                                targetUsableBounds: CGRect, privateWindow: Bool,
                                fittedOriginal: CGRect? = nil, fittedTemporary: CGRect? = nil) -> CGRect {
        if privateWindow || targetUsableBounds.width < sourceBounds.width {
            return Geometry.fit(windowFrame, from: sourceBounds, to: targetUsableBounds)
        }
        let base: CGRect
        if let fittedOriginal, let fittedTemporary, Geometry.close(windowFrame, fittedTemporary) {
            base = fittedOriginal
        } else {
            base = windowFrame
        }
        let local = base.offsetBy(dx: -sourceBounds.minX, dy: -sourceBounds.minY)
        var translated = local.offsetBy(dx: targetDisplayBounds.minX, dy: targetDisplayBounds.minY)
        translated.size.width = min(translated.width, targetUsableBounds.width)
        translated.size.height = min(translated.height, targetUsableBounds.height)
        return Geometry.clamp(translated, to: targetUsableBounds)
    }

    @discardableResult
    func evacuate(desktops: [VirtualDesktop], dell: CGDirectDisplayID, laptop: CGDirectDisplayID,
                  monitorSerial: UInt32 = 0, bootSession: String? = ParkedWindowStore.currentBootSession()) async throws -> [ParkedWindowRecord] {
        let active = desktops.filter { CGDisplayIsActive($0.id) != 0 && CGDisplayMirrorsDisplay($0.id) == 0 }
        let windows = try await WindowAccess.windows(in: active.map { $0.bounds })
        try requireWindowed(windows)
        var privateSources: [UUID: CGRect] = [:]
        let targets = windows.map { window -> WindowPlacementTarget in
            let source = active.first { Geometry.containsCenter($0.bounds, window.frame) }
            let sourceBounds = source?.bounds ?? SessionTopology.usable(dell)
            let privateWindow = source?.id == desktops.last?.id
            if privateWindow { privateSources[window.token.id] = sourceBounds }
            let targetDisplay = privateWindow ? laptop : dell
            let target = SessionTopology.usable(targetDisplay)
            let saved = privateWindow ? nil : fitted.first { WindowAccess.same($0.window, window) }
            let frame = Self.evacuationFrame(windowFrame: window.frame, sourceBounds: sourceBounds,
                                             targetDisplayBounds: CGDisplayBounds(targetDisplay),
                                             targetUsableBounds: target, privateWindow: privateWindow,
                                             fittedOriginal: saved?.original, fittedTemporary: saved?.temporary)
            return WindowPlacementTarget(window: window, frame: frame, destination: target)
        }
        let result = try await WindowAccess.apply(targets)
        recordConstrained(result, targets: windows)
        if !result.pending.isEmpty {
            throw SplitError("Window evacuation failed in \(WindowAccess.applications(result.pending)); retained desktops remain available.")
        }
        guard monitorSerial != 0, let bootSession else { return [] }
        let laptopBounds = CGDisplayBounds(laptop)
        return windows.compactMap { window in
            guard let sourceBounds = privateSources[window.token.id],
                  let wid = window.windowID, wid != 0,
                  !result.closed.contains(window.token.id),
                  let accepted = result.accepted[window.token.id] else { return nil }
            let privateLocal = window.frame.offsetBy(dx: -sourceBounds.minX, dy: -sourceBounds.minY)
            let laptopLocal = accepted.offsetBy(dx: -laptopBounds.minX, dy: -laptopBounds.minY)
            return ParkedWindowRecord(pid: window.pid, windowID: wid,
                                      privateLocal: ParkedWindowRecord.encode(privateLocal),
                                      laptopLocal: ParkedWindowRecord.encode(laptopLocal),
                                      monitorSerial: monitorSerial, bootSession: bootSession)
        }
    }

    func apply(_ targets: [(ManagedWindow, CGRect)], required: Bool = true) async throws {
        _ = try await applyPlacement(targets.map { WindowPlacementTarget(window: $0.0, frame: $0.1, required: required) })
    }

    private func applyPlacement(_ targets: [WindowPlacementTarget]) async throws -> [UUID: CGRect] {
        let mandatory = targets.filter(\.required)
        let result = try await WindowAccess.apply(mandatory)
        recordConstrained(result, targets: mandatory.map(\.window))
        guard result.pending.isEmpty else {
            throw SplitError("Required window placement could not be verified: \(WindowAccess.applications(result.pending)).")
        }
        let optional = targets.filter { !$0.required }
        let assistance = try await WindowAccess.apply(optional, timeout: 0.5)
        noteSkipped(assistance.pending.map(\.appName))
        return result.accepted.merging(assistance.accepted) { _, next in next }
    }

    func noteSkipped(_ applications: [String]) {
        guard !applications.isEmpty else { return }
        warningApplications.formUnion(applications)
        Diagnostics.record("optional-window-placement-skipped", ["applications": applications.sorted()])
    }

    private func restoreBeforeFailure(_ message: String) async throws -> Never {
        do { try await apply(before) }
        catch { throw SplitError("\(message) Restoration also needs recovery: \(error.localizedDescription)") }
        throw SplitError(message)
    }

    private func recordConstrained(_ result: WindowPlacementResult, targets: [ManagedWindow]) {
        guard !result.constrained.isEmpty else { return }
        Diagnostics.record("window-placement-constrained-size", [
            "applications": WindowAccess.applications(targets.filter { result.constrained.contains($0.token.id) }),
            "exact_geometry": false, "contained_in_intended_desktop": true,
        ])
    }
}
