import Foundation
import Observation
import ScreenQuickSplitProtocol

@MainActor
protocol SessionClock {
    var now: TimeInterval { get }
    func sleep(seconds: TimeInterval) async throws
}

struct SystemSessionClock: SessionClock {
    nonisolated init() {}
    var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    func sleep(seconds: TimeInterval) async throws {
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }
}

/// Value-semantic UI projection. Poll counters, frame diagnostics and timestamps
/// never invalidate the views. The menu and windows consume this same snapshot.
struct SessionViewState: Equatable, Codable {
    let sessionGeneration: Int
    let connected: Bool
    let phase: String
    let stage: String
    let mode: WorkspaceMode
    let busy: Bool
    let preparingSplit: Bool
    let ready: Bool
    let attachment: String
    let resourcesRetained: Bool
    let rendererRestartRequired: Bool
    let restarting: Bool
    let accessibility: Bool
    let screenRecording: Bool
    let monitors: [Monitor]
    let selectedMonitor: Monitor?
    let message: String
    let error: Bool
    let unresolved: Bool
    let requestToReplyMS: Double?
    let canToggle: Bool
    let canRelease: Bool
    let canRecheck: Bool
    let canGrantPermissions: Bool
    let setup: DisplaySetupStatus?
    let compatible: Bool
    let canConfigureDisplay: Bool
    let canRestoreDisplay: Bool

    var presentationEnabled: Bool { ready && mode == .split }
    var permissionsGranted: Bool { accessibility && screenRecording }
    var headline: String {
        if preparingSplit { return "Preparing split…" }
        if restarting { return "Restarting renderer…" }
        if unresolved { return "Waiting for renderer…" }
        if busy { return "Updating session…" }
        if !connected { return "Renderer not connected" }
        if !compatible { return "Output backend unavailable" }
        if selectedMonitor == nil { return "Monitor disconnected" }
        if phase == "recovery-required" || phase == "releasing" { return "Session needs recovery" }
        if !permissionsGranted { return "Permissions required" }
        if !resourcesRetained && selectedMonitor?.outputEligible != true { return "Display setup required" }
        if presentationEnabled { return "Split active" }
        if ready && mode == .full { return "Full width · ready to split" }
        if canToggle { return "Ready to split" }
        return "Session not ready"
    }
}

@MainActor
protocol StatusDiagnostics { func record(_ state: SessionViewState) }

/// Disk work is serialized off the main actor, only on semantic transitions.
/// In particular, the regular status poll never fsyncs or rewrites identical state.
final class FileStatusDiagnostics: StatusDiagnostics, @unchecked Sendable {
    private let queue = DispatchQueue(label: "local.screenquicksplit.app.diagnostics", qos: .utility)
    private let url: URL
    init(directory: URL) { url = directory.appendingPathComponent("session-status.json") }
    @MainActor func record(_ state: SessionViewState) {
        let url = url
        queue.async {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.keyEncodingStrategy = .convertToSnakeCase
            guard let data = try? encoder.encode(state) else { return }
            let temporary = url.deletingLastPathComponent().appendingPathComponent("status-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: temporary) }
            guard FileManager.default.createFile(atPath: temporary.path, contents: data,
                                                attributes: [.posixPermissions: 0o600]) else { return }
            _ = rename(temporary.path, url.path)
        }
    }
}

@MainActor @Observable
final class SessionStore {
    private(set) var state: SessionViewState
    @ObservationIgnored var onQuitReady: (() -> Void)?
    @ObservationIgnored var onQuitCancelled: (() -> Void)?
    @ObservationIgnored var onSemanticChange: ((SessionViewState) -> Void)?
    @ObservationIgnored private let client: SessionClient
    @ObservationIgnored private let persistence: SettingsPersistence
    @ObservationIgnored private let clock: SessionClock
    @ObservationIgnored private let diagnostics: StatusDiagnostics?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var settings: AppSettings
    @ObservationIgnored private var reply: SessionReply?
    @ObservationIgnored private var connected = false
    @ObservationIgnored private var sessionGeneration = 0
    @ObservationIgnored private var selected: Monitor?
    @ObservationIgnored private var operation: SessionCommand?
    @ObservationIgnored private var queued: Intent?
    @ObservationIgnored private var preparation: Monitor?
    @ObservationIgnored private var restarting = false
    @ObservationIgnored private var quitting = false
    @ObservationIgnored private var cleanQuitAcknowledged = false
    @ObservationIgnored private var unexpectedExit = false
    @ObservationIgnored private var transportUnresolved = false
    @ObservationIgnored private var commandError: String? {
        // A local error replacing a cleanup error must not inherit its lifetime.
        didSet { recoveryErrorGeneration = nil }
    }
    @ObservationIgnored private var recoveryErrorGeneration: Int?
    @ObservationIgnored private var transportError: String?
    @ObservationIgnored private var transientMessage: String?
    @ObservationIgnored private var timingStart: TimeInterval?
    @ObservationIgnored private var timingTarget: SessionCommand?
    @ObservationIgnored private var requestToReplyMS: Double?
    @ObservationIgnored private var permissionRestartArmed = false
    // Draft and observed result drive the preview, independently of status polling.
    private(set) var currentSplit: SplitConfiguration = .default
    private(set) var appliedSplit: SplitConfiguration?
    private(set) var editingSplit = false
    var showingSetup = false
    var showingSettingsSetup = false
    var confirmingSetupRestore = false
    // Correlates the in-flight request; the UI must not treat it as applied state.
    @ObservationIgnored private var requestedSplit: SplitConfiguration?

