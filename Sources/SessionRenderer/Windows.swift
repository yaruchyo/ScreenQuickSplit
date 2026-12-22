import AppKit
import ApplicationServices
import SessionCore

/// Only the AX executor accesses element. Other actors carry immutable identity
/// and geometry, never AX objects or NSWindow/NSRunningApplication instances.
/// CF retention/release is thread safe; all AX messaging and CFEqual are confined
/// to the queue. Weak interning preserves identity without retaining closed apps.
final class AXWindowToken: @unchecked Sendable {
    let id = UUID()
    fileprivate let element: AXUIElement
    init(_ element: AXUIElement) { self.element = element }
}

struct ManagedWindow: Sendable {
    let token: AXWindowToken
    let pid: pid_t
    let windowID: CGWindowID?
    let frame: CGRect
    let fullScreen: Bool
    let appName: String

    init(token: AXWindowToken, pid: pid_t, windowID: CGWindowID? = nil,
         frame: CGRect, fullScreen: Bool, appName: String) {
        self.token = token; self.pid = pid; self.windowID = windowID
        self.frame = frame; self.fullScreen = fullScreen; self.appName = appName
    }
}

struct WindowPlacementTarget: Sendable {
    let window: ManagedWindow
    let frame: CGRect
    /// nil requires exact restoration. A bound allows only stable constrained
    /// dimensions at the requested (or size-clamped) origin on this desktop.
    var destination: CGRect? = nil
    var required = true
}

struct WindowInspection {
    let windows: [ManagedWindow]
    let skippedApplications: [String]
}

struct WindowPlacementResult: Sendable {
    var pending: [ManagedWindow]
    var accepted: [UUID: CGRect] = [:]
    var constrained: Set<UUID> = []
    var closed: Set<UUID> = []
}

private struct AXApplicationSnapshot: Sendable {
    let pid: pid_t
    let name: String
}

enum AXReadFailure: Error {
    case response(AXError)
    case malformed
    case budget
}

/// AXWindows may contain non-window elements (Finder exposes an AXScrollArea).
/// Classify the role first; only actual windows require a readable subrole.
enum AXWindowClassification {
    static func isManaged(readString: (String) throws -> String) throws -> Bool {
        guard try readString(kAXRoleAttribute) == kAXWindowRole else { return false }
        let subrole = try readString(kAXSubroleAttribute)
        return subrole == kAXStandardWindowSubrole || subrole == kAXDialogSubrole
    }
}

/// The lock protects cancellation only. Budget accounting and AX state are used
/// exclusively by the queue. Cancellation waits for the bounded in-flight call
/// to finish before resuming: a rollback must not race a late setter.
private final class AXOperation: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    let deadline: Double
    var budget: WindowOperationBudget
    var callCeiling = 0.15 // Queue-confined; only unresolved retries increase it.
    var lastReadAttribute: String? // Queue-confined diagnostic context; never attribute values.
    var lastReadSeconds = 0.0
    var lastReadTimeout = 0.0

    init(duration: Double, calls: Int) {
        budget = WindowOperationBudget(start: ProcessInfo.processInfo.systemUptime,
                                       duration: duration, maximumCalls: calls)
        deadline = budget.deadline
    }

    var cancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return stopped
    }

    func cancel() { lock.lock(); stopped = true; lock.unlock() }

    func check() throws {
        if cancelled { throw CancellationError() }
    }

    func timeout(until localDeadline: Double? = nil) throws -> Float {
        try check()
        let now = ProcessInfo.processInfo.systemUptime
        let limit = min(callCeiling, localDeadline.map { $0 - now } ?? callCeiling)
        guard let value = budget.nextCallTimeout(at: now, ceiling: limit) else { throw AXReadFailure.budget }
        return Float(value)
    }
}

private final class AXWindowExecutor: @unchecked Sendable {
    static let shared = AXWindowExecutor()
    private let queue = DispatchQueue(label: "local.screenquicksplit.window-access", qos: .userInitiated)
    private struct WeakToken { weak var value: AXWindowToken? }
    private var tokens: [pid_t: [WeakToken]] = [:]

