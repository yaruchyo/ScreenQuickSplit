import AppKit
import ApplicationServices
import SessionCore

/// Geometry and identity only: never window titles or document contents.
struct VisibleWindow: Sendable {
    let id: CGWindowID
    let pid: pid_t
    let frame: CGRect

    static func candidates(_ records: [[String: Any]], menuBars: [CGRect]) -> [Self] {
        records.compactMap { info in
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let id = info[kCGWindowNumber as String] as? CGWindowID,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  frame.origin.x.isFinite, frame.origin.y.isFinite,
                  frame.width.isFinite, frame.height.isFinite, frame.width > 0, frame.height > 0,
                  // Some applications own layer-zero menu-bar surfaces. Location
                  // in the actual system-reserved area, not app name or a height
                  // threshold, distinguishes these from workspace content.
                  !menuBars.contains(where: { Geometry.contained(frame, in: $0, tolerance: 0) }) else { return nil }
            return Self(id: id, pid: pid, frame: frame)
        }
    }
}

struct AXWindowReadIssue: Sendable {
    let token: AXWindowToken?
    let frame: CGRect?
    let error: Error

    var retryable: Bool {
        if case AXReadFailure.response(let code) = error {
            return code == .cannotComplete || code == .invalidUIElement
        }
        return true
    }
}

struct AXApplicationInspection: Sendable {
    var windows: [ManagedWindow] = []
    var issues: [AXWindowReadIssue] = []
    var listedTokens: Set<UUID>?

    func requiredIssues(requirements: [WindowRelocationRequirement], visible: [VisibleWindow],
                        requiredWindows: [ManagedWindow]) -> [AXWindowReadIssue] {
        let remembered = requiredWindows.filter { window in listedTokens.map { $0.contains(window.token.id) } ?? true }
        return issues.filter { issue in
            // Remembered Private windows remain mandatory even when not on-screen.
            if let token = issue.token {
                if remembered.contains(where: { $0.token.id == token.id }) { return true }
            } else if !remembered.isEmpty { return true }
            guard visible.contains(where: { window in requirements.contains { $0.requiresMove(window.frame) } }) else {
                return false
            }
            if let frame = issue.frame {
                return requirements.contains { $0.requiresMove(frame) }
            }
            // A failed AX read alone proves neither closure nor location. A fresh
            // CG snapshot can remove a vanished on-screen candidate, but cannot
            // discharge a remembered Private-window obligation.
            return true
        }
    }

    /// A fallback based on geometry is valid only for the windows that were
    /// present when inspection began. Newly overlapping or changed candidates
    /// need another user request, rather than trusting an earlier safe frame.
    func hasChangedRequiredCandidates(from initial: [VisibleWindow], to fresh: [VisibleWindow],
                                      requirements: [WindowRelocationRequirement]) -> Bool {
        guard !issues.isEmpty else { return false }
        return fresh.contains { window in
            requirements.contains { $0.requiresMove(window.frame) } &&
                !initial.contains { $0.id == window.id && $0.pid == window.pid && $0.frame == window.frame }
        }
    }
}

/// The same reader is used by the bounded AX executor and hardware-free tests.
/// Each element has an independent outcome, so a bad sibling cannot discard
/// readable windows. No AX messaging or token interning occurs outside the caller.
enum AXWindowReader {
    static func inspect(elements: [AXUIElement], regions: [CGRect], requiredWindows: [ManagedWindow],
                        excludedRegions: [CGRect] = [],
                        previous: AXApplicationInspection?,
                        read: (AXUIElement, String) throws -> CFTypeRef,
                        makeWindow: (AXUIElement, CGRect, Bool) -> ManagedWindow,
                        token: (AXUIElement) -> AXWindowToken,
                        failed: (Error) -> Void) throws -> AXApplicationInspection {
        // Hold the interned tokens strongly while processing this snapshot.
        let entries = elements.map { ($0, token($0)) }
        let listed = Set(entries.map { $0.1.id })
        var result = AXApplicationInspection(
            windows: previous?.windows.filter { listed.contains($0.token.id) } ?? [], listedTokens: listed)
        let accepted = Set(result.windows.map { $0.token.id })
        for (element, identity) in entries {
            if accepted.contains(identity.id) { continue }
            var rect: CGRect?
            do {
                let managed = try AXWindowClassification.isManaged { key in
                    guard let value = try read(element, key) as? String else { throw AXReadFailure.malformed }
                    return value
                }
                guard managed else { continue }
                guard let minimized = try read(element, kAXMinimizedAttribute) as? Bool else {
                    throw AXReadFailure.malformed
                }
                if minimized { continue }
                let frame = try frame(element, read: read)
                rect = frame
                let remembered = requiredWindows.contains { $0.token.id == identity.id }
                if !remembered, excludedRegions.contains(where: { Geometry.contained(frame, in: $0, tolerance: 0) }) {
                    continue
                }
                guard remembered || regions.contains(where: { Geometry.containsCenter($0, frame) }) else { continue }
                let fullScreen: Bool
                do {
                    guard let value = try read(element, "AXFullScreen") as? Bool else { throw AXReadFailure.malformed }
                    fullScreen = value
                } catch AXReadFailure.response(let error) where error == .attributeUnsupported || error == .noValue {
                    fullScreen = false
                }
                result.windows.append(makeWindow(element, frame, fullScreen))
            } catch is CancellationError { throw CancellationError() }
            catch {
                failed(error)
                // Classification/minimized reads can fail on an unrelated window.
                // Read geometry only to scope the failure, never to invent an AX
                // role or license a move. This shares the operation's call budget.
                if rect == nil {
                    do { rect = try frame(element, read: read) }
                    catch is CancellationError { throw CancellationError() }
                    catch { /* Unknown location remains conservative. */ }
                }
                if let rect, !requiredWindows.contains(where: { $0.token.id == identity.id }),
                   excludedRegions.contains(where: { Geometry.contained(rect, in: $0, tolerance: 0) }) { continue }
                result.issues.append(AXWindowReadIssue(token: identity, frame: rect, error: error))
            }
        }
        return result
    }

    static func frame(_ element: AXUIElement,
                      read: (AXUIElement, String) throws -> CFTypeRef) throws -> CGRect {
        let p = try read(element, kAXPositionAttribute)
        let s = try read(element, kAXSizeAttribute)
        guard CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else {
            throw AXReadFailure.malformed
        }
        var position = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &position),
              AXValueGetValue(s as! AXValue, .cgSize, &size),
              position.x.isFinite, position.y.isFinite, size.width.isFinite, size.height.isFinite,
              size.width > 0, size.height > 0 else { throw AXReadFailure.malformed }
        return CGRect(origin: position, size: size)
    }
}
