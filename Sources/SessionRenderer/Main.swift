import AppKit
import SessionCore
import OutputBridge
import ScreenQuickSplitProtocol

private let sessionDisplayChanged: CGDisplayReconfigurationCallBack = { display, flags, context in
    if flags.contains(.beginConfigurationFlag), let context {
        let delegate = Unmanaged<SessionDelegate>.fromOpaque(context).takeUnretainedValue()
        Task { @MainActor in
            if delegate.controller.phase == .ready && !delegate.controller.busy {
                delegate.backend.pauseForArrangement()
            }
        }
    }
    // Output-only desktops also disappear from enumeration. Accept removal only
    // when the callback's up-to-date CG state invalidates the endpoint itself.
    guard flags.contains(.removeFlag), CGDisplayVendorNumber(display) == 0,
          CGDisplayCopyDisplayMode(display) == nil, let context else { return }
    let delegate = Unmanaged<SessionDelegate>.fromOpaque(context).takeUnretainedValue()
    Task { @MainActor in
        if delegate.backend.displayRemoved(display) { delegate.controller.destinationRemoved() }
        delegate.controller.screenParametersChanged()
    }
}

@MainActor
final class SessionDelegate: NSObject, NSApplicationDelegate {
    let provider = ProcessNameOutputAttachment()
    lazy var backend = RetainedSessionBackend(attachment: provider)
    lazy var controller = SessionController(backend: backend)
    var health: Timer?
    var sleepObserver: NSObjectProtocol?
    var screenObserver: NSObjectProtocol?
    var maintenanceRunning = false
    private var closingTransport = false
    private let displaySetup = DisplayRoleSetup()
    private var setupBusy = false
    private var setupStatus: DisplaySetupStatus?

