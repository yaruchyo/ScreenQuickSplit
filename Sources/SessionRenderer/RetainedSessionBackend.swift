import AppKit
import ScreenCaptureKit
import SessionCore
import OutputBridge
import struct ScreenQuickSplitProtocol.SplitConfiguration

@MainActor
final class RetainedSessionBackend: SessionBackend {
    let attachment: any NativeOutputAttachment
    let memory = SessionWindowMemory()
    let input = SessionInputObservation()
    private let parkedStore = ParkedWindowStore()
    var target: CGDirectDisplayID?
    var splitConfig: SplitConfiguration = .default
    private var targetSerial: UInt32?
    private var targetVendor: UInt32?
    private var targetModel: UInt32?
    private(set) var resolved: Geometry.Resolved?
    private var laptop: CGDirectDisplayID?
    private var original: PhysicalConfiguration?
    private var desktops: [VirtualDesktop] = []
    private var carrier: SessionCarrier?
    private var carrierFrame: CGRect?
    private var carrierNumber: Int?
    private var composite: SessionComposite?
    private var feeds: [SessionFeed] = []
    private var pendingFeeds: [SessionFeed] = []
    private var retiringFeeds: [SessionFeed] = []
    private let publication = PublicationGate()
    private var decisionDepth = 0
    private var decisionAttachment: AttachmentSnapshot?
    private var decisionObservation: SessionObservation?
    private var decisionLayout: SessionDesktopLayout?
    private var hasDecisionLayout = false
    private var publishedMode: WorkspaceMode?
    private var publishedGeometry: Geometry.Resolved?
    private var physicalRecord: [String: Any]?
    private var requestedRefreshRate: SessionRefreshRate = .hz60
    private var refreshRate: SessionRefreshRate = .hz60
    private var attachmentSamples = 0
    private var attachmentTotalSeconds = 0.0
    private var attachmentMaximumSeconds = 0.0
    private(set) var layout = SessionLayout(side: .left, offset: 0)
    private var laptopOrigin: CGPoint?
    private var arrangements = SessionLayoutMemory()
    private(set) var needsArrangementPublication = false
    private var arrangementCandidate: SessionDesktopLayout?
    private var arrangementCandidateSince = 0.0
    private var arrangementChangeBegan: Double?
    private var lastScreenNotification = 0.0
    private var externalOutputChanged = false
    private var outputAcquired = false
    private var destinationWasRemoved = false
    private var preservePhysicalOnRelease = false
    private var releasePhysicalBaseline: PhysicalConfiguration?
    private var retiringDisplayIDs: Set<CGDirectDisplayID> = []
    var onFailure: (() -> Void)?

    init(attachment: any NativeOutputAttachment) { self.attachment = attachment }
    var attachmentAvailable: Bool { attachment.available }
    var restoreNativeOnSwitchFailure: Bool { attachment.restoreNativeOnSwitchFailure }
    var requiresFreshRendererAfterRelease: Bool { attachment.requiresFreshRendererAfterRelease }
    var windowWarning: String? { memory.warning }

    func beginObservationDecision() { decisionDepth += 1 }
    func endObservationDecision() {
        precondition(decisionDepth > 0)
        decisionDepth -= 1
        if decisionDepth == 0 { clearObservationDecision() }
    }
    private func clearObservationDecision() {
        decisionAttachment = nil; decisionObservation = nil
        decisionLayout = nil; hasDecisionLayout = false
    }
    private func attachmentSnapshot() -> AttachmentSnapshot {
        if decisionDepth > 0, let decisionAttachment { return decisionAttachment }
        let started = ProcessInfo.processInfo.systemUptime
        let interval = RendererTrace.begin("ObserveAttachment")
        let snapshot = attachment.snapshot()
        RendererTrace.end("ObserveAttachment", interval)
        let elapsed = ProcessInfo.processInfo.systemUptime - started
        attachmentSamples += 1
        attachmentTotalSeconds += elapsed
        attachmentMaximumSeconds = max(attachmentMaximumSeconds, elapsed)
        if decisionDepth > 0 { decisionAttachment = snapshot }
        return snapshot
    }
    private func currentLayout() -> SessionDesktopLayout? {
        if decisionDepth > 0, hasDecisionLayout { return decisionLayout }
        guard let resolved else { return nil }
        let snapshot = laptop.flatMap {
            SessionTopology.layout(desktops, laptop: $0, resolved: resolved, refreshRate: refreshRate)
        }
        if decisionDepth > 0 { decisionLayout = snapshot; hasDecisionLayout = true }
        return snapshot
    }

    func beginPublication() { publication.open() }
    func invalidatePublication() {
        needsArrangementPublication = false
        publishedMode = nil
        publishedGeometry = nil
        hidePublication()
    }

    private func hidePublication() {
        publication.invalidate()
        // Hide synchronously before any suspension can admit another callback.
        composite?.layer?.isHidden = true
        CATransaction.flush()
        for feed in feeds + pendingFeeds + retiringFeeds { feed.invalidate() }
        clearObservationDecision()
    }

