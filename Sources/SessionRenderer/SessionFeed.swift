import AppKit
import ScreenCaptureKit
import CoreMedia
import CoreVideo
import SessionCore

/// Capture ownership and IOSurface lifetime are main-actor confined. SCK sample
/// delivery is explicitly on .main; delegate errors hop to the same executor.
@MainActor
final class SessionFeed: NSObject, SCStreamOutput, SCStreamDelegate {
    let id: CGDirectDisplayID
    let width: Int
    let layer = CALayer()
    private let ownership = StreamOwnership<SCStream>()
    private var stream: SCStream? { ownership.resource }
    private var retained: CVPixelBuffer?
    private var accepting = false
    private let publication: PublicationGate
    private let lease: PublicationGate.Lease
    private let firstFrame = FirstFrameSignal()
    private(set) var frames = 0
    private(set) var lastFrame = 0.0
    private(set) var failed = false
    var onFailure: (() -> Void)?
    var ownsStream: Bool { stream != nil }

    init(id: CGDirectDisplayID, width: Int, publication: PublicationGate, lease: PublicationGate.Lease) {
        self.id = id; self.width = width; self.publication = publication; self.lease = lease
        super.init()
        layer.contentsGravity = .resize
        layer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    }

    func start(content: SCShareableContent, excluding carrier: CGWindowID) async throws {
        try publication.require(lease)
        guard stream == nil,
              let display = content.displays.first(where: { $0.displayID == id }) else {
            throw SplitError("The retained source is not yet capturable.")
        }
        let interval = RendererTrace.begin("FirstCompleteFrame")
        defer { RendererTrace.end("FirstCompleteFrame", interval) }
        let config = SCStreamConfiguration()
        config.width = width; config.height = 1440
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        config.queueDepth = 3; config.showsCursor = true; config.capturesAudio = false
        config.pixelFormat = kCVPixelFormatType_32BGRA
        let filter = SCContentFilter(display: display,
            excludingWindows: content.windows.filter { $0.windowID == carrier })
        let next = SCStream(filter: filter, configuration: config, delegate: self)
        try next.addStreamOutput(self, type: .screen, sampleHandlerQueue: .main)
        // Own before awaiting: failure/cancellation does not imply stop completed.
        try ownership.acquire(next); accepting = true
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
        guard self.stream === stream,
              type == .screen, sample.isValid,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]], let raw = attachments.first?[.status] as? Int,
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
        switch status {
        case .idle:
            // Unchanged content is healthy. Do not invent an age-based watchdog
            // or satisfy first-frame readiness without a complete image.
            return
        case .complete:
            break
        case .stopped:
            return
        case .blank, .suspended:
            fail(SplitError("Screen capture source became unavailable."))
            return
        case .started:
            return
        @unknown default:
            fail(SplitError("Screen capture returned an unknown frame status."))
            return
        }
        guard let pixel = CMSampleBufferGetImageBuffer(sample),
              CVPixelBufferGetWidth(pixel) == width, CVPixelBufferGetHeight(pixel) == 1440,
              let surface = CVPixelBufferGetIOSurface(pixel)?.takeUnretainedValue() else { return }
        // Gate immediately before publication, not merely in the controller after
        // this callback has already touched a potentially visible layer.
        guard publication.permits(lease) else { return }
        retained = pixel
        layer.contents = surface
        frames += 1
        lastFrame = ProcessInfo.processInfo.systemUptime
        firstFrame.finish(.success(()))
    }

    private func fail(_ error: Error) {
        guard !failed else { return }
        failed = true; accepting = false
        firstFrame.finish(.failure(error))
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