    var canEditSplit: Bool {
        state.connected && state.selectedMonitor != nil && !state.busy &&
            (state.ready || !state.resourcesRetained)
    }
    var splitIsPending: Bool {
        guard state.presentationEnabled, let appliedSplit, let width = state.selectedMonitor?.width else { return false }
        return !currentSplit.matches(appliedSplit, totalWidth: width)
    }

    var splitFraction: Double {
        currentSplit.fraction
    }

    var splitDimensions: (Int, Int) {
        let w = selected?.width ?? 3440
        let pw = currentSplit.presentationWidth(totalWidth: w)
        return (pw, w - pw)
    }

    func selectSplit(_ config: SplitConfiguration) {
        guard canEditSplit else { return }
        currentSplit = config
        commitSplit()
    }

    func setSplitFraction(_ fraction: Double) {
        guard canEditSplit else { return }
        editingSplit = true
        currentSplit = .custom(fraction: fraction)
    }

    func commitSplit() {
        editingSplit = false
        guard canEditSplit else { return }
        if state.presentationEnabled, let selected {
            timingStart = clock.now; timingTarget = .split
            enqueue(.mode(.split, selected))
        } else {
            do { try saveSplitPreference() }
            catch { commandError = "Cannot save the split: \(error.localizedDescription)"; publish() }
        }
    }

    func cancelSplitEditing() {
        editingSplit = false
        if let selected { currentSplit = appliedSplit ?? settings.split(for: selected.serial) }
    }

    private func saveSplitPreference() throws {
        guard let selected else { return }
        let replacement = AppSettings(serviceTag: settings.serviceTag,
                                      monitorSerial: selected.serial,
                                      split: currentSplit, splits: settings.splits)
        try persistence.save(replacement)
        settings = replacement
    }

    private enum Intent {
        case enable(Monitor), mode(SessionCommand, Monitor), release, quit, permissions
        case configure(Monitor), restoreDisplay
    }

    init(client: SessionClient, persistence: SettingsPersistence,
         clock: SessionClock = SystemSessionClock(), diagnostics: StatusDiagnostics? = nil) {
        self.client = client; self.persistence = persistence; self.clock = clock; self.diagnostics = diagnostics
        do {
            settings = try persistence.load()
            if let serial = settings.monitorSerial { currentSplit = settings.split(for: serial) }
        } catch { settings = AppSettings(); commandError = "Cannot read monitor settings: \(error.localizedDescription)" }
        state = SessionViewState(sessionGeneration: 0, connected: false, phase: "idle", stage: "idle", mode: .unknown,
            busy: false, preparingSplit: false, ready: false, attachment: "unavailable",
            resourcesRetained: false, rendererRestartRequired: false, restarting: false,
            accessibility: false, screenRecording: false, monitors: [], selectedMonitor: nil,
            message: "Starting native renderer…", error: false, unresolved: false,
            requestToReplyMS: nil, canToggle: false, canRelease: false, canRecheck: true, canGrantPermissions: false,
            setup: nil, compatible: false, canConfigureDisplay: false, canRestoreDisplay: false)
        client.eventHandler = { [weak self] in self?.receive($0) }
        publish()
    }