    func checkOutputOwnership() throws {
        let snapshot = attachmentSnapshot()
        if destinationWasRemoved { throw SessionOutputOwnershipLost() }
        guard let carrier, let target, carrier.windowNumber == carrierNumber,
              snapshot.isBound(window: carrier, to: target) else {
            invalidatePublication()
            let detail = snapshot.detail
            externalOutputChanged = detail["presentation"] as? Bool == false ||
                detail["independent"] as? Bool == false || detail["desktop"] as? Bool == true ||
                detail["identity_matches"] as? Bool == false
            Diagnostics.record("external-output-ownership-lost", diagnostic())
            if externalOutputChanged { throw SessionOutputOwnershipLost() }
            throw SplitError("The exclusive output source is no longer verified; composition has stopped.")
        }
    }

    // macOS can move the carrier over a source during a display transaction.
    // Revoke the old frames immediately, but retain the expected layout and
    // attachment until the bounded arrangement check can reanchor the carrier.
    func pauseForArrangement() {
        guard publishedMode == .split, !needsArrangementPublication else { return }
        needsArrangementPublication = true
        hidePublication()
        arrangementChangeBegan = ProcessInfo.processInfo.systemUptime
        arrangementCandidate = nil
        Diagnostics.record("arrangement-paused")
    }

    func screenParametersChanged() {
        lastScreenNotification = ProcessInfo.processInfo.systemUptime
        if publishedMode == .split && !carrierClearOfSources() { pauseForArrangement() }
    }

    @discardableResult
    func displayRemoved(_ id: CGDirectDisplayID) -> Bool {
        // The publication lease also covers the read-only checkpoint before the
        // saved layout exists. A remove there must cancel this Prepare too.
        guard id == target, !destinationWasRemoved, original != nil || publication.lease != nil else { return false }
        // Only a qualified removal event revokes this destination generation;
        // output-only displays also disappear from ordinary desktop enumeration.
        destinationWasRemoved = true
        attachment.invalidateDestination(id)
        externalOutputChanged = true
        invalidatePublication()
        Diagnostics.record("physical-destination-removed", diagnostic())
        return true
    }

    func reconcileExternalArrangement() throws -> Bool {
        guard let carrier, let target, let publishedMode,
              let old = arrangements.current else { return true }
        let now = ProcessInfo.processInfo.systemUptime
        let next = currentLayout()
        let changed = needsArrangementPublication || next != old || carrier.frame != carrierFrame
        if !changed { arrangementChangeBegan = nil; arrangementCandidate = nil; return true }
        if arrangementChangeBegan == nil { arrangementChangeBegan = now }
        guard now - (arrangementChangeBegan ?? now) < 3 else {
            throw SplitError("Display Settings left an unsupported source mode or an unavailable carrier location.")
        }
        if next != arrangementCandidate {
            arrangementCandidate = next
            arrangementCandidateSince = now
        }
        guard let next, next.mode == publishedMode,
              now - lastScreenNotification >= 0.2,
              now - arrangementCandidateSince >= 0.2 else { return false }
        guard carrier.windowNumber == carrierNumber,
              attachmentSnapshot().isBound(window: carrier, to: target) else {
            throw SplitError("Display arrangement lost the owned output destination.")
        }
        try positionCarrier()
        memory.rebaseForArrangement(from: old, to: next)
        arrangements.acceptExternal(next)
        laptopOrigin = next.laptop.origin
        layout = SessionLayout.infer(laptop: next.laptop, target: next.presentation)
        composite?.privateFirst = next.privateFirst
        composite?.resolved = resolved
        composite?.layoutSubtreeIfNeeded()
        CATransaction.flush()
        clearObservationDecision()
        arrangementCandidate = nil; arrangementChangeBegan = nil
        Diagnostics.record("external-arrangement-adopted", diagnostic())
        return true
    }

    func monitorRecords() -> [[String: Any]] {
        var records = onlineDisplays().filter {
            CGDisplayIsBuiltin($0) == 0 && CGDisplayVendorNumber($0) != virtualVendor
        }.map { id -> [String: Any] in
            var json = displayJSON(id)
            json["name"] = displayName(id)
            json["product"] = CGDisplayModelNumber(id)
            let role = ScreenQuickSplitOutputDisplayRole(id) as? [String: Any] ?? [:]
            json["output_eligible"] = role["eligible"] ?? NSNull()
            return json
        }
        if observe().attached, let physicalRecord,
           !records.contains(where: { ($0["id"] as? UInt32) == target }) { records.append(physicalRecord) }
        return records
    }

    // Resource ownership is local state. Checking it for setup must not trigger
    // a second WindowServer observation before building a status reply.
    var hasResources: Bool {
        attachment.cleanupPending || !desktops.isEmpty || !retiringDisplayIDs.isEmpty ||
            !pendingFeeds.isEmpty || !retiringFeeds.isEmpty || !feeds.isEmpty ||
            carrier != nil || original != nil
    }

    func observe() -> SessionObservation {
        if decisionDepth > 0, let decisionObservation { return decisionObservation }
        let attached = carrier.map { window in
            guard !destinationWasRemoved, let target, window.windowNumber == carrierNumber,
                  window.frame == carrierFrame else { return false }
            return attachmentSnapshot().isBound(window: window, to: target)
        } ?? false
        let topology = currentLayout()?.mode
        let result = SessionObservation(attached: attached, topology: topology,
            framesReady: !needsArrangementPublication && topology != nil && publishedMode == topology && publishedGeometry == resolved &&
                feeds.count == (topology == .split ? 2 : 1) && feeds.allSatisfy { $0.frames > 0 && !$0.failed },
            resources: hasResources,
            carrierID: carrier.map { UInt32($0.windowNumber) }, displayIDs: desktops.map { $0.id }, geometry: resolved)
        if decisionDepth > 0 { decisionObservation = result }
        return result
    }