    func run<T: Sendable>(_ operation: AXOperation,
                         _ work: @escaping @Sendable (AXWindowExecutor) throws -> T) async throws -> T {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    do {
                        try operation.check()
                        let result = try work(self)
                        try operation.check()
                        continuation.resume(returning: result)
                    } catch { continuation.resume(throwing: error) }
                }
            }
        } onCancel: { operation.cancel() }
    }

    private static let axWindowID: (@convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError)? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow") else { return nil }
        return unsafeBitCast(symbol, to: (@convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError).self)
    }()

    private func windowID(_ element: AXUIElement) -> CGWindowID? {
        guard let getter = Self.axWindowID else { return nil }
        var id: CGWindowID = 0
        guard getter(element, &id) == .success, id != 0 else { return nil }
        return id
    }

    private func token(_ element: AXUIElement, pid: pid_t) -> AXWindowToken {
        dispatchPrecondition(condition: .onQueue(queue))
        tokens = tokens.compactMapValues {
            let live = $0.filter { $0.value != nil }
            return live.isEmpty ? nil : live
        }
        if let known = tokens[pid]?.compactMap({ $0.value }).first(where: { CFEqual($0.element, element) }) {
            return known
        }
        let next = AXWindowToken(element)
        tokens[pid, default: []].append(WeakToken(value: next))
        return next
    }

    private func read(_ element: AXUIElement, _ key: String, operation: AXOperation,
                      until deadline: Double? = nil) throws -> CFTypeRef {
        dispatchPrecondition(condition: .onQueue(queue))
        operation.lastReadAttribute = key
        let timeout = try operation.timeout(until: deadline)
        operation.lastReadTimeout = Double(timeout)
        let started = ProcessInfo.processInfo.systemUptime
        defer { operation.lastReadSeconds = ProcessInfo.processInfo.systemUptime - started }
        guard AXUIElementSetMessagingTimeout(element, timeout) == .success else { throw AXReadFailure.malformed }
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, key as CFString, &value)
        guard error == .success else { throw AXReadFailure.response(error) }
        guard let value else { throw AXReadFailure.malformed }
        return value
    }

    private func frame(_ element: AXUIElement, operation: AXOperation,
                       until deadline: Double? = nil) throws -> CGRect {
        try AXWindowReader.frame(element) { try read($0, $1, operation: operation, until: deadline) }
    }

    func inspect(_ app: AXApplicationSnapshot, regions: [CGRect], attempt: Int,
                 requiredWindows: [ManagedWindow], excludedRegions: [CGRect], previous: AXApplicationInspection?,
                 operation: AXOperation) throws -> AXApplicationInspection {
        operation.lastReadAttribute = nil
        func failed(_ error: Error) {
            var fields: [String: Any] = ["application": app.name, "pid": app.pid,
                "attribute": operation.lastReadAttribute as Any? ?? NSNull(),
                "attempt": attempt, "calls": operation.budget.calls,
                "read_ms": operation.lastReadSeconds * 1000,
                "timeout_ms": operation.lastReadTimeout * 1000,
                "remaining_ms": max(0, operation.deadline - ProcessInfo.processInfo.systemUptime) * 1000]
            switch error {
            case AXReadFailure.response(let code): fields["ax_error"] = code.rawValue
            case AXReadFailure.malformed: fields["failure"] = "malformed-response-or-timeout-setup"
            case AXReadFailure.budget: fields["failure"] = "operation-budget-exhausted"
            default: fields["failure"] = "unexpected-inspection-error"
            }
            Diagnostics.record("window-inspection-failed", fields)
        }
        operation.callCeiling = min(0.45, 0.15 * Double(attempt))
        let deadline = min(operation.deadline, ProcessInfo.processInfo.systemUptime + 0.8)
        let application = AXUIElementCreateApplication(app.pid)
        do {
            guard let list = try read(application, kAXWindowsAttribute, operation: operation, until: deadline) as? [AXUIElement] else {
                throw AXReadFailure.malformed
            }
            // CG can still show windows while AX catches up. Only a fresh CG
            // snapshot may remove those candidates after an empty AX response.
            if list.isEmpty {
                let error = AXReadFailure.response(.cannotComplete)
                failed(error)
                return AXApplicationInspection(issues: [AXWindowReadIssue(token: nil, frame: nil, error: error)],
                                               listedTokens: [])
            }
            return try AXWindowReader.inspect(elements: list, regions: regions, requiredWindows: requiredWindows,
                excludedRegions: excludedRegions, previous: previous,
                read: { try self.read($0, $1, operation: operation, until: deadline) },
                makeWindow: { ManagedWindow(token: self.token($0, pid: app.pid), pid: app.pid,
                    windowID: self.windowID($0), frame: $1, fullScreen: $2, appName: app.name) },
                token: { self.token($0, pid: app.pid) }, failed: failed)
        } catch is CancellationError { throw CancellationError() }
        catch {
            failed(error)
            return AXApplicationInspection(windows: previous?.windows ?? [],
                issues: [AXWindowReadIssue(token: nil, frame: nil, error: error)])
        }
    }

    private enum Observation { case frame(CGRect), closed, unreadable }

    private func observe(_ window: ManagedWindow, operation: AXOperation) throws -> Observation {
        do { return .frame(try frame(window.token.element, operation: operation)) }
        catch is CancellationError { throw CancellationError() }
        catch {
            // Only a successful fresh membership query can prove closure. Never
            // infer it from cannotComplete, invalidUIElement or a timeout alone.
            do {
                let app = AXUIElementCreateApplication(window.pid)
                guard let list = try read(app, kAXWindowsAttribute, operation: operation) as? [AXUIElement] else { return .unreadable }
                return list.contains { CFEqual($0, window.token.element) } ? .unreadable : .closed
            } catch is CancellationError { throw CancellationError() }
            catch { return .unreadable }
        }
    }

    private func set(_ element: AXUIElement, _ key: String, _ value: AXValue,
                     operation: AXOperation) throws {
        let timeout = try operation.timeout()
        guard AXUIElementSetMessagingTimeout(element, timeout) == .success else { throw AXReadFailure.malformed }
        let error = AXUIElementSetAttributeValue(element, key as CFString, value)
        guard error == .success else { throw AXReadFailure.response(error) }
    }

    private func move(_ target: WindowPlacementTarget, previous: CGRect?, operation: AXOperation) throws {
        var size = target.frame.size
        var point = target.frame.origin
        if let previous, let destination = target.destination,
           previous.width <= destination.width, previous.height <= destination.height {
            point = Geometry.clamp(CGRect(origin: point, size: previous.size), to: destination).origin
        }
        guard let sizeValue = AXValueCreate(.cgSize, &size), let position = AXValueCreate(.cgPoint, &point) else { return }
        // Suppress AXEnhancedUserInterface animations during placement so Electron
        // and Chromium windows settle in one pass; always restore if we changed it.
        let appElement = AXUIElementCreateApplication(target.window.pid)
        let enhancedKey = "AXEnhancedUserInterface" as CFString
        var restoreEnhanced = false
        if let timeout = try? operation.timeout(),
           AXUIElementSetMessagingTimeout(appElement, min(timeout, 0.1)) == .success {
            var current: CFTypeRef?
            if AXUIElementCopyAttributeValue(appElement, enhancedKey, &current) == .success,
               (current as? Bool) == true,
               AXUIElementSetAttributeValue(appElement, enhancedKey, kCFBooleanFalse) == .success {
                restoreEnhanced = true
            }
        }
        defer {
            if restoreEnhanced {
                _ = AXUIElementSetMessagingTimeout(appElement, 0.1)
                _ = AXUIElementSetAttributeValue(appElement, enhancedKey, kCFBooleanTrue)
            }
        }
        // A read-only size does not prohibit positioning. Every setter consumes
        // the same absolute budget, and every outcome still requires readback.
        for (key, value) in [(kAXSizeAttribute, sizeValue), (kAXPositionAttribute, position), (kAXSizeAttribute, sizeValue)] {
            do { try set(target.window.token.element, key, value, operation: operation) }
            catch is CancellationError { throw CancellationError() }
            catch AXReadFailure.budget { return }
            catch { continue }
        }
    }

    struct Pass: Sendable {
        var accepted: [UUID: CGRect] = [:]
        var constrained: Set<UUID> = []
        var closed: Set<UUID> = []
        var observed: [UUID: CGRect] = [:]
    }

    func place(_ targets: [WindowPlacementTarget], previous: [UUID: CGRect],
               attempts: [UUID: Int], operation: AXOperation, issueMoves: Bool = true) throws -> Pass {
        var result = Pass()
        for target in targets {
            try operation.check()
            let id = target.window.token.id
            operation.callCeiling = min(0.35, 0.15 + 0.10 * Double(max(0, attempts[id, default: 1] - 1)))
            let first = try observe(target.window, operation: operation)
            if case .closed = first { result.closed.insert(id); continue }
            if case .frame(let actual) = first,
               WindowPlacementAcceptance.evaluate(actual: actual, requested: target.frame,
                                                  destination: target.destination) == .exact {
                result.accepted[id] = actual
                continue
            }
            if issueMoves { try move(target, previous: previous[id], operation: operation) }
            let observation = issueMoves ? try observe(target.window, operation: operation) : first
            switch observation {
            case .closed: result.closed.insert(id)
            case .unreadable: break
            case .frame(let actual):
                result.observed[id] = actual
                let stableSize = previous[id].map {
                    abs($0.width - actual.width) <= 3 && abs($0.height - actual.height) <= 3
                } ?? false
                if let acceptance = WindowPlacementAcceptance.evaluate(actual: actual, requested: target.frame,
                    destination: target.destination, allowConstrainedSize: stableSize && attempts[id, default: 0] >= 2) {
                    result.accepted[id] = actual
                    if acceptance == .constrainedSize { result.constrained.insert(id) }
                }
            }
            if result.accepted[id] == nil, !result.closed.contains(id) {
                func rect(_ value: CGRect) -> [CGFloat] { [value.minX, value.minY, value.width, value.height] }
                Diagnostics.record("window-placement-unverified", [
                    "application": target.window.appName, "pid": target.window.pid,
                    "attempt": attempts[id, default: 0], "verification_only": !issueMoves,
                    "requested": rect(target.frame),
                    "destination": target.destination.map(rect) as Any? ?? NSNull(),
                    "observed": result.observed[id].map(rect) as Any? ?? NSNull(),
                    "remaining_ms": max(0, operation.deadline - ProcessInfo.processInfo.systemUptime) * 1000,
                ])
            }
        }
        return result
    }

    func focus(operation: AXOperation) throws -> AXWindowToken? {
        let system = AXUIElementCreateSystemWide()
        let value = try read(system, kAXFocusedUIElementAttribute, operation: operation)
        guard CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let element = value as! AXUIElement
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success else { return nil }
        return token(element, pid: pid)
    }
}