    func start(polling: Bool = true) {
        guard !client.running, !unexpectedExit else { return }
        client.start()
        if polling { schedulePolling() }
    }

    private func schedulePolling() {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self, clock] in
            while !Task.isCancelled {
                let interval: TimeInterval = self?.state.resourcesRetained == true || self?.state.busy == true ? 1 : 5
                do { try await clock.sleep(seconds: interval) } catch { break }
                guard let self else { break }
                self.poll()
            }
        }
    }

    func poll() {
        guard client.running, client.pending == nil, operation == nil, !restarting,
              !cleanQuitAcknowledged else { return }
        _ = client.send(.status, displayID: nil, split: nil)
    }

    func refresh() {
        guard !state.busy else { return }
        // A status request already provides the requested immediate refresh.
        guard client.pending == nil else { return }
        if !client.running {
            guard !unexpectedExit else {
            transportError = "The renderer exited without confirmed cleanup. Check the displays before reopening \(ProductIdentity.name)."
                publish(); return
            }
            client.start(); return
        }
        if let reply, !reply.permissionsGranted, !reply.resourcesRetained, !reply.busy {
            beginRestart()
        } else { poll() }
    }

    func setPresentationEnabled(_ enabled: Bool) {
        guard !state.busy, let selected else { return }
        if enabled {
            guard state.canToggle else { return }
            timingStart = clock.now; timingTarget = .split; requestToReplyMS = nil
            if state.ready { enqueue(.mode(.split, selected)) }
            else { preparation = selected; enqueue(.enable(selected)) }
        } else {
            guard state.presentationEnabled else { return }
            release()
        }
    }

    func selectMonitor(serial: UInt32?) {
        guard !state.busy, !state.resourcesRetained else { return }
        let next = reply?.monitors.first { $0.serial == serial }
        guard let next else { return }
        cancelActivation()
        do {
            var splits = settings.splits
            if let previous = selected { splits[String(previous.serial)] = currentSplit }
            let split = settings.split(for: next.serial)
            let replacement = AppSettings(serviceTag: settings.serviceTag, monitorSerial: next.serial,
                                          split: split, splits: splits)
            try persistence.save(replacement)
            settings = replacement; selected = next
            currentSplit = split; appliedSplit = nil
        } catch { commandError = "Cannot save the selected monitor: \(error.localizedDescription)" }
        publish(); poll()
    }

    func grantPermissions() {
        guard state.canGrantPermissions else { return }
        permissionRestartArmed = reply?.resourcesRetained == false && reply?.busy == false
        enqueue(.permissions)
    }

    func release() {
        guard !quitting, !restarting else { return }
        cancelActivation()
        enqueue(.release)
    }

    func configureDisplay() {
        guard state.canConfigureDisplay, let selected else { return }
        cancelActivation()
        enqueue(.configure(selected))
    }

    func restoreDisplay() {
        guard state.canRestoreDisplay else { return }
        cancelActivation()
        enqueue(.restoreDisplay)
    }

    func requestQuit() {
        guard !quitting else { return }
        cancelActivation()
        quitting = true
        if cleanQuitAcknowledged {
            restarting = false
            queued = nil
            publish()
            return
        }
        if !client.running {
            // No running renderer can accept cleanup; preserve the last diagnostic.
            pollTask?.cancel(); pollTask = nil
            onQuitReady?(); return
        }
        enqueue(.quit)
    }

    private func enqueue(_ intent: Intent) {
        queued = intent
        drainQueue()
        publish()
    }

    private func drainQueue() {
        guard let intent = queued, client.pending == nil, operation == nil,
              reply?.busy != true, !transportUnresolved else { return }
        queued = nil
        switch intent {
        case .enable(let monitor):
            guard selected == monitor, canPrepare else { cancelActivation(); return }
            preparation = monitor
            send(.prepare, displayID: monitor.id, split: currentSplit)
        case .mode(let command, let monitor):
            guard selected == monitor, reply?.verifiedReady == true else {
                cancelActivation(); commandError = "The session changed before the switch could begin."; return
            }
            send(command, split: command == .split ? currentSplit : nil)
        case .release: send(.release)
        case .quit: send(.quit)
        case .permissions:
            guard reply?.resourcesRetained == false else { return }
            send(.permissions)
        case .configure(let monitor):
            guard selected == monitor, reply?.resourcesRetained == false, reply?.attachmentAvailable == true,
                  monitor.vendor == 0x10ac, monitor.product == 0xa243, monitor.serial != 0 else { return }
            send(.configureDisplay, displayID: monitor.id)
        case .restoreDisplay:
            guard reply?.resourcesRetained == false, reply?.setup?.canRestore == true else { return }
            send(.restoreDisplay)
        }
    }

    private var canPrepare: Bool {
        guard let reply else { return false }
        // A previous failed command remains visible as fault text after successful
        // rollback. A fresh idle status can authorize an explicit user retry.
        return connected && reply.ok && reply.permissionsGranted && reply.attachmentAvailable && reply.phase == "idle"
            && reply.endReason == nil
            && selected?.outputEligible == true
            && !reply.resourcesRetained && !reply.busy && !reply.rendererRestartRequired && !restarting && !quitting
    }

    private func send(_ command: SessionCommand, displayID: UInt32? = nil, split: SplitConfiguration? = nil) {
        guard client.send(command, displayID: displayID, split: split) else {
            commandError = "Cannot deliver the command: the renderer is not available."
            cancelActivation(); publish(); return
        }
        operation = command == .status ? nil : command
        if command == .split { requestedSplit = split }
        if command != .status && !(command == .quit && restarting) {
            commandError = nil; transportError = nil
        }
        transientMessage = preparation != nil ? "Preparing split…" : "Native session: \(command.rawValue)…"
    }

    private func receive(_ event: ClientEvent) {
        switch event {
        case .started:
            sessionGeneration += 1
            connected = false; cleanQuitAcknowledged = false; transportError = nil
            _ = client.send(.status, displayID: nil, split: nil)
        case .failure(let message, let unresolved):
            transportError = message; transportUnresolved = unresolved
            cancelActivation()
            if !unresolved {
                operation = nil
                if restarting { restarting = false }
                if quitting { quitting = false; onQuitCancelled?() }
            }
        case .reply(let command, let next): handle(command, next)
        case .exited(let status): handleExit(status)
        }
        publish()
    }

    /// Returns one confirmation/persistence failure for the normal reply error path.
    private func confirmSplit(_ next: SessionReply) -> String? {
        guard let requestedSplit else { return nil }
        defer { self.requestedSplit = nil }
        if next.commandCancelled == true, next.endReason != nil { return next.failure }
        guard next.ok, next.failure == nil, next.verifiedReady, next.mode == .split,
              let actual = next.split, let width = selected?.width,
              actual.matches(requestedSplit, totalWidth: width) else {
            if let actual = next.split { currentSplit = actual }
            return next.failure ?? "The renderer did not confirm the requested partition sizes."
        }
        currentSplit = requestedSplit
        do { try saveSplitPreference() }
        catch { return "Cannot save the split: \(error.localizedDescription)" }
        return nil
    }

    private func handle(_ command: SessionCommand, _ next: SessionReply) {
        let previous = reply
        reply = next; connected = true; operation = nil
        if next.permissionsGranted || next.resourcesRetained { permissionRestartArmed = false }
        transportUnresolved = false; transportError = nil; transientMessage = nil
        let serial = selected?.serial ?? settings.monitorSerial
        selected = next.monitors.first { $0.serial == serial }
        if selected == nil, serial == nil, next.monitors.count == 1 { selected = next.monitors[0] }
        if previous == nil, let selected { currentSplit = settings.split(for: selected.serial) }
        appliedSplit = next.verifiedReady ? next.split : nil
        let splitError = command == .split ? confirmSplit(next) : nil
        if command == .status && !next.rendererRestartRequired { restarting = false }
        if let failure = next.failure ?? splitError {
            commandError = failure
            recoveryErrorGeneration = next.resourcesRetained && next.endReason != nil ? sessionGeneration : nil
        } else if next.clean, next.phase == "idle", next.endReason != nil,
                  recoveryErrorGeneration == sessionGeneration {
            // Removal can refine outputChanged to displayDisconnected between polls.
            // Only verified cleanup by the same helper resolves its recovery error.
            commandError = nil
        } else if command != .status && !(command == .quit && restarting) && next.endReason == nil {
            commandError = nil
        }

        // Captured monitor identity includes display ID and serial. Replugging the
        // same serial with a fresh endpoint still cancels its old enable intent.
        let sessionLost = next.endReason != nil || next.phase == "recovery-required" || next.rendererRestartRequired
            || (previous?.resourcesRetained == true && !next.resourcesRetained)
        if sessionLost { cancelActivation(); requestToReplyMS = nil }
        if case .mode(_, let monitor) = queued, selected != monitor || !next.verifiedReady { cancelActivation() }
        if let target = preparation {
            let valid = selected == target && next.ok && (command == .status || next.failure == nil) && next.permissionsGranted
                && next.attachmentAvailable && !next.rendererRestartRequired && !quitting && !restarting
            if command == .prepare {
                if valid && next.verifiedReady && !next.busy && next.mode == .split {
                    preparation = nil
                    requestedSplit = currentSplit
                    commandError = confirmSplit(next)
                    if let start = timingStart { requestToReplyMS = (clock.now - start) * 1_000 }
                    timingStart = nil; timingTarget = nil
                } else if valid && next.verifiedReady && next.mode == .full && !next.busy {
                    preparation = nil
                    send(.split, split: currentSplit)
                    return
                } else {
                    cancelActivation()
                    if next.failure == nil { commandError = "Preparation did not confirm a ready session; Split was cancelled." }
                }
            } else if command == .status && (!valid || !canPrepare) { cancelActivation() }
        }

        if command == timingTarget, let start = timingStart {
            requestToReplyMS = (clock.now - start) * 1_000
            if !next.ok || !next.verifiedReady || next.mode.rawValue != command.rawValue {
                commandError = next.failure ?? "The renderer did not verify the requested display mode."
            }
            timingStart = nil; timingTarget = nil
        }
        if command == .release || (command == .prepare && next.mode != .split) || sessionLost { requestToReplyMS = nil }

        if command == .quit {
            cleanQuitAcknowledged = next.clean && next.failure == nil
            if cleanQuitAcknowledged {
                transientMessage = "Cleanup confirmed; waiting for renderer exit…"
            } else {
                restarting = false; quitting = false
                commandError = next.failure ?? "The renderer could not confirm clean shutdown."
                onQuitCancelled?()
            }
            return
        }
        if quitting { drainQueue(); return }
        if !next.resourcesRetained && !next.busy && (next.rendererRestartRequired || command == .release && next.ok) {
            beginRestart(); return
        }
        drainQueue()
    }

    private func beginRestart() {
        guard client.running, client.pending == nil, let reply, !reply.resourcesRetained,
              !reply.busy, !restarting, !quitting, !transportUnresolved else { return }
        cancelActivation(); queued = nil
        permissionRestartArmed = false
        restarting = true; cleanQuitAcknowledged = false
        send(.quit)
        publish()
    }

    private func handleExit(_ status: Int32) {
        let mayRestart = restarting && cleanQuitAcknowledged && status == 0
        let permissionRestart = permissionRestartArmed && !quitting &&
            reply?.resourcesRetained == false && reply?.busy == false
        permissionRestartArmed = false
        let mayQuit = quitting && cleanQuitAcknowledged && status == 0
        let wasQuitting = quitting
        connected = false; operation = nil; transportUnresolved = false
        requestedSplit = nil; appliedSplit = nil; editingSplit = false
        restarting = false; quitting = false
        cancelActivation(); queued = nil
        if mayQuit {
            pollTask?.cancel(); pollTask = nil
            onQuitReady?()
        } else if mayRestart || permissionRestart {
            reply = nil; cleanQuitAcknowledged = false; selected = nil
            unexpectedExit = false
            client.start() // New instance always starts idle and receives status only.
        } else {
            unexpectedExit = status != -1
            if transportError == nil {
                transportError = "The renderer stopped without confirmed clean shutdown (exit \(status))."
            }
            if wasQuitting { onQuitCancelled?() }
        }
    }

    private func cancelActivation() {
        preparation = nil; timingStart = nil; timingTarget = nil
        if let queued {
            switch queued { case .enable, .mode: self.queued = nil; default: break }
        }
    }

    private func publish() {
        let busy = operation != nil || reply?.busy == true || restarting || quitting || queued != nil || transportUnresolved
        let ready = connected && reply?.verifiedReady == true && !transportUnresolved
        let permissions = reply?.permissionsGranted == true
        let retained = reply?.resourcesRetained == true
        let canToggle = connected && selected != nil && !busy && (ready || canPrepare)
        let message: String
        if let error = commandError, let transportError { message = "\(error)\n\(transportError)" }
        else if let error = transportError ?? commandError { message = error }
        else if let transientMessage { message = transientMessage }
        else if let reply, reply.endReason != nil && retained { message = reply.message }
        else if !connected { message = "Connecting to \(ProductIdentity.helperDisplayName)…" }
        else if reply?.attachmentAvailable == false {
            message = reply?.message ?? "Output attachment is unavailable on this macOS build."
        }
        else if !permissions {
            let missing = [reply?.accessibility == true ? nil : "Accessibility",
                           reply?.screenRecording == true ? nil : "Screen Recording"].compactMap { $0 }.joined(separator: " and ")
            message = "\(ProductIdentity.helperDisplayName) needs \(missing) access. Grant permissions, then choose Restart / recheck."
        } else if selected == nil { message = "Connect the selected monitor to continue." }
        else if !retained && selected?.outputEligible != true {
            message = reply?.setup?.message ?? "Check the display setup before enabling Presentation mode."
        }
        else if !retained { message = "Turn on Presentation mode to prepare automatically and split the display." }
        else { message = reply?.message ?? "Session not verified." }
        let next = SessionViewState(sessionGeneration: sessionGeneration,
            connected: connected, phase: reply?.phase ?? "idle", stage: reply?.stage ?? "idle",
            mode: ready ? reply!.mode : .unknown, busy: busy, preparingSplit: preparation != nil,
            ready: ready, attachment: reply?.attachment ?? "unavailable", resourcesRetained: retained,
            rendererRestartRequired: reply?.rendererRestartRequired == true, restarting: restarting,
            accessibility: connected && reply?.accessibility == true,
            screenRecording: connected && reply?.screenRecording == true,
            monitors: connected ? reply?.monitors ?? [] : [], selectedMonitor: connected ? selected : nil,
            message: message, error: commandError != nil || transportError != nil, unresolved: transportUnresolved,
            requestToReplyMS: requestToReplyMS, canToggle: canToggle,
            canRelease: connected && !busy && retained, canRecheck: !busy,
            canGrantPermissions: connected && !busy && !retained && !permissions,
            setup: reply?.setup, compatible: connected && reply?.attachmentAvailable == true,
            canConfigureDisplay: connected && !busy && !retained && reply?.attachmentAvailable == true &&
                selected?.vendor == 0x10ac && selected?.product == 0xa243 && (selected?.serial ?? 0) != 0 &&
                selected?.outputEligible == false && reply?.setup?.phase != "error",
            canRestoreDisplay: connected && !busy && !retained && reply?.setup?.canRestore == true)
        guard next != state else { return }
        state = next
        diagnostics?.record(next)
        onSemanticChange?(next)
    }

    deinit { pollTask?.cancel() }
}