    private func resolveGeometry() throws -> Geometry.Resolved {
        guard let target else { throw SplitError("No target display selected.") }
        let bounds = CGDisplayBounds(target)
        let tw = Int(bounds.width), th = Int(bounds.height)
        guard tw >= 100, th >= 100 else {
            throw SplitError("Target display resolution \(tw)×\(th) is too small.")
        }
        let pw = splitConfig.presentationWidth(totalWidth: tw)
        guard pw >= 64, tw - pw >= 64 else {
            throw SplitError("The selected split produces workspaces that are too narrow.")
        }
        let result = Geometry.Resolved(totalWidth: tw, totalHeight: th, presentationWidth: pw)
        guard result.valid else { throw SplitError("The requested workspace dimensions are invalid.") }
        return result
    }

    func geometry(for config: SplitConfiguration) throws -> Geometry.Resolved {
        guard let resolved else { throw SplitError("Prepare the display before changing its split.") }
        let next = Geometry.Resolved(totalWidth: resolved.totalWidth, totalHeight: resolved.totalHeight,
                                    presentationWidth: config.presentationWidth(totalWidth: resolved.totalWidth))
        guard next.valid else { throw SplitError("The selected split produces workspaces that are too narrow.") }
        return next
    }

    var confirmedSplit: SplitConfiguration? {
        guard let resolved, observe().framesReady else { return nil }
        return SplitConfiguration(numerator: resolved.presentationWidth, denominator: resolved.totalWidth)
    }

