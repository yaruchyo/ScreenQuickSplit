import Foundation

/// A stop error is not proof that a capture resource has retired. This owner
/// keeps the exact resource until a successful stop or terminal delegate event.
@MainActor
public final class StreamOwnership<Resource: AnyObject> {
    public private(set) var resource: Resource?
    private var terminal = false

    public init() {}

    public func acquire(_ resource: Resource) throws {
        guard self.resource == nil else { throw SplitError("Capture resource is already owned.") }
        self.resource = resource
        terminal = false
    }

    public func didTerminate(_ resource: Resource) {
        guard self.resource === resource else { return }
        terminal = true
    }

    public func retire(stop: (Resource) async throws -> Void) async throws {
        guard let current = resource else { return }
        if !terminal {
            do { try await stop(current) }
            catch { if !terminal { throw error } }
        }
        resource = nil
    }
}
