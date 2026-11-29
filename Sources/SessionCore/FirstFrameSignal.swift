import Foundation

/// One complete-frame result. Timeout, cancellation and capture failure all race
/// through finish on the same actor; the continuation is resumed exactly once.
@MainActor
public final class FirstFrameSignal {
    private var result: Result<Void, Error>?
    private var continuation: CheckedContinuation<Void, Error>?
    private var timeoutTask: Task<Void, Never>?

    public init() {}

    public func wait(timeoutNanoseconds: UInt64 = 3_000_000_000) async throws {
        try Task.checkCancellation()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { pending in
                if let result { pending.resume(with: result); return }
                guard continuation == nil else {
                    pending.resume(throwing: SplitError("First-frame wait already installed.")); return
                }
                continuation = pending
                timeoutTask = Task { [weak self] in
                    do { try await Task.sleep(nanoseconds: timeoutNanoseconds) }
                    catch { return }
                    self?.finish(.failure(SplitError("Fresh correctly sized source frames did not arrive.")))
                }
            }
            try Task.checkCancellation()
        } onCancel: {
            Task { @MainActor in self.finish(.failure(CancellationError())) }
        }
    }

    public func finish(_ result: Result<Void, Error>) {
        guard self.result == nil else { return }
        self.result = result
        timeoutTask?.cancel(); timeoutTask = nil
        let pending = continuation; continuation = nil
        pending?.resume(with: result)
    }
}