    func prepare(_ initialMode: WorkspaceMode) async throws {
        let interval = RendererTrace.begin("Prepare")
        defer { RendererTrace.end("Prepare", interval) }
        guard attachment.available else { throw SplitError("Automatic native attachment is unavailable.") }
        guard desktops.isEmpty, original == nil else {
            throw SplitError("Release the current retained session before preparing again.")
        }
        destinationWasRemoved = false
        preservePhysicalOnRelease = false
        releasePhysicalBaseline = nil
        guard let target else { throw SplitError("No target display selected.") }
        let targetBounds = CGDisplayBounds(target)
        guard targetBounds.width >= 100, targetBounds.height >= 100 else {
            throw SplitError("Target display resolution is too small for composition.")
        }
        guard desktops.isEmpty, original == nil, AXIsProcessTrusted(), CGPreflightScreenCaptureAccess(),
              let laptop = onlineDisplays().first(where: { CGDisplayIsBuiltin($0) != 0 }),
              Set(onlineDisplays()).subtracting([target, laptop]).allSatisfy({ CGDisplayVendorNumber($0) == virtualVendor }),
              CGDisplayIsInMirrorSet(target) == 0, CGDisplayIsInMirrorSet(laptop) == 0,
              SessionTopology.screens().contains(target), SessionTopology.screens().contains(laptop) else {
            throw SplitError("Native preparation requires permissions, the MacBook display, and the selected target extended.")
        }
        let geo = try resolveGeometry()
        resolved = geo
        try VirtualDesktop.checkRuntime()
        let saved = PhysicalConfiguration()
        guard let preparationLease = publication.lease else { throw SplitError("Preparation was cancelled.") }
        try await memory.checkpoint(saved, dell: target)
        try publication.require(preparationLease)
        guard saved.preserved() else {
            throw SplitError("Physical display configuration changed while inspecting windows. Retry preparation.")
        }
        // Check before virtual creation: the OS may restore this target's old
        // output-only role when the stable Presentation/Private identities return.
        let serial = CGDisplaySerialNumber(target)
        let before = ScreenQuickSplitOutputObserve(target, serial, 0) as? [String: Any] ?? [:]
        guard serial != 0, before["known"] as? Bool == true, before["identity_matches"] as? Bool == true,
              before["independent"] as? Bool == false, before["presentation"] as? Bool == false,
              before["desktop"] as? Bool == true, before["tv"] as? Bool == true else {
            throw SplitError("Preparation requires the selected display to be extended and output-eligible.")
        }
        original = saved; self.laptop = laptop
        targetSerial = serial
        targetVendor = CGDisplayVendorNumber(target)
        targetModel = CGDisplayModelNumber(target)
        var record = displayJSON(target)
        record["name"] = displayName(target)
        record["product"] = CGDisplayModelNumber(target)
        record["output_eligible"] = (ScreenQuickSplitOutputDisplayRole(target) as? [String: Any])?["eligible"] ?? NSNull()
        physicalRecord = record
        Diagnostics.record("prepare-physical-checkpoint", ["target": record, "role": before])
        requestedRefreshRate = .preferred(physicalHz: saved.entries.first { $0.id == target }?.mode?.refreshRate)
        attachmentSamples = 0; attachmentTotalSeconds = 0; attachmentMaximumSeconds = 0
        layout = SessionLayout.infer(laptop: CGDisplayBounds(laptop), target: CGDisplayBounds(target))
        laptopOrigin = try layout.origin(laptop: CGDisplayBounds(laptop).size, targetSize: geo.fullSize)
        desktops.append(try VirtualDesktop(index: 0, resolved: geo, refreshRate: requestedRefreshRate))
        desktops.append(try VirtualDesktop(index: 1, resolved: geo, refreshRate: requestedRefreshRate))
        try await wait {
            try self.publication.require(preparationLease)
            return self.desktops.allSatisfy { CGDisplayIsOnline($0.id) != 0 }
        }
        try await wait {
            try self.publication.require(preparationLease)
            return SessionTopology.modeInventoryReady(self.desktops, resolved: geo)
        }
        try SessionTopology.validateModes(desktops, resolved: geo)
        try await wait {
            try self.publication.require(preparationLease)
            return self.requestedRefreshRate.select(availableRates: SessionTopology.availableRates(self.desktops, resolved: geo)) != nil
        }
        try publication.require(preparationLease)
        guard let selected = requestedRefreshRate.select(
            availableRates: SessionTopology.availableRates(desktops, resolved: geo)) else {
            throw SplitError("No common refresh rate is available for all Full and Split modes.")
        }
        refreshRate = selected
        try await requirePreparationTarget(target, stage: "sources-created")
        Diagnostics.record("session-refresh-rate-selected", ["requested_hz": requestedRefreshRate.rawValue,
            "selected_hz": refreshRate.rawValue, "fallback": refreshRate != requestedRefreshRate,
            "physical_output_verified": false])
        try SessionTopology.configure(desktops, laptop: laptop, mode: initialMode, resolved: geo,
                                       refreshRate: refreshRate, laptopOrigin: laptopOrigin, checkAttachment: {})
        try await requirePreparationTarget(target, stage: "topology-configured")
        let parked = initialMode == .split ? parkedStore.consume(monitorSerial: serial) : []
        try await memory.initialPlacement(dell: target, presentation: desktops[0].id,
                                          privateDesktop: initialMode == .split ? desktops[1].id : nil,
                                          laptop: laptop, physicalWidth: geo.totalWidth, parked: parked)
        try publication.require(preparationLease)
        try await requirePreparationTarget(target, stage: "windows-placed")
        guard let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == laptop
        }) else { throw SplitError("MacBook screen unavailable for carrier hosting.") }
        let carrierSize = CGSize(width: CGFloat(geo.totalWidth) / screen.backingScaleFactor,
                                 height: CGFloat(geo.totalHeight) / screen.backingScaleFactor)
        guard let frame = SessionLayout.carrierFrame(screen: screen.frame, visible: screen.visibleFrame,
            size: carrierSize, sources: desktops.filter { CGDisplayMirrorsDisplay($0.id) == 0 }.map { cocoaRect($0.bounds) }) else {
            throw SplitError("The carrier cannot be hosted outside the usable/shareable workspaces.")
        }
        let window = SessionCarrier.make(frame: frame)
        let view = SessionComposite(frame: CGRect(origin: .zero, size: carrierSize))
        view.resolved = geo
        window.contentView = view
        carrier = window; composite = view
        window.orderBack(nil)
        carrierNumber = window.windowNumber; carrierFrame = window.frame
        do { try await attachment.attach(window: window, to: target, allowRoleReplay: true) }
        catch {
            var evidence = diagnostic()
            evidence["error"] = error.localizedDescription
            Diagnostics.record("output-attach-failed", evidence)
            throw error
        }
        try publication.require(preparationLease)
        outputAcquired = true
        if SessionTopology.observed(desktops, laptop: laptop, resolved: geo, refreshRate: refreshRate) != initialMode {
            try SessionTopology.configure(desktops, laptop: laptop, mode: initialMode, resolved: geo,
                                           refreshRate: refreshRate, laptopOrigin: laptopOrigin) {
                guard self.attachment.isBound(window: window, to: target) else {
                    throw SplitError("Native attachment was lost during initial arrangement.")
                }
            }
        }
        try await memory.initialPlacement(dell: target, presentation: desktops[0].id,
                                          privateDesktop: initialMode == .split ? desktops[1].id : nil,
                                          laptop: laptop, physicalWidth: geo.totalWidth, parked: parked)
        try publication.require(preparationLease)
        // Attachment may move the carrier as the target leaves the desktop set.
        // Verify ownership here; positionCarrier below restores/validates geometry.
        try ensureOutputOwnership()
        window.configurePresentation(attached: true)
        try positionCarrier()
        window.orderBack(nil)
        try ensureAttachment()
        try await wait {
            try self.publication.require(preparationLease)
            return SessionTopology.observed(self.desktops, laptop: laptop, resolved: geo, refreshRate: self.refreshRate) == initialMode
        }
        guard let current = currentLayout(), current.mode == initialMode else {
            throw SplitError("The initial display layout could not be verified.")
        }
        arrangements.record(current)
        laptopOrigin = current.laptop.origin
        view.privateFirst = current.privateFirst
        try await publish(initialMode)
    }

    private func ensureAttachment() throws {
        guard observe().attached else {
            Diagnostics.record("attachment-check-failed", diagnostic())
            throw SplitError("The exclusive output source is no longer verified.")
        }
    }

    func diagnostic() -> [String: Any] {
        var result = topologyReadback()
        result["attachment_detail"] = attachmentSnapshot().detail
        result["carrier_frame"] = carrier.map { [$0.frame.minX, $0.frame.minY, $0.frame.width, $0.frame.height] }
        result["expected_carrier_frame"] = carrierFrame.map { [$0.minX, $0.minY, $0.width, $0.height] }
        result["published_mode"] = publishedMode?.rawValue ?? "none"
        result["target_online"] = target.map { CGDisplayIsOnline($0) != 0 } ?? false
        result["target_id"] = target as Any? ?? NSNull()
        result["retiring_display_ids"] = retiringDisplayIDs.sorted()
        result["destination_removed"] = destinationWasRemoved
        result["requested_hz"] = requestedRefreshRate.rawValue
        result["selected_hz"] = refreshRate.rawValue
        result["refresh_rate_fallback"] = refreshRate != requestedRefreshRate
        result["attachment_observation_timing"] = ["samples": attachmentSamples,
            "mean_ms": attachmentSamples > 0 ? attachmentTotalSeconds * 1000 / Double(attachmentSamples) : 0,
            "maximum_ms": attachmentMaximumSeconds * 1000]
        if let resolved {
            result["resolved"] = ["total_width": resolved.totalWidth, "total_height": resolved.totalHeight,
                                   "presentation_width": resolved.presentationWidth, "private_width": resolved.privateWidth]
        }
        return result
    }

    func inspectBefore(_ mode: WorkspaceMode, geometry: Geometry.Resolved?) async throws {
        let interval = RendererTrace.begin("WindowInspection")
        defer { RendererTrace.end("WindowInspection", interval) }
        attachment.expireSourceEvidence()
        try ensureAttachment()
        guard let current = currentLayout() else { throw SplitError("Desktop layout is unavailable.") }
        if let geometry { try SessionTopology.rejectKnownUnsupportedModes(desktops, resolved: geometry) }
        arrangements.acceptExternal(current)
        guard let next = arrangements.target(mode, resolved: geometry ?? resolved) else { throw SplitError("Missing target arrangement.") }
        try await memory.inspectBefore(mode, current: current, target: next)
        try ensureAttachment()
        guard currentLayout() == current else { throw SplitError("Desktop layout changed during inspection.") }
    }

    func placeBefore(_ mode: WorkspaceMode, geometry: Geometry.Resolved?) async throws {
        let interval = RendererTrace.begin("WindowPlacementBefore")
        defer { RendererTrace.end("WindowPlacementBefore", interval) }
        guard let laptop, let resolved else { throw SplitError("Missing MacBook identity or geometry.") }
        try ensureAttachment()
        guard let current = SessionTopology.layout(desktops, laptop: laptop, resolved: resolved,
                                                    refreshRate: refreshRate) else {
            throw SplitError("Cannot checkpoint an incomplete desktop arrangement.")
        }
        arrangements.acceptExternal(current)
        guard let next = arrangements.target(mode, resolved: geometry ?? resolved) else {
            throw SplitError("Missing target arrangement.")
        }
        try await memory.beforeSwitch(mode, desktops: desktops, laptop: laptop,
                                       currentLayout: current, targetLayout: next)
    }

    func freeze() async throws {
        composite?.layer?.isHidden = true
        CATransaction.flush()
        publishedMode = nil
        for feed in feeds { try await feed.stop(preservingImage: true) }
    }

    func configure(_ mode: WorkspaceMode, geometry: Geometry.Resolved?) async throws {
        let interval = RendererTrace.begin("TopologyTransition")
        defer { RendererTrace.end("TopologyTransition", interval) }
        guard let laptop, let previous = resolved else { throw SplitError("Missing MacBook identity or geometry.") }
        attachment.expireSourceEvidence()
        let next = geometry ?? previous
        let placement = arrangements.target(mode, resolved: next)
        if next != previous {
            for desktop in desktops {
                try ensureOutputOwnership()
                try desktop.applyModes(resolved: next, refreshRate: refreshRate, retaining: previous)
            }
            try ensureOutputOwnership()
            try await wait {
                try self.ensureOutputOwnership()
                return SessionTopology.modeInventoryReady(self.desktops, resolved: next)
            }
            try SessionTopology.validateModes(desktops, resolved: next)
        }
        resolved = next
        clearObservationDecision()
        try SessionTopology.configure(desktops, laptop: laptop, mode: mode, resolved: next,
                                       refreshRate: refreshRate, laptopOrigin: laptopOrigin,
                                       placement: placement,
                                       settleCarrier: reanchorAfterTopology,
                                       checkAttachment: ensureOutputOwnership)
        try await wait {
            try self.reanchorAfterTopology()
            return SessionTopology.observed(self.desktops, laptop: laptop, resolved: next,
                                            refreshRate: self.refreshRate) == mode
        }
        guard let current = SessionTopology.layout(desktops, laptop: laptop, resolved: next,
                                                    refreshRate: refreshRate) else {
            throw SplitError("Final source layout unavailable.")
        }
        arrangements.record(current)
        laptopOrigin = current.laptop.origin
        composite?.privateFirst = current.privateFirst
        composite?.resolved = next
    }

    private func reanchorAfterTopology() throws {
        try ensureOutputOwnership()
        guard let carrier else { throw SplitError("Carrier missing after topology change.") }
        if carrier.frame != carrierFrame {
            Diagnostics.record("carrier-reanchoring", diagnostic())
        }
        try positionCarrier()
        try ensureAttachment()
    }

    private func ensureOutputOwnership() throws {
        guard let carrier, let target, carrier.windowNumber == carrierNumber,
              attachment.isBound(window: carrier, to: target) else {
            Diagnostics.record("attachment-check-failed", diagnostic())
            throw SplitError("Native output identity was lost during the topology change.")
        }
    }

    func placeAfter(_ mode: WorkspaceMode) async throws {
        let interval = RendererTrace.begin("WindowPlacementAfter")
        defer { RendererTrace.end("WindowPlacementAfter", interval) }
        try await memory.afterSwitch()
    }

    private func positionCarrier() throws {
        guard let carrier, let composite, let laptop, let resolved,
              let screen = NSScreen.screens.first(where: {
                  ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == laptop
              }) else { throw SplitError("Carrier or MacBook missing.") }
        let size = CGSize(width: CGFloat(resolved.totalWidth) / screen.backingScaleFactor,
                          height: CGFloat(resolved.totalHeight) / screen.backingScaleFactor)
        guard let frame = SessionLayout.carrierFrame(screen: screen.frame, visible: screen.visibleFrame,
            size: size, sources: desktops.filter { CGDisplayMirrorsDisplay($0.id) == 0 }.map { cocoaRect($0.bounds) }) else {
            throw SplitError("No concealed carrier corner is available for this arrangement.")
        }
        if carrier.frame != frame { carrier.setFrame(frame, display: true) }
        composite.frame = CGRect(origin: .zero, size: size)
        composite.layoutSubtreeIfNeeded()
        carrierFrame = carrier.frame
        let expectedBacking = CGSize(width: resolved.totalWidth, height: resolved.totalHeight)
        guard !carrier.frame.intersects(screen.visibleFrame),
              !desktops.filter({ CGDisplayMirrorsDisplay($0.id) == 0 }).contains(where: { cocoaRect($0.bounds).intersects(carrier.frame) }),
              composite.convertToBacking(composite.bounds).size == expectedBacking else {
            throw SplitError("Carrier placement or native backing pixels could not be verified.")
        }
    }

    private func topologyReadback() -> [String: Any] {
        ["screen_ids": SessionTopology.screens().sorted(), "main_id": CGMainDisplayID(),
         "sources": desktops.map { displayJSON($0.id) },
         "laptop_origin": laptop.map { [CGDisplayBounds($0).minX, CGDisplayBounds($0).minY] } ?? [],
         "carrier_id": carrierNumber as Any? ?? NSNull(),
         "private_first": composite?.privateFirst ?? false,
         "frames": feeds.map { $0.frames }, "layout_side": layout.side.rawValue,
         "layout_offset": layout.offset]
    }

    // Check both sources against a single main-display origin before publication.
    private func carrierClearOfSources() -> Bool {
        guard let carrier, carrier.windowNumber == carrierNumber, desktops.count == 2 else { return false }
        return SessionLayout.isolatesCarrier(carrier.frame,
            mainHeight: CGDisplayBounds(CGMainDisplayID()).height,
            presentation: CGDisplayBounds(desktops[0].id), privateDesktop: CGDisplayBounds(desktops[1].id))
    }

    func publish(_ mode: WorkspaceMode) async throws {
        guard let carrier, let composite, let resolved, desktops.count == 2 else {
            throw SplitError("Missing retained carrier.")
        }
        guard let lease = publication.lease else { throw SplitError("Composition publication is closed.") }
        try publication.require(lease)
        let interval = RendererTrace.begin("CaptureAndPublish")
        defer { RendererTrace.end("CaptureAndPublish", interval) }
        let since = ProcessInfo.processInfo.systemUptime
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        try publication.require(lease)
        guard SessionTopology.observed(desktops, laptop: laptop ?? 0, resolved: resolved,
                                        refreshRate: refreshRate) == mode else {
            throw SplitError("The source modes or refresh rates changed before capture.")
        }
        let tw = resolved.totalWidth, th = resolved.totalHeight
        let pw = resolved.presentationWidth, prw = resolved.privateWidth
        let next = [SessionFeed(id: desktops[0].id, width: mode == .split ? pw : tw, height: th,
                                refreshRate: refreshRate, publication: publication, lease: lease)] +
            (mode == .split ? [SessionFeed(id: desktops[1].id, width: prw, height: th,
                                          refreshRate: refreshRate, publication: publication, lease: lease)] : [])
        if mode == .split {
            guard carrierClearOfSources() else { throw SplitError("Carrier overlaps a split source.") }
            for feed in next {
                feed.carrierIsClear = { [weak self] in self?.carrierClearOfSources() == true }
            }
            // Dock reveal can ramp the built-in host from 1.0 to 1.2 for two seconds.
            // Keep that headroom on the Split layers only. Capture stays SDR.
            let headroom: CGFloat = 1.2
            if #available(macOS 26, *), let laptop, let host = carrier.screen,
               (host.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == laptop,
               host.maximumPotentialExtendedDynamicRangeColorComponentValue >= headroom {
                for feed in next {
                    feed.layer.preferredDynamicRange = .high
                    feed.layer.contentsHeadroom = headroom
                }
                Diagnostics.record("split-carrier-headroom", ["host": laptop, "headroom": headroom])
            }
        }
        pendingFeeds = next
        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                for feed in next {
                    group.addTask { try await feed.start(content: content, excluding: UInt32(carrier.windowNumber)) }
                }
                try await group.waitForAll()
            }
            try publication.require(lease)
            try ensureAttachment()
            guard mode != .split || carrierClearOfSources(),
                  next.allSatisfy({ $0.frames > 0 && $0.lastFrame >= since && !$0.failed }) else {
                throw SplitError("No fresh complete composition after placement.")
            }
        } catch {
            retiringFeeds += next
            pendingFeeds = []
            do { try await retireFeeds() }
            catch let stopError {
                Diagnostics.record("capture-retirement-pending", ["error": stopError.localizedDescription])
            }
            throw error
        }
        let old = feeds
        // Gate the layer swap and unhide in one non-suspending MainActor operation.
        try publication.require(lease)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        composite.feeds = next
        composite.resolved = resolved
        composite.layoutSubtreeIfNeeded()
        composite.layer?.isHidden = false
        CATransaction.commit()
        CATransaction.flush()
        feeds = next; pendingFeeds = []; publishedMode = mode; publishedGeometry = resolved
        if needsArrangementPublication {
            needsArrangementPublication = false
            Diagnostics.record("arrangement-resumed", diagnostic())
        }
        for feed in next {
            if mode == .split { feed.onIsolationLoss = { [weak self] in self?.pauseForArrangement() } }
            feed.onFailure = { [weak self] in
                guard let self, self.publication.permits(lease) else { return }
                self.invalidatePublication()
                self.onFailure?()
            }
        }
        retiringFeeds += old
        try await retireFeeds()
        try publication.require(lease)
        // Layer submission is observable; it does not prove physical scanout.
    }

    private func retireFeeds() async throws {
        var firstFailure: Error?
        // Failed stops remain owned and are retried by release/maintenance.
        for feed in retiringFeeds {
            do { try await feed.stop() }
            catch { firstFailure = firstFailure ?? error }
        }
        retiringFeeds.removeAll { !$0.ownsStream }
        if let firstFailure { throw firstFailure }
    }

    func release() async throws {
        guard observe().resources else { return }
        let interval = RendererTrace.begin("Release")
        defer { RendererTrace.end("Release", interval) }
        invalidatePublication()
        guard let target, let laptop, let original,
              CGDisplayIsOnline(laptop) != 0 else { throw SplitError("Cannot safely release without the saved physical layout.") }
        retiringFeeds += feeds + pendingFeeds
        feeds = []; pendingFeeds = []; publishedMode = nil
        // Never destroy a source while its stream's stop is uncertain.
        try await retireFeeds()
        // Recheck ownership even for explicit Quit before the next health tick.
        // Do not misclassify our own partially completed inverse as native takeover.
        if outputAcquired, attachment.cleanupPending, attachment.cleanupContext == .notStarted, let carrier,
           !attachment.isBound(window: carrier, to: target) {
            let detail = attachmentSnapshot().detail
            externalOutputChanged = externalOutputChanged || detail["presentation"] as? Bool == false ||
                detail["independent"] as? Bool == false || detail["desktop"] as? Bool == true
        }
        var attachmentFailure: Error?
        do {
            if let carrier {
                switch OutputReleasePolicy.action(removed: destinationWasRemoved,
                    context: attachment.cleanupContext, externalChange: externalOutputChanged,
                    cleanupPending: attachment.cleanupPending,
                    bound: attachment.isBound(window: carrier, to: target)) {
                case .remove: try attachment.destinationRemoved(window: carrier, from: target)
                case .relinquish: try await attachment.relinquish(window: carrier, from: target)
                case .detach: try await attachment.detach(window: carrier, from: target)
                case .none: break
                }
            }
        } catch {
            // Retain the blank carrier and lease for retry, but still evacuate local
            // sources when the physical sink is gone or its inverse is uncertain.
            attachmentFailure = error
        }
        // Observe after the inverse and recheck immediately before restoration.
        // Teardown may shift the global origin; other native changes revoke restore.
        if attachmentFailure == nil, !attachment.cleanupPending, releasePhysicalBaseline == nil {
            releasePhysicalBaseline = PhysicalConfiguration()
        }
        let targetAvailable = nativeTargetAvailable(target)
        let useTarget = targetAvailable && CGDisplayIsActive(target) != 0 &&
            CGDisplayIsInMirrorSet(target) == 0 && SessionTopology.screens().contains(target)
        var evacuatedPrivate: [ParkedWindowRecord] = []
        if !desktops.isEmpty {
            evacuatedPrivate = try await memory.evacuate(desktops: desktops, dell: useTarget ? target : laptop,
                                                         laptop: laptop, monitorSerial: targetSerial ?? 0)
        }
        // Preserve accepted display-local window coordinates through restoration.
        let physical = useTarget ? [target, laptop] : [laptop]
        let inspection = try await WindowAccess.inspect(in: physical.map { CGDisplayBounds($0) }, requirements: [])
        memory.noteSkipped(inspection.skippedApplications)
        let windows = inspection.windows
        let locals = windows.compactMap { window -> (ManagedWindow, CGDirectDisplayID, CGRect)? in
            guard let id = physical.first(where: { Geometry.containsCenter(CGDisplayBounds($0), window.frame) }) else { return nil }
            let bounds = CGDisplayBounds(id)
            return (window, id, window.frame.offsetBy(dx: -bounds.minX, dy: -bounds.minY))
        }
        // Destroy without unmirroring the follower: unmirroring can reactivate its
        // desktop and replay a saved global arrangement during teardown.
        retiringDisplayIDs.formUnion(desktops.map { $0.id })
        desktops = []
        try await wait { self.retiringDisplayIDs.isDisjoint(with: Set(onlineDisplays())) }
        retiringDisplayIDs = []
        let physicalUnchanged = nativeTargetAvailable(target) &&
            releasePhysicalBaseline?.preserved(relativeTo: laptop) == true
        if releasePhysicalBaseline != nil, !physicalUnchanged { preservePhysicalOnRelease = true }
        let restorePhysical = OutputReleasePolicy.canRestore(removed: destinationWasRemoved,
            context: attachment.cleanupContext,
            externalChange: externalOutputChanged || preservePhysicalOnRelease,
            cleanupPending: attachment.cleanupPending, inverseFailed: attachmentFailure != nil,
            physicalStateUnchanged: physicalUnchanged)
        if restorePhysical {
            try original.restore()
            releasePhysicalBaseline = PhysicalConfiguration()
            do {
                try await wait {
                    // A disconnected/replaced endpoint cannot receive more setters.
                    guard !self.destinationWasRemoved else { return true }
                    return original.preserved()
                }
            } catch {
                // An uncertain restore must never replay old settings on retry.
                preservePhysicalOnRelease = true
                throw error
            }
        }
        try await memory.apply(locals.compactMap { window, id, local in
            guard CGDisplayIsActive(id) != 0, SessionTopology.screens().contains(id) else { return nil }
            let bounds = CGDisplayBounds(id)
            return (window, local.offsetBy(dx: bounds.minX, dy: bounds.minY))
        }, required: false)
        Diagnostics.record("local-session-resources-released", diagnostic())
        if let attachmentFailure {
            // A removal callback may have arrived during the inverse's awaits.
            if destinationWasRemoved, let carrier {
                try attachment.destinationRemoved(window: carrier, from: target)
            } else { throw attachmentFailure }
        }
        if attachmentFailure == nil && !externalOutputChanged && !destinationWasRemoved {
            parkedStore.save(evacuatedPrivate)
        } else {
            parkedStore.clear()
        }
        carrier?.close(); carrier = nil; composite = nil
        carrierFrame = nil; carrierNumber = nil
        self.original = nil; self.laptop = nil; physicalRecord = nil; laptopOrigin = nil
        self.resolved = nil
        arrangements = SessionLayoutMemory()
        arrangementCandidate = nil; arrangementChangeBegan = nil
        externalOutputChanged = false
        outputAcquired = false
        preservePhysicalOnRelease = false
        releasePhysicalBaseline = nil
    }

    private func nativeTargetAvailable(_ id: CGDirectDisplayID) -> Bool {
        !destinationWasRemoved && CGDisplayIsOnline(id) != 0 && CGDisplaySerialNumber(id) == targetSerial &&
            CGDisplayVendorNumber(id) == targetVendor && CGDisplayModelNumber(id) == targetModel
    }

    /// Only used after this Prepare verified an extended, eligible target. Online
    /// desktop enumeration is expected to exclude an independent output.
    private func requirePreparationTarget(_ id: CGDirectDisplayID, stage: String) async throws {
        guard let lease = publication.lease else { throw SplitError("Preparation was cancelled.") }
        let started = ProcessInfo.processInfo.systemUptime
        var evidence: [String: Any] = ["stage": stage, "target_id": id]
        defer {
            evidence["elapsed_ms"] = (ProcessInfo.processInfo.systemUptime - started) * 1000
            Diagnostics.record("prepare-destination-check", evidence)
        }
        // MonitorPanel role notifications can trail CoreGraphics enumeration.
        // Reuse the bounded configuration wait, not a fixed delay or a new retry loop.
        try await wait {
            try self.publication.require(lease)
            let identityMatches = CGDisplaySerialNumber(id) == self.targetSerial &&
                CGDisplayVendorNumber(id) == self.targetVendor && CGDisplayModelNumber(id) == self.targetModel
            let online = CGDisplayIsOnline(id) != 0
            let mirrored = CGDisplayIsInMirrorSet(id) != 0
            let screenPresent = SessionTopology.screens().contains(id)
            let role = ScreenQuickSplitOutputObserve(id, self.targetSerial ?? 0, 0) as? [String: Any] ?? [:]
            let observed = OutputBindingObservation(
                identityMatches: role["known"] as? Bool == true && role["identity_matches"] as? Bool == true,
                sourceIsExclusive: false, independent: role["independent"] as? Bool,
                presentation: role["presentation"] as? Bool, isDesktop: role["desktop"] as? Bool == true,
                isMirrored: mirrored)
            evidence.merge(["destination_removed": self.destinationWasRemoved, "identity_matches": identityMatches,
                "online": online, "mirrored": mirrored, "screen_present": screenPresent,
                "source_ids": self.desktops.map { $0.id }, "role": role,
                "unpresented_role_replay": observed.unpresentedIndependent]) { _, next in next }
            guard !self.destinationWasRemoved, identityMatches, !mirrored, observed.presentation != true else {
                throw SplitError("The physical display role changed while creating virtual desktops. Preparation was cancelled.")
            }
            return (online && screenPresent && observed.restored) || observed.unpresentedIndependent
        }
    }

    private func wait(_ check: () throws -> Bool) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 3
        repeat {
            if try check() { return }
            try await Task.sleep(nanoseconds: 25_000_000)
        } while ProcessInfo.processInfo.systemUptime < deadline
        Diagnostics.record("display-configuration-timeout", diagnostic())
        throw SplitError("Retained display configuration did not settle.")
    }

    func startInputObservation() { input.start() }
    func sampleInput() { input.sample() }
    func finishInputObservation() -> [String: Any] { input.finish() }
}
