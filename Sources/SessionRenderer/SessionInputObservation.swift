import AppKit

/// Bounded samples, never input changes. AX queue delay is included in the
/// completed-focus gap; skipped/in-flight samples are explicitly unknown.
@MainActor
final class SessionInputObservation {
    private var baselinePointer: CGPoint?
    private var baselineFocus: AXWindowToken?
    private var timer: Timer?
    private var focusTask: Task<Void, Never>?
    private var generation: UInt64 = 0
    private var observing = false
    private var samples = 0
    private var focusSamples = 0
    private var unknown = 0
    private var pointerChanged = false
    private var focusChanged = false
    private var lastSample = 0.0
    private var lastFocus = 0.0
    private var maximumGap = 0.0
    private var maximumFocusGap = 0.0

    func start() {
        timer?.invalidate()
        focusTask?.cancel()
        generation &+= 1
        observing = true
        baselinePointer = CGEvent(source: nil)?.location
        baselineFocus = nil
        samples = 0; focusSamples = 0; unknown = 0
        pointerChanged = false; focusChanged = false; maximumGap = 0; maximumFocusGap = 0
        lastSample = ProcessInfo.processInfo.systemUptime
        lastFocus = lastSample
        sample()
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            // Foundation invokes this timer on the main run loop. No unbounded
            // per-tick Tasks; sample admits at most one outstanding AX request.
            MainActor.assumeIsolated { self?.sample() }
        }
    }

    func sample() {
        guard observing else { return }
        let time = ProcessInfo.processInfo.systemUptime
        maximumGap = max(maximumGap, time - lastSample)
        lastSample = time
        samples += 1
        if let first = baselinePointer, let current = CGEvent(source: nil)?.location {
            if hypot(first.x - current.x, first.y - current.y) > 0.5 { pointerChanged = true }
        } else { unknown += 1 }
        guard focusTask == nil else { unknown += 1; return }
        let requestGeneration = generation
        focusTask = Task { [weak self] in
            let current = await WindowAccess.focus()
            guard let self else { return }
            // Keep the task slot occupied until the queue returns even if start
            // or finish invalidated this generation. Late results do not mutate
            // either generation's baseline or metrics.
            self.focusTask = nil
            guard self.observing, self.generation == requestGeneration, !Task.isCancelled else { return }
            let now = ProcessInfo.processInfo.systemUptime
            self.maximumFocusGap = max(self.maximumFocusGap, now - self.lastFocus)
            self.lastFocus = now
            self.focusSamples += 1
            if let first = self.baselineFocus, let current {
                if first.id != current.id { self.focusChanged = true }
            } else if let current {
                // This is a delayed baseline, not evidence about the interval
                // between start() and the first completed asynchronous read.
                self.baselineFocus = current
                self.unknown += 1
            } else { self.unknown += 1 }
        }
    }

    func finish() -> [String: Any] {
        sample()
        let now = ProcessInfo.processInfo.systemUptime
        maximumFocusGap = max(maximumFocusGap, now - lastFocus)
        if focusTask != nil { unknown += 1 }
        observing = false
        generation &+= 1
        focusTask?.cancel()
        timer?.invalidate(); timer = nil
        return ["samples": samples, "focus_samples": focusSamples, "unknown_samples": unknown,
                "pointer_changed": pointerChanged, "keyboard_focus_changed": focusChanged,
                "maximum_sample_gap_ms": maximumGap * 1000,
                "maximum_focus_sample_gap_ms": maximumFocusGap * 1000,
                "continuous_observation": false, "focus_baseline_asynchronous": true,
                "changes_attributed_to_application": false,
                "synthetic_input_events": 0, "pointer_warps": 0, "activation_calls": 0]
    }
}
