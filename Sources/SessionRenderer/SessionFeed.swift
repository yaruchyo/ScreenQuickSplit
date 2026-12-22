import AppKit
import ScreenCaptureKit
import CoreMedia
import CoreVideo
import VideoToolbox
import SessionCore

/// Capture ownership and IOSurface lifetime are main-actor confined. SCK sample
/// delivery is explicitly on .main; delegate errors hop to the same executor.
@MainActor
final class SessionFeed: NSObject, SCStreamOutput, SCStreamDelegate {
    let id: CGDirectDisplayID
    let width: Int
    let height: Int
    let refreshRate: SessionRefreshRate
    let layer = CALayer()
    private let ownership = StreamOwnership<SCStream>()
    private var stream: SCStream? { ownership.resource }
    private var retained: CVPixelBuffer?
    private var accepting = false
    private let publication: PublicationGate
    private let lease: PublicationGate.Lease
    private let firstFrame = FirstFrameSignal()
    private var timing = CaptureTiming()
    private var trace: [[Double]] = []
    private var timingStarted = 0.0
    // SCK displayTime is mach absolute time. Use the same clock for callbacks;
    // these observations end at layer assignment, not physical scanout.
    private static let secondsPerTick: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom) / 1_000_000_000
    }()
    private static func timestamp() -> Double { Double(mach_absolute_time()) * secondsPerTick }
    private(set) var frames = 0
    private(set) var lastFrame = 0.0
    private(set) var failed = false
    var onFailure: (() -> Void)?
    var ownsStream: Bool { stream != nil }

    init(id: CGDirectDisplayID, width: Int, height: Int,
         refreshRate: SessionRefreshRate, publication: PublicationGate, lease: PublicationGate.Lease) {
        self.id = id; self.width = width; self.height = height; self.refreshRate = refreshRate
        self.publication = publication; self.lease = lease
        super.init()
        layer.isOpaque = true
        layer.contentsGravity = .resize
        layer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    }

    var carrierIsClear: (() -> Bool)?
    var onIsolationLoss: (() -> Void)?

    func start(content: SCShareableContent, excluding carrier: CGWindowID) async throws {
        try publication.require(lease)
        guard stream == nil,
              let display = content.displays.first(where: { $0.displayID == id }) else {
            throw SplitError("The retained source is not yet capturable.")
        }
        let interval = RendererTrace.begin("FirstCompleteFrame")
        defer { RendererTrace.end("FirstCompleteFrame", interval) }
        let config = SCStreamConfiguration()
        config.width = width; config.height = height
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(refreshRate.rawValue))
        config.queueDepth = 3; config.showsCursor = true; config.capturesAudio = false
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.captureResolution = .nominal
        if #available(macOS 15, *) { config.captureDynamicRange = .SDR }
        let filter = SCContentFilter(display: display,
            excludingWindows: carrierIsClear == nil ? content.windows.filter { $0.windowID == carrier } : [])
        let next = SCStream(filter: filter, configuration: config, delegate: self)
        try next.addStreamOutput(self, type: .screen, sampleHandlerQueue: .main)
        // Own before awaiting: failure/cancellation does not imply stop completed.
        try ownership.acquire(next); accepting = true
        timingStarted = Self.timestamp()
        try await next.startCapture()
        try publication.require(lease)
        try await firstFrame.wait()
        try publication.require(lease)
        guard frames > 0, !failed else { throw SplitError("Source capture stopped before publication.") }
    }

    func invalidate() {
        accepting = false
        firstFrame.finish(.failure(CancellationError()))
    }

    func stop(preservingImage: Bool = false) async throws {
        accepting = false
        reportTiming(at: Self.timestamp(), finishing: true)
        firstFrame.finish(.failure(CancellationError()))
        if stream != nil {
            let interval = RendererTrace.begin("StopCapture")
            defer { RendererTrace.end("StopCapture", interval) }
            try await ownership.retire { try await $0.stopCapture() }
        }
        if !preservingImage { retained = nil; layer.contents = nil }
    }

    nonisolated func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer,
                            of type: SCStreamOutputType) {
        // The configured sampleHandlerQueue guarantees this executor, avoiding
        // unbounded per-frame Tasks and keeping the pixel buffer alive inline.
        MainActor.assumeIsolated { consume(stream, sample: sample, type: type) }
    }

    private func consume(_ stream: SCStream, sample: CMSampleBuffer, type: SCStreamOutputType) {
        let received = Self.timestamp()
        guard self.stream === stream,
              type == .screen, sample.isValid,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false),
              let info = (attachments as NSArray).firstObject as? NSDictionary,
              let raw = info[SCStreamFrameInfo.status.rawValue] as? Int,
              let status = SCFrameStatus(rawValue: raw) else { return }
        if status == .stopped {
            // Retirement evidence is independent of permission to publish pixels.
            // Old-generation callbacks must release ownership, never unhide output.
            ownership.didTerminate(stream)
            if accepting && publication.permits(lease) {
                fail(SplitError("Screen capture reported a stopped source."))
            }
            return
        }
        guard accepting, publication.permits(lease) else { return }
        if let carrierIsClear, !carrierIsClear() {
            if let onIsolationLoss { onIsolationLoss() }
            else { fail(SplitError("The output carrier is no longer isolated from capture.")) }
            return
        }
        switch status {
        case .idle:
            // Unchanged content is healthy. Do not invent an age-based watchdog
            // or satisfy first-frame readiness without a complete image.
            timing.recordIdle()
            reportTiming(at: received)
            return
        case .complete:
            break
        case .stopped:
            return
        case .blank, .suspended:
            fail(SplitError("Screen capture source became unavailable (status \(raw))."))
            return
        case .started:
            return
        @unknown default:
            fail(SplitError("Screen capture returned an unknown frame status."))
            return
        }
        guard let pixel = CMSampleBufferGetImageBuffer(sample),
              CVPixelBufferGetWidth(pixel) == width, CVPixelBufferGetHeight(pixel) == height,
              let surface = CVPixelBufferGetIOSurface(pixel)?.takeUnretainedValue() else { return }
        // Gate immediately before publication, not merely in the controller after
        // this callback has already touched a potentially visible layer.
        guard publication.permits(lease) else { return }
        let assigning = Diagnostics.traceFrames ? Self.timestamp() : 0
        retained = pixel
        // Let VideoToolbox carry the buffer's color space into Core Animation.
        // Direct surface commits can reparse the entire ICC profile on every frame.
        var image: CGImage?
        let result = VTCreateCGImageFromCVPixelBuffer(pixel, options: nil, imageOut: &image)
        let converted = Diagnostics.traceFrames ? Self.timestamp() : 0
        if result == noErr, let image {
            layer.contents = image
        } else {
            layer.contents = surface
        }
        if layer.superlayer != nil { CATransaction.flush() }
        let submitted = Self.timestamp()
        let displayed = (info[SCStreamFrameInfo.displayTime.rawValue] as? NSNumber).map {
            $0.doubleValue * Self.secondsPerTick
        }
        frames += 1
        if Diagnostics.traceFrames {
            // Log only numeric buffer identity and timing, never retain the surface.
            let damage = Self.damageSummary(info[SCStreamFrameInfo.dirtyRects.rawValue])
            trace.append([displayed ?? 0, received, assigning, submitted, converted,
                          Double(IOSurfaceGetID(surface)), Double(IOSurfaceGetSeed(surface)),
                          result == noErr && image != nil ? 1 : 0, damage.count, damage.area])
            if trace.count >= 60 { flushTrace() }
        }
        timing.recordFrame(displayedAt: displayed, receivedAt: received, submittedAt: submitted)
        lastFrame = ProcessInfo.processInfo.systemUptime
        firstFrame.finish(.success(()))
        reportTiming(at: submitted)
    }

    // Only numbers go to the bounded diagnostics queue. Never retain a capture buffer.
    private static func damageSummary(_ raw: Any?) -> (count: Double, area: Double) {
        guard let raw else { return (-1, 0) }
        guard let rects = raw as? [NSDictionary] else { return (-2, 0) }
        var area = 0.0
        for value in rects {
            guard let rect = CGRect(dictionaryRepresentation: value as CFDictionary),
                  rect.width.isFinite, rect.height.isFinite else { return (-2, 0) }
            if !rect.isEmpty { area += rect.width * rect.height }
        }
        return (Double(rects.count), area)
    }

    private func flushTrace() {
        guard !trace.isEmpty else { return }
        Diagnostics.record("frame-trace", ["display_id": id, "width": width, "height": height,
            "first_frame": frames + 1 - trace.count, "anchor": Self.timestamp(),
            "unix": Date().timeIntervalSince1970, "samples": trace])
        trace = []
    }

    /// Aggregate at most once per five seconds per stream (plus its final partial
    /// interval). Formatting/writes use the existing bounded diagnostics queue.
    private func reportTiming(at now: Double, finishing: Bool = false) {
        guard timingStarted > 0, now > timingStarted,
              finishing || now - timingStarted >= 5 else { return }
        if Diagnostics.traceFrames { flushTrace() }
        if timing.completeFrames > 0 || timing.idleCallbacks > 0 {
            let duration = now - timingStarted
            Diagnostics.record("capture-timing", ["display_id": id, "configured_hz": refreshRate.rawValue,
                "width": width, "height": height,
                "interval_seconds": duration, "complete_frames": timing.completeFrames,
                "idle_callbacks": timing.idleCallbacks,
                "complete_frames_per_second": Double(timing.completeFrames) / duration,
                "source_timestamp_samples": timing.sourceTimestampSamples,
                "source_to_layer_mean_ms": timing.sourceTimestampSamples > 0
                    ? timing.sourceToLayerTotal * 1000 / Double(timing.sourceTimestampSamples) : NSNull(),
                "source_to_layer_maximum_ms": timing.sourceTimestampSamples > 0
                    ? timing.sourceToLayerMaximum * 1000 : NSNull(),
                "callback_mean_ms": timing.completeFrames > 0
                    ? timing.callbackTotal * 1000 / Double(timing.completeFrames) : NSNull(),
                "callback_maximum_ms": timing.callbackMaximum * 1000,
                "maximum_complete_callback_gap_ms": timing.maximumCallbackGap * 1000,
                "includes_idle_time": true, "measurement_end": "layer-assignment",
                "physical_output_verified": false])
        }
        timing.resetInterval()
        timingStarted = finishing ? 0 : now
    }

    private func fail(_ error: Error) {
        guard !failed else { return }
        failed = true; accepting = false
        firstFrame.finish(.failure(error))
        Diagnostics.record("capture-feed-failed", ["display_id": id, "width": width,
            "reason": error.localizedDescription])
        RendererTrace.logger.error("Capture failed for source \(self.id) at width \(self.width)")
        onFailure?()
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in
            guard self.stream === stream else { return }
            self.ownership.didTerminate(stream)
            self.fail(error)
        }
    }
}