@MainActor
enum WindowAccess {
    static func windows(in regions: [CGRect]) async throws -> [ManagedWindow] {
        try await inspect(in: regions, requirements: regions.map { WindowRelocationRequirement(source: $0) }).windows
    }

    /// Fail only for unresolved windows needing a verified move. Optional layout
    /// memories may be omitted, never invented; readable siblings are retained.
    static func inspect(in regions: [CGRect], requirements: [WindowRelocationRequirement],
                        requiredWindows: [ManagedWindow] = []) async throws -> WindowInspection {
        try Task.checkCancellation()
        let snapshot = try visibleWindows()
        let visible = snapshot.windows
        let requiredPIDs = Set(requiredWindows.map(\.pid))
        let owners = Set(visible.filter { window in
            regions.contains { Geometry.containsCenter($0, window.frame) } ||
                requirements.contains { $0.requiresMove(window.frame) }
        }.map(\.pid))
        let requiredOwners = Set(visible.filter { window in
            requirements.contains { $0.requiresMove(window.frame) }
        }.map(\.pid)).union(requiredPIDs)
        // Snapshot Cocoa on MainActor. Only these values cross to the AX queue.
        let apps = NSWorkspace.shared.runningApplications.compactMap { app -> AXApplicationSnapshot? in
            let pid = app.processIdentifier
            guard pid != getpid(), pid != getppid(), app.activationPolicy == .regular,
                  (!app.isHidden && owners.contains(pid)) || requiredPIDs.contains(pid) else { return nil }
            return AXApplicationSnapshot(pid: pid, name: app.localizedName ?? "Application")
        }.sorted { requiredOwners.contains($0.pid) && !requiredOwners.contains($1.pid) }
        let operation = AXOperation(duration: 4, calls: 768)
        var policy = WindowPlacementPolicy(ids: apps.map { $0.pid }, start: ProcessInfo.processInfo.systemUptime,
                                           duration: 4, maximumAttempts: 3)
        var results: [pid_t: AXApplicationInspection] = [:]
        var terminal = Set<pid_t>()
        var round = 0
        while !policy.pending.isEmpty {
            var attempted = false
            for app in apps where policy.pending.contains(app.pid) && !terminal.contains(app.pid) {
                try Task.checkCancellation()
                guard policy.beginAttempt(app.pid, at: ProcessInfo.processInfo.systemUptime) else { continue }
                attempted = true
                let attempt = policy.attempts[app.pid, default: 1]
                do {
                    let remembered = requiredWindows.filter { $0.pid == app.pid }
                    let previous = results[app.pid]
                    let result = try await AXWindowExecutor.shared.run(operation) {
                        try $0.inspect(app, regions: regions, attempt: attempt,
                                       requiredWindows: remembered, excludedRegions: snapshot.menuBars,
                                       previous: previous, operation: operation)
                    }
                    results[app.pid] = result
                    let issues = result.requiredIssues(requirements: requirements,
                        visible: visible.filter { $0.pid == app.pid }, requiredWindows: remembered)
                    if issues.isEmpty { policy.accept(app.pid) }
                    else if !issues.contains(where: \.retryable) { terminal.insert(app.pid) }
                } catch is CancellationError { policy.cancel(); throw CancellationError() }
                catch { /* Retry only these unresolved applications. */ }
                // Optional restoration must not consume repeated AX attempts.
                if !requiredOwners.contains(app.pid), policy.pending.contains(app.pid) {
                    terminal.insert(app.pid)
                }
            }
            if !attempted || policy.pending.isEmpty || policy.pending.allSatisfy({ terminal.contains($0) }) { break }
            round += 1
            try await pause(until: operation.deadline, seconds: Double(round) * 0.12)
        }
        // Recheck ephemeral CG surfaces after AX. Never turn an IPC error into
        // proof of closure, and never discharge a remembered window by CG alone.
        let fresh = try visibleWindows().windows
        // An application that gains an affected window during inspection has no
        // checkpoint. Decline before setters rather than trusting the old list.
        let inspectedPIDs = Set(apps.map(\.pid))
        let appeared = NSWorkspace.shared.runningApplications.compactMap { app -> AXApplicationSnapshot? in
            let pid = app.processIdentifier
            guard pid != getpid(), pid != getppid(), !inspectedPIDs.contains(pid),
                  app.activationPolicy == .regular, !app.isHidden,
                  fresh.contains(where: { window in
                      window.pid == pid && requirements.contains { $0.requiresMove(window.frame) }
                  }) else { return nil }
            return AXApplicationSnapshot(pid: pid, name: app.localizedName ?? "Application")
        }
        let required = apps.filter { app in
            guard let result = results[app.pid] else {
                return requiredPIDs.contains(app.pid) || fresh.contains { window in
                    window.pid == app.pid && requirements.contains { $0.requiresMove(window.frame) }
                }
            }
            if result.hasChangedRequiredCandidates(from: visible.filter { $0.pid == app.pid },
                to: fresh.filter { $0.pid == app.pid }, requirements: requirements) { return true }
            return !result.requiredIssues(requirements: requirements,
                visible: fresh.filter { $0.pid == app.pid },
                requiredWindows: requiredWindows.filter { $0.pid == app.pid }).isEmpty
        } + appeared
        let skipped = apps.filter { results[$0.pid]?.issues.isEmpty != true }.map(\.name)
        let found = apps.flatMap { results[$0.pid]?.windows ?? [] }
        Diagnostics.record("window-inspection-result", ["applications": apps.count,
            "required_applications": requiredOwners.count, "windows": found.count,
            "unresolved_required": required.map(\.name),
            "skipped_optional": skipped.filter { name in !required.contains { $0.name == name } },
            "required_candidates": fresh.filter { window in requirements.contains { $0.requiresMove(window.frame) } }
                .map { ["pid": $0.pid, "window_id": $0.id,
                        "frame": [$0.frame.minX, $0.frame.minY, $0.frame.width, $0.frame.height]] as [String: Any] },
            "elapsed_ms": (ProcessInfo.processInfo.systemUptime - (operation.deadline - 4)) * 1000])
        guard required.isEmpty else {
            let disabled = required.filter { app in
                results[app.pid]?.issues.contains { issue in
                    if case AXReadFailure.response(.apiDisabled) = issue.error { return true }
                    return false
                } == true
            }
            let detail = disabled.isEmpty ? "" : " macOS denied Accessibility access to \(Set(disabled.map(\.name)).sorted().joined(separator: ", "))."
            throw SplitError("Cannot verify windows that need to move in \(Set(required.map(\.name)).sorted().joined(separator: ", ")).\(detail) Nothing was moved.")
        }
        return WindowInspection(windows: found, skippedApplications: skipped)
    }