    private func scheduleHealth() {
        // Every command re-evaluates scheduling on completion. An idle session
        // has neither an attachment to monitor nor cleanup to retry.
        if controller.phase == .idle {
            health?.invalidate()
            health = nil
            return
        }
        guard health == nil else { return }
        let interval: TimeInterval = 0.25
        health = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.maintenanceRunning, !self.setupBusy else { return }
                self.maintenanceRunning = true
                defer { self.maintenanceRunning = false; self.scheduleHealth() }
                let interval = RendererTrace.begin("Maintenance")
                defer { RendererTrace.end("Maintenance", interval) }
                await self.controller.maintenance()
            }
        }
        health?.tolerance = 0.025
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        Diagnostics.record("renderer-started", ["version": ProductIdentity.version, "build": ProductIdentity.build])
        if Array(CommandLine.arguments.dropFirst()) == ["--check-identity"] {
            // Observe the renamed helper's own window attribution without acquiring
            // an output or creating virtual displays. Never activate or accept input.
            let window = SessionCarrier(contentRect: NSRect(x: -30000, y: -30000, width: 16, height: 16),
                styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.ignoresMouseEvents = true
            window.orderBack(nil)
            let windows = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] ?? []
            let own = windows.first { ($0[kCGWindowNumber as String] as? Int) == window.windowNumber }
            let result: [String: Any] = ["process_name": ProcessInfo.processInfo.processName,
                "window_owner": own?[kCGWindowOwnerName as String] ?? NSNull(),
                "display_name": NSRunningApplication.current.localizedName ?? "",
                "output_mutations": 0, "provider_available": provider.available]
            if let data = try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]) {
                FileHandle.standardOutput.write(data + Data([10]))
            }
            window.close()
            NSApp.terminate(nil)
            return
        }
        if Array(CommandLine.arguments.dropFirst()) == ["--check-windows"] {
            // Explicit read-only probe through the signed LaunchServices helper.
            // Uses the same bounded AX path as Prepare, with no display mutations.
            Task { @MainActor in
                var result: [String: Any] = ["output_mutations": 0,
                    "accessibility": AXIsProcessTrusted(), "screen_recording": CGPreflightScreenCaptureAccess()]
                do {
                    guard AXIsProcessTrusted(), CGPreflightScreenCaptureAccess() else {
                        throw SplitError("Window inspection requires existing Accessibility and Screen Recording grants.")
                    }
                    result["window_count"] = try await WindowAccess.windows(in: onlineDisplays().map { CGDisplayBounds($0) }).count
                    result["ok"] = true
                } catch { result["ok"] = false; result["error"] = error.localizedDescription }
                if let data = try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]) {
                    FileHandle.standardOutput.write(data + Data([10]))
                }
                await Diagnostics.flush()
                NSApp.terminate(nil)
            }
            return
        }
        CGDisplayRegisterReconfigurationCallback(sessionDisplayChanged,
            Unmanaged.passUnretained(self).toOpaque())
        backend.onFailure = { [weak self] in self?.controller.healthCheck(reason: "Source capture stopped.") }
        scheduleHealth()
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.backend.screenParametersChanged()
                self?.controller.screenParametersChanged()
            }
        }
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.controller.healthCheck(reason: "Session suspended for sleep; attachment must be revalidated.") }
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            while let line = readLine() {
                let received = ProcessInfo.processInfo.systemUptime
                guard line.utf8.count < 8192, let data = line.data(using: .utf8),
                      let request = try? SessionRequest.decode(data) else { continue }
                Task { @MainActor in await self?.handle(request, received: received) }
            }
            Task { @MainActor in self?.requestTransportCleanup() }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        CGDisplayRemoveReconfigurationCallback(sessionDisplayChanged,
            Unmanaged.passUnretained(self).toOpaque())
    }

    private func requestTransportCleanup() {
        guard !closingTransport else { return }
        closingTransport = true
        backend.invalidatePublication()
        Task { @MainActor in
            while controller.busy || setupBusy { try? await Task.sleep(nanoseconds: 25_000_000) }
            while true {
                do { try await controller.release(); NSApp.terminate(nil); break }
                catch {
                    Diagnostics.record("session-exit-recovery-failed", ["error": error.localizedDescription])
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                }
            }
        }
    }

    private func sendReply(_ data: Data) -> Bool {
        data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return true }
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(STDOUT_FILENO, base.advanced(by: offset), bytes.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { return false }
                offset += count
            }
            return true
        }
    }

    func handle(_ request: SessionRequest, received: Double) async {
        defer { scheduleHealth() }
        guard !closingTransport else { return }
        let command = request.command.rawValue
        var error: String?
        var cancelled = false
        if request.command != .status {
            Diagnostics.record("native-session-request", ["request_id": request.id, "command": command,
                "display_id": request.displayID as Any? ?? NSNull(), "phase": controller.phase.rawValue])
        }
        do {
            guard !setupBusy || request.command == .status else { throw SplitError("Display setup is in progress.") }
            switch command {
            case "status": break
            case "configure-display", "restore-display":
                guard !controller.busy, !backend.hasResources, !maintenanceRunning else {
                    throw SplitError("Release the session before changing persistent display setup.")
                }
                if request.command == .configureDisplay {
                    guard provider.available, let id = request.displayID,
                          CGDisplayIsOnline(id) != 0, CGDisplayIsBuiltin(id) == 0,
                          CGDisplayVendorNumber(id) == 0x10ac, CGDisplayModelNumber(id) == 0xa243,
                          CGDisplaySerialNumber(id) != 0,
                          onlineDisplays().filter({ CGDisplayVendorNumber($0) == 0x10ac &&
                              CGDisplayModelNumber($0) == 0xa243 }).count == 1 else {
                        throw SplitError("Setup requires the reviewed macOS build and exactly one connected Dell U3425WE with PBP off.")
                    }
                }
                setupBusy = true
                defer { setupBusy = false }
                try await displaySetup.perform(restore: request.command == .restoreDisplay)
            case "permissions":
                guard !controller.busy else { throw SplitError("Session is busy.") }
                _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
                _ = CGRequestScreenCaptureAccess()
            case "prepare":
                guard !controller.busy else { throw SplitError("Session is busy.") }
                if !backend.hasResources {
                    backend.target = request.displayID
                    if let split = request.split { backend.splitConfig = split }
                } else if controller.ready {
                    guard request.displayID == backend.target else {
                        throw SplitError("The active session belongs to a different display.")
                    }
                    if let split = request.split, try backend.geometry(for: split) != backend.resolved {
                        throw SplitError("Switch the active partition explicitly before preparing again.")
                    }
                }
                try await controller.prepare(request.split == nil ? .full : .split)
            case "full", "split":
                let geometry = command == "split" ? try request.split.map { try backend.geometry(for: $0) } : nil
                try await controller.switchMode(SessionCore.WorkspaceMode(rawValue: command)!,
                                                geometry: geometry, receivedAt: received)
            case "release", "quit": try await controller.release()
            default: throw SplitError("Unknown native-session command.")
            }
        } catch is SessionCore.SessionEndReason { cancelled = true }
        catch let failure { error = failure.localizedDescription }
        // Setup receipts are independent of active-session health. Refresh them
        // only on idle status or after setup attempts (including failures).
        if !setupBusy, !controller.busy, !backend.hasResources,
           [.status, .configureDisplay, .restoreDisplay].contains(request.command) {
            setupStatus = await displaySetup.inspect()
        }
        let data = replyData(request, error: error, cancelled: cancelled)
        if let data {
            guard sendReply(data + Data([10])) else { requestTransportCleanup(); return }
        }
        if command == "quit" && error == nil {
            closingTransport = true
            // Cleanup is verified; diagnostic disk I/O must not hold up exit/restart.
            NSApp.terminate(nil)
        }
    }

    /// A synchronous snapshot: never retain cached observations across an await.
    private func replyData(_ request: SessionRequest, error: String?, cancelled: Bool) -> Data? {
        let command = request.command.rawValue
        backend.beginObservationDecision()
        defer { backend.endObservationDecision() }
        var result = controller.status()
        if setupBusy { result["busy"] = true }
        if let setupStatus, let encoded = try? JSONEncoder().encode(setupStatus),
           let object = try? JSONSerialization.jsonObject(with: encoded) { result["setup"] = object }
        result["id"] = request.id; result["ok"] = error == nil && !cancelled
        result["command_cancelled"] = cancelled
        if let reason = controller.endReason {
            // Core owns policy; the renderer maps the lifecycle outcome to IPC.
            let wire: ScreenQuickSplitProtocol.SessionEndReason
            switch reason {
            case .displayDisconnected: wire = .displayDisconnected
            case .outputChanged: wire = .outputChanged
            }
            result["end_reason"] = wire.rawValue
        }
        result["accessibility"] = AXIsProcessTrusted()
        result["screen_recording"] = CGPreflightScreenCaptureAccess()
        result["monitors"] = backend.monitorRecords()
        if let split = backend.confirmedSplit {
            result["split"] = ["numerator": split.numerator, "denominator": split.denominator]
        }
        if let resolved = backend.resolved {
            result["resolved"] = ["total_width": resolved.totalWidth, "total_height": resolved.totalHeight,
                                   "presentation_width": resolved.presentationWidth, "private_width": resolved.privateWidth]
        }
        if request.command != .status || controller.fault != nil || Diagnostics.traceFrames {
            result["diagnostic"] = backend.diagnostic()
        }
        result["provider"] = "process-name-output"
        result["provider_preflight"] = provider.preflight
        if !provider.available {
            result["message"] = provider.preflight["error"] as? String ?? "Output attachment is unavailable on this macOS build."
        }
        result["attachment_cleanup_pending"] = provider.cleanupPending
        result["product_acceptance_verified"] = false
        if let error { result["error"] = error }
        if command != "status" {
            if error != nil { Diagnostics.record("configuration-failed", ["command": command,
                "requested_split": request.split.map { ["numerator": $0.numerator, "denominator": $0.denominator] } as Any? ?? NSNull(),
                "error": error as Any? ?? NSNull(), "observation": backend.diagnostic()]) }
            Diagnostics.record("native-session-command", ["request_id": request.id,
                "command": command, "ok": error == nil && !cancelled, "cancelled": cancelled,
                "stage": controller.stage, "phase": controller.phase.rawValue,
                "window_warning": backend.windowWarning as Any? ?? NSNull(),
                "error": error as Any? ?? NSNull(),
                "timing": controller.timing as Any? ?? NSNull()])
        }
        return try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
    }
}

@main enum SessionMain {
    @MainActor static func main() {
        signal(SIGPIPE, SIG_IGN) // A lost reader requests cleanup; it must not kill the display owner.
        // Build/identity check only: no display creation, role setter or permissions UI.
        if CommandLine.arguments.contains("--preflight") {
            var result = ScreenQuickSplitOutputPreflight() as? [String: Any] ?? [:]
            result["accessibility"] = AXIsProcessTrusted()
            result["screen_recording"] = CGPreflightScreenCaptureAccess()
            result["output_mutations"] = 0
            if let data = try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]) {
                FileHandle.standardOutput.write(data + Data([10]))
            }
            return
        }
        let dir = Diagnostics.directory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let lock = open(dir.appendingPathComponent("helper.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else { exit(1) }
        defer { close(lock) }
        let app = NSApplication.shared
        let delegate = SessionDelegate()
        app.delegate = delegate
        app.run()
        withExtendedLifetime(delegate) {}
    }
}
