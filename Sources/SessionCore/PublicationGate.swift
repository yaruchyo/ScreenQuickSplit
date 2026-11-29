import Foundation

/// Main-actor lease shared by the backend and its capture callbacks. Revocation
/// is synchronous; a suspended start can never reopen an invalidated generation.
@MainActor
public final class PublicationGate {
    public struct Lease: Equatable, Sendable {
        fileprivate let epoch: UInt64
    }
    private var epoch: UInt64 = 0
    public private(set) var lease: Lease?

    public init() {}

    @discardableResult public func open() -> Lease {
        epoch &+= 1
        let next = Lease(epoch: epoch)
        lease = next
        return next
    }

    public func invalidate() { lease = nil }
    public func permits(_ candidate: Lease) -> Bool { lease == candidate }
    public func require(_ candidate: Lease) throws {
        try Task.checkCancellation()
        guard permits(candidate) else { throw SplitError("Composition publication was invalidated.") }
    }
}
