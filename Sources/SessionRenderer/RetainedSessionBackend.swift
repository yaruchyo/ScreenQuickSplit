import AppKit
import ScreenCaptureKit
import SessionCore

@MainActor
final class RetainedSessionBackend: SessionBackend {
    let attachment: any NativeOutputAttachment
    let memory = SessionWindowMemory()
    let input = SessionInputObservation()
    var target: CGDirectDisplayID?
    private var targetSerial: UInt32?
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
    private var physicalRecord: [String: Any]?
    private var requestedRefreshRate: SessionRefreshRate = .hz60
    private var refreshRate: SessionRefreshRate = .hz60
    private var attachmentSamples = 0
    private var attachmentTotalSeconds = 0.0
    private var attachmentMaximumSeconds = 0.0
    private(set) var layout = SessionLayout(side: .left, offset: 0)
    private var laptopOrigin: CGPoint?
    private var arrangements = SessionLayoutMemory()
    private var arrangementCandidate: SessionDesktopLayout?
    private var arrangementCandidateSince = 0.0
    private var arrangementChangeBegan: Double?
    private var lastScreenNotification = 0.0
    private var externalOutputChanged = false
    private var outputAcquired = false
    private var destinationWasRemoved = false
    // A user/native change during teardown permanently revokes saved-layout
    // restoration for this session, including subsequent cleanup retries.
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
        let snapshot = laptop.flatMap { SessionTopology.layout(desktops, laptop: $0, refreshRate: refreshRate) }
        if decisionDepth > 0 { decisionLayout = snapshot; hasDecisionLayout = true }
        return snapshot
    }

    func beginPublication() { publication.open() }
    func invalidatePublication() {
        publication.invalidate()
        // Hide before waking waiters or invoking any recovery callback.
        composite?.layer?.isHidden = true
        CATransaction.flush()
        for feed in feeds + pendingFeeds + retiringFeeds { feed.invalidate() }
        publishedMode = nil
        clearObservationDecision()
    }

    func checkOutputOwnership() throws {
        let snapshot = attachmentSnapshot()
        if destinationWasRemoved { throw SessionOutputOwnershipLost() }
        guard let carrier, let target, carrier.windowNumber == carrierNumber,
              snapshot.isBound(window: carrier, to: target) else {
            // A moved carrier alone is reconciled below. Lost binding must blank
            // immediately, even when a new physical desktop makes layout() nil.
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

    func screenParametersChanged() {
        lastScreenNotification = ProcessInfo.processInfo.systemUptime
    }

    func displayRemoved(_ id: CGDirectDisplayID) {
        guard id == target, original != nil else { return }
        // A CG remove event, unlike exclusion from online/NSScreen lists by
        // output-only mode, ends the physical destination generation.
        destinationWasRemoved = true
        attachment.invalidateDestination(id)
        externalOutputChanged = true
        invalidatePublication()
        Diagnostics.record("physical-destination-removed", diagnostic())
    }

    func reconcileExternalArrangement() throws -> Bool {
        guard let carrier, let target, let publishedMode,
              let old = arrangements.current else { return true }
        let now = ProcessInfo.processInfo.systemUptime
        let next = currentLayout()
        let changed = next != old || carrier.frame != carrierFrame
        if !changed { arrangementChangeBegan = nil; arrangementCandidate = nil; return true }
        if arrangementChangeBegan == nil { arrangementChangeBegan = now }
        guard now - (arrangementChangeBegan ?? now) < 3 else {
            throw SplitError("Display Settings left an unsupported source mode or an unavailable carrier location.")
        }
        if next != arrangementCandidate {
            arrangementCandidate = next
            arrangementCandidateSince = now
        }
        // Do not stop capture or rewrite the user's display configuration. A short
        // quiet interval absorbs intermediate layouts generated by Settings.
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
        layout = SessionLayout.infer(laptop: next.laptop, dell: next.presentation)
        composite?.privateFirst = next.privateFirst
        composite?.layoutSubtreeIfNeeded()
        CATransaction.flush()
        clearObservationDecision() // Fresh geometry after our carrier mutation.
        arrangementCandidate = nil; arrangementChangeBegan = nil
        Diagnostics.record("external-arrangement-adopted", diagnostic())
        return true
    }

    func monitorRecords() -> [[String: Any]] {
        var records = onlineDisplays().filter {
            CGDisplayVendorNumber($0) == 0x10ac &&
                [UInt32(0xa243), UInt32(0xa244)].contains(CGDisplayModelNumber($0))
        }.map { displayJSON($0) }
        if observe().attached, let physicalRecord,
           !records.contains(where: { ($0["id"] as? UInt32) == target }) { records.append(physicalRecord) }
        return records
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
            framesReady: topology != nil && publishedMode == topology &&
                feeds.count == (topology == .split ? 2 : 1) && feeds.allSatisfy { $0.frames > 0 && !$0.failed },
            resources: attachment.cleanupPending || !desktops.isEmpty || !retiringDisplayIDs.isEmpty ||
                !pendingFeeds.isEmpty || !retiringFeeds.isEmpty || !feeds.isEmpty ||
                carrier != nil || original != nil,
            carrierID: carrier.map { UInt32($0.windowNumber) }, displayIDs: desktops.map { $0.id })
        if decisionDepth > 0 { decisionObservation = result }
        return result
    }

    func prepare() async throws {
        let interval = RendererTrace.begin("Prepare")
        defer { RendererTrace.end("Prepare", interval) }
        guard attachment.available else { throw SplitError("Automatic native attachment is unavailable.") }
        guard desktops.isEmpty, original == nil else {
            throw SplitError("Release the current retained session before preparing again.")
        }
        destinationWasRemoved = false
        preservePhysicalOnRelease = false
        releasePhysicalBaseline = nil
        guard let target, CGDisplayVendorNumber(target) == 0x10ac,
              CGDisplayModelNumber(target) == 0xa243,
              CGDisplayBounds(target).size == CGSize(width: 3440, height: 1440) else {
            throw SplitError("Software composition requires PIP/PBP and Screen Partition Off, with Dell at 3440×1440.")
        }
        guard desktops.isEmpty, original == nil, AXIsProcessTrusted(), CGPreflightScreenCaptureAccess(),
              let laptop = onlineDisplays().first(where: { CGDisplayIsBuiltin($0) != 0 }),
              Set(onlineDisplays()) == Set([target, laptop]),
              CGDisplayIsInMirrorSet(target) == 0, CGDisplayIsInMirrorSet(laptop) == 0,
              SessionTopology.screens() == Set([target, laptop]) else {
            throw SplitError("Native preparation requires permissions and only MacBook + unscaled Dell extended.")
        }
        try VirtualDesktop.checkRuntime()
        let saved = PhysicalConfiguration()
        guard let preparationLease = publication.lease else { throw SplitError("Preparation was cancelled.") }
        try await memory.checkpoint(saved, dell: target)
        try publication.require(preparationLease)
        guard saved.preserved() else {
            throw SplitError("Physical display configuration changed while inspecting windows. Retry preparation.")
        }
        original = saved; self.laptop = laptop; targetSerial = CGDisplaySerialNumber(target)
        physicalRecord = displayJSON(target)
        requestedRefreshRate = .preferred(physicalHz: saved.entries.first { $0.id == target }?.mode?.refreshRate)
        attachmentSamples = 0; attachmentTotalSeconds = 0; attachmentMaximumSeconds = 0
        layout = SessionLayout.infer(laptop: CGDisplayBounds(laptop), dell: CGDisplayBounds(target))
        laptopOrigin = try layout.origin(laptop: CGDisplayBounds(laptop).size)
        desktops.append(try VirtualDesktop(index: 0, supportsFullWidth: true,
                                          refreshRate: requestedRefreshRate))
        desktops.append(try VirtualDesktop(index: 1, supportsFullWidth: true,
                                          refreshRate: requestedRefreshRate))
        try await wait { self.desktops.allSatisfy { CGDisplayIsOnline($0.id) != 0 } }
        try await wait {
            self.requestedRefreshRate.select(availableRates: SessionTopology.availableRates(self.desktops)) != nil
        }
        try publication.require(preparationLease)
        guard let selected = requestedRefreshRate.select(availableRates: SessionTopology.availableRates(desktops)) else {
            throw SplitError("No common refresh rate is available for all Full and Split modes.")
        }
        refreshRate = selected
        // Stable display IDs may replay a saved arrangement. Validate the physical
        // destination before changing virtual topology or moving any user windows;
        // never treat a remembered UUID as proof of current output ownership.
        guard nativeDellAvailable(target), CGDisplayIsInMirrorSet(target) == 0,
              SessionTopology.screens().contains(target) else {
            throw SplitError("The physical display role changed while creating virtual desktops. Preparation was cancelled.")
        }
        Diagnostics.record("session-refresh-rate-selected", ["requested_hz": requestedRefreshRate.rawValue,
            "selected_hz": refreshRate.rawValue, "fallback": refreshRate != requestedRefreshRate,
            "physical_output_verified": false])
        // Explicitly normalize retained mirror/mode/origin state on every cold start.
        try SessionTopology.configure(desktops, laptop: laptop, mode: .full, refreshRate: refreshRate,
                                      laptopOrigin: laptopOrigin, checkAttachment: {})
        // Source creation can replay a saved physical role. Detect that before
        // moving user windows or attempting output ownership; rollback removes
        // our source objects even if the Dell is no longer an online desktop.
        guard nativeDellAvailable(target), CGDisplayIsInMirrorSet(target) == 0,
              SessionTopology.screens().contains(target) else {
            Diagnostics.record("prepare-destination-changed", diagnostic())
            throw SplitError("Dell changed while creating virtual desktops. Preparation was cancelled.")
        }
        try await memory.initialPlacement(dell: target, presentation: desktops[0].id)
        guard let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == laptop
        }) else { throw SplitError("MacBook screen unavailable for carrier hosting.") }
        let size = CGSize(width: 3440 / screen.backingScaleFactor, height: 1440 / screen.backingScaleFactor)
        guard let frame = SessionLayout.carrierFrame(screen: screen.frame, visible: screen.visibleFrame,
            size: size, sources: desktops.filter { CGDisplayMirrorsDisplay($0.id) == 0 }.map { cocoaRect($0.bounds) }) else {
            throw SplitError("The carrier cannot be hosted outside the usable/shareable workspaces.")
        }
        let window = SessionCarrier.make(frame: frame)
        let view = SessionComposite(frame: CGRect(origin: .zero, size: size))
        window.contentView = view
        carrier = window; composite = view
        window.orderBack(nil)
        carrierNumber = window.windowNumber; carrierFrame = window.frame
        do { try await attachment.attach(window: window, to: target) }
        catch {
            var evidence = diagnostic()
            evidence["error"] = error.localizedDescription
            Diagnostics.record("output-attach-failed", evidence)
            throw error
        }
        outputAcquired = true
        if SessionTopology.observed(desktops, laptop: laptop, refreshRate: refreshRate) != .full {
            try SessionTopology.configure(desktops, laptop: laptop, mode: .full, refreshRate: refreshRate,
                                          laptopOrigin: laptopOrigin) {
                guard self.attachment.isBound(window: window, to: target) else {
                    throw SplitError("Native attachment was lost during initial arrangement.")
                }
            }
        }
        try await memory.initialPlacement(dell: target, presentation: desktops[0].id)
        window.configurePresentation(attached: true)
        try positionCarrier()
        window.orderBack(nil)
        try ensureAttachment()
        try await wait { SessionTopology.observed(self.desktops, laptop: laptop, refreshRate: self.refreshRate) == .full }
        try await publish(.full)
        if let current = SessionTopology.layout(desktops, laptop: laptop, refreshRate: refreshRate) { arrangements.record(current) }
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
        return result
    }

    func inspectBefore(_ mode: WorkspaceMode) async throws {
        let interval = RendererTrace.begin("WindowInspection")
        defer { RendererTrace.end("WindowInspection", interval) }
        try ensureAttachment()
        guard let current = currentLayout() else { throw SplitError("Desktop layout is unavailable.") }
        arrangements.acceptExternal(current)
        guard let next = arrangements.target(mode) else { throw SplitError("Missing target arrangement.") }
        try await memory.inspectBefore(mode, current: current, target: next)
        try ensureAttachment()
        guard currentLayout() == current else { throw SplitError("Desktop layout changed during inspection.") }
    }

    func placeBefore(_ mode: WorkspaceMode) async throws {
        let interval = RendererTrace.begin("WindowPlacementBefore")
        defer { RendererTrace.end("WindowPlacementBefore", interval) }
        guard let laptop else { throw SplitError("Missing MacBook identity.") }
        try ensureAttachment()
        guard let current = SessionTopology.layout(desktops, laptop: laptop, refreshRate: refreshRate) else {
            throw SplitError("Cannot checkpoint an incomplete desktop arrangement.")
        }
        arrangements.acceptExternal(current)
        guard let next = arrangements.target(mode) else { throw SplitError("Missing target arrangement.") }
        try await memory.beforeSwitch(mode, desktops: desktops, laptop: laptop,
                                      currentLayout: current, targetLayout: next)
    }

    func freeze() async throws {
        // WindowServer can move the carrier into a shareable desktop during a
        // mirror commit. Never expose the retained private image in that interval.
        composite?.layer?.isHidden = true
        CATransaction.flush()
        publishedMode = nil
        // Retain the complete old image and every stream until stop is known.
        for feed in feeds { try await feed.stop(preservingImage: true) }
    }

    func configure(_ mode: WorkspaceMode) async throws {
        let interval = RendererTrace.begin("TopologyTransition")
        defer { RendererTrace.end("TopologyTransition", interval) }
        guard let laptop else { throw SplitError("Missing MacBook identity.") }
        let placement = arrangements.target(mode)
        try SessionTopology.configure(desktops, laptop: laptop, mode: mode, refreshRate: refreshRate,
                                      laptopOrigin: laptopOrigin, placement: placement,
                                      settleCarrier: reanchorAfterTopology,
                                      checkAttachment: ensureOutputOwnership)
        try await wait {
            try self.reanchorAfterTopology()
            return SessionTopology.observed(self.desktops, laptop: laptop, refreshRate: self.refreshRate) == mode
        }
        guard let current = SessionTopology.layout(desktops, laptop: laptop, refreshRate: refreshRate) else {
            throw SplitError("Final source layout unavailable.")
        }
        arrangements.record(current)
        laptopOrigin = current.laptop.origin
        composite?.privateFirst = current.privateFirst
    }

    /// Unmirroring can move even a borderless, stationary carrier. Check the actual
    /// source/destination first, then restore only our window's concealed geometry.
    /// A different window, lost output or source-name collision must still fail.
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
        guard let carrier, let composite, let laptop,
              let screen = NSScreen.screens.first(where: {
                  ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == laptop
              }) else { throw SplitError("Carrier or MacBook missing.") }
        let size = CGSize(width: 3440 / screen.backingScaleFactor, height: 1440 / screen.backingScaleFactor)
        guard let frame = SessionLayout.carrierFrame(screen: screen.frame, visible: screen.visibleFrame,
            size: size, sources: desktops.filter { CGDisplayMirrorsDisplay($0.id) == 0 }.map { cocoaRect($0.bounds) }) else {
            throw SplitError("No concealed carrier corner is available for this arrangement.")
        }
        if carrier.frame != frame { carrier.setFrame(frame, display: true) }
        composite.frame = CGRect(origin: .zero, size: size)
        composite.layoutSubtreeIfNeeded()
        carrierFrame = carrier.frame
        guard !carrier.frame.intersects(screen.visibleFrame),
              !desktops.filter({ CGDisplayMirrorsDisplay($0.id) == 0 }).contains(where: { cocoaRect($0.bounds).intersects(carrier.frame) }),
              composite.convertToBacking(composite.bounds).size == CGSize(width: 3440, height: 1440) else {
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

    func publish(_ mode: WorkspaceMode) async throws {
        guard let carrier, let composite, desktops.count == 2 else { throw SplitError("Missing retained carrier.") }
        guard let lease = publication.lease else { throw SplitError("Composition publication is closed.") }
        try publication.require(lease)
        let interval = RendererTrace.begin("CaptureAndPublish")
        defer { RendererTrace.end("CaptureAndPublish", interval) }
        let since = ProcessInfo.processInfo.systemUptime
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        try publication.require(lease)
        guard SessionTopology.observed(desktops, laptop: laptop ?? 0, refreshRate: refreshRate) == mode else {
            throw SplitError("The source modes or refresh rates changed before capture.")
        }
        let next = [SessionFeed(id: desktops[0].id, width: mode == .split ? 2560 : 3440,
                                refreshRate: refreshRate, publication: publication, lease: lease)] +
            (mode == .split ? [SessionFeed(id: desktops[1].id, width: 880,
                                         refreshRate: refreshRate, publication: publication, lease: lease)] : [])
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
            guard next.allSatisfy({ $0.frames > 0 && $0.lastFrame >= since && !$0.failed }) else {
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
        // This check and the entire layer swap/unhide are one non-suspending
        // main-actor operation. No stale start or failure callback can reopen it.
        try publication.require(lease)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        composite.feeds = next
        composite.layoutSubtreeIfNeeded()
        composite.layer?.isHidden = false
        CATransaction.commit()
        CATransaction.flush()
        feeds = next; pendingFeeds = []; publishedMode = mode
        for feed in next {
            feed.onFailure = { [weak self] in
                guard let self, self.publication.permits(lease) else { return }
                self.invalidatePublication()
                self.onFailure?()
            }
        }
        retiringFeeds += old
        try await retireFeeds()
        try publication.require(lease)
        // Submission to Core Animation is measurable; physical scanout is not claimed.
    }

    private func retireFeeds() async throws {
        var firstFailure: Error?
        // Failed stops remain owned and get retried by release/maintenance.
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
        // Never destroy a source while a stream's stop is uncertain.
        try await retireFeeds()
        // Also cover explicit Quit and failures that arrive before the next health
        // timer. An external role change must not take the ordinary restore path.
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
            // Preserve the lease/blank carrier for retry, but never make local
            // desktop cleanup depend on readback from a missing physical sink.
            attachmentFailure = error
        }
        // Observe AFTER our inverse, then compare immediately before restoration.
        // Relative physical geometry ignores global origin shifts caused solely
        // by retiring a virtual main display. Other changes preserve native state.
        if attachmentFailure == nil, !attachment.cleanupPending, releasePhysicalBaseline == nil {
            releasePhysicalBaseline = PhysicalConfiguration()
        }
        let originalDell = nativeDellAvailable(target)
        let useDell = originalDell && CGDisplayIsActive(target) != 0 &&
            CGDisplayIsInMirrorSet(target) == 0 && SessionTopology.screens().contains(target)
        if !desktops.isEmpty {
            try await memory.evacuate(desktops: desktops, dell: useDell ? target : laptop, laptop: laptop)
        }
        // Capture accepted display-local placement before restoring physical origins.
        let physical = useDell ? [target, laptop] : [laptop]
        let inspection = try await WindowAccess.inspect(in: physical.map { CGDisplayBounds($0) }, requiredRegions: [])
        memory.noteSkipped(inspection.skippedApplications)
        let windows = inspection.windows
        let locals = windows.compactMap { window -> (ManagedWindow, CGDirectDisplayID, CGRect)? in
            guard let id = physical.first(where: { Geometry.containsCenter(CGDisplayBounds($0), window.frame) }) else { return nil }
            let bounds = CGDisplayBounds(id)
            return (window, id, window.frame.offsetBy(dx: -bounds.minX, dy: -bounds.minY))
        }
        // Destruction does not require unmirroring: doing so activates the old
        // full-width follower and can replay saved global display configurations.
        retiringDisplayIDs.formUnion(desktops.map { $0.id })
        desktops = []
        try await wait { self.retiringDisplayIDs.isDisjoint(with: Set(onlineDisplays())) }
        retiringDisplayIDs = []
        let physicalUnchanged = nativeDellAvailable(target) &&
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
                    // No further setters on a disconnected/replaced endpoint.
                    guard !self.destinationWasRemoved else { return true }
                    return original.preserved()
                }
            } catch {
                // Do not replay saved settings on retry after an uncertain restore
                // or a native change during its readback window.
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
            // A physical remove notification can arrive during the async inverse.
            // Finish that generation now instead of waiting for another retry.
            if destinationWasRemoved, let carrier {
                try attachment.destinationRemoved(window: carrier, from: target)
            } else { throw attachmentFailure }
        }
        carrier?.close(); carrier = nil; composite = nil
        carrierFrame = nil; carrierNumber = nil
        self.original = nil; self.laptop = nil; physicalRecord = nil; laptopOrigin = nil
        arrangements = SessionLayoutMemory()
        arrangementCandidate = nil; arrangementChangeBegan = nil
        externalOutputChanged = false
        outputAcquired = false
        preservePhysicalOnRelease = false
        releasePhysicalBaseline = nil
    }

    private func nativeDellAvailable(_ id: CGDirectDisplayID) -> Bool {
        !destinationWasRemoved && CGDisplayIsOnline(id) != 0 && CGDisplaySerialNumber(id) == targetSerial &&
            CGDisplayVendorNumber(id) == 0x10ac && CGDisplayModelNumber(id) == 0xa243
    }

    private func wait(_ check: () throws -> Bool) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 3
        repeat {
            if try check() { return }
            try await Task.sleep(nanoseconds: 25_000_000)
        } while ProcessInfo.processInfo.systemUptime < deadline
        throw SplitError("Retained display configuration did not settle.")
    }

    func startInputObservation() { input.start() }
    func sampleInput() { input.sample() }
    func finishInputObservation() -> [String: Any] { input.finish() }
}