    private static func visibleWindows() throws -> (windows: [VisibleWindow], menuBars: [CGRect]) {
        guard let records = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else {
            throw SplitError("Cannot inspect on-screen windows. Nothing was moved.")
        }
        let menuBars = NSScreen.screens.compactMap { screen -> CGRect? in
            let top = screen.frame.maxY - screen.visibleFrame.maxY
            guard top > 0 else { return nil }
            return cocoaRect(CGRect(x: screen.frame.minX, y: screen.visibleFrame.maxY,
                                    width: screen.frame.width, height: top))
        }
        return (VisibleWindow.candidates(records, menuBars: menuBars), menuBars)
    }

    static func same(_ a: ManagedWindow, _ b: ManagedWindow) -> Bool { a.token.id == b.token.id }

    static func applications(_ windows: [ManagedWindow]) -> String {
        Set(windows.map { $0.appName }).sorted().joined(separator: ", ")
    }

    static func apply(_ targets: [WindowPlacementTarget], timeout: Double = 2.4) async throws -> WindowPlacementResult {
        let operation = AXOperation(duration: timeout, calls: 512)
        var policy = WindowPlacementPolicy(ids: targets.map { $0.window.token.id },
            start: ProcessInfo.processInfo.systemUptime, duration: timeout)
        var result = WindowPlacementResult(pending: targets.map { $0.window })
        var previous: [UUID: CGRect] = [:]
        var round = 0
        while !policy.pending.isEmpty {
            try Task.checkCancellation()
            let running = Set(NSWorkspace.shared.runningApplications.map { $0.processIdentifier })
            for target in targets where policy.pending.contains(target.window.token.id) && !running.contains(target.window.pid) {
                policy.accept(target.window.token.id)
                result.closed.insert(target.window.token.id)
            }
            let pending = targets.filter {
                policy.beginAttempt($0.window.token.id, at: ProcessInfo.processInfo.systemUptime)
            }
            if pending.isEmpty { break }
            let attempts = policy.attempts
            let prior = previous
            let pass = try await AXWindowExecutor.shared.run(operation) {
                try $0.place(pending, previous: prior, attempts: attempts, operation: operation)
            }
            for id in pass.accepted.keys { policy.accept(id) }
            for id in pass.closed { policy.accept(id) }
            result.accepted.merge(pass.accepted) { _, next in next }
            result.constrained.formUnion(pass.constrained)
            result.closed.formUnion(pass.closed)
            // A failed read breaks stability; old geometry cannot license a size
            // exception after an unreadable pass.
            previous = pass.observed
            if policy.pending.isEmpty { break }
            round += 1
            // Fast healthy path has no delay. Pending windows get a settling
            // interval before each reissue rather than four immediate setters.
            try await pause(until: operation.deadline, seconds: min(0.48, 0.12 * pow(2, Double(round - 1))))
        }
        if !policy.pending.isEmpty, ProcessInfo.processInfo.systemUptime < operation.deadline {
            // The last asynchronous setter gets a settled readback too. This is
            // verification only and cannot replenish either retry or call budget.
            let pending = targets.filter { policy.pending.contains($0.window.token.id) }
            let prior = previous
            let attempts = policy.attempts
            let pass = try await AXWindowExecutor.shared.run(operation) {
                try $0.place(pending, previous: prior, attempts: attempts, operation: operation, issueMoves: false)
            }
            for id in pass.accepted.keys { policy.accept(id) }
            for id in pass.closed { policy.accept(id) }
            result.accepted.merge(pass.accepted) { _, next in next }
            result.constrained.formUnion(pass.constrained)
            result.closed.formUnion(pass.closed)
        }
        try Task.checkCancellation()
        result.pending = targets.filter { policy.pending.contains($0.window.token.id) }.map { $0.window }
        return result
    }

    static func place(_ windows: [ManagedWindow], from source: CGRect, into destination: CGRect) async throws -> WindowPlacementResult {
        try await apply(windows.map { WindowPlacementTarget(window: $0,
            frame: Geometry.fit($0.frame, from: source, to: destination), destination: destination) })
    }

    static func focus() async -> AXWindowToken? {
        let operation = AXOperation(duration: 0.02, calls: 1)
        return try? await AXWindowExecutor.shared.run(operation) { try $0.focus(operation: operation) }
    }

    private static func pause(until deadline: Double, seconds: Double) async throws {
        let remaining = min(seconds, deadline - ProcessInfo.processInfo.systemUptime)
        if remaining > 0 { try await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000)) }
        try Task.checkCancellation()
    }
}
