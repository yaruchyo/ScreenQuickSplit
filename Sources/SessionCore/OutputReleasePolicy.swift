import Foundation

/// One routing decision shared by ordinary release and retries. Native observations
/// remain the adapter's responsibility; these decisions never perform effects.
public enum OutputReleasePolicy {
    public enum Action: Equatable { case remove, detach, relinquish, none }

    public static func action(removed: Bool, context: OutputCleanupContext,
                              externalChange: Bool, cleanupPending: Bool, bound: Bool) -> Action {
        if removed { return .remove }
        guard cleanupPending || bound else { return .none }
        if context == .preserveNative { return .relinquish }
        if context == .owned { return .detach }
        return externalChange ? .relinquish : .detach
    }

    public static func canRestore(removed: Bool, context: OutputCleanupContext,
                                  externalChange: Bool, cleanupPending: Bool,
                                  inverseFailed: Bool, physicalStateUnchanged: Bool) -> Bool {
        !removed && context != .preserveNative && !externalChange &&
            !cleanupPending && !inverseFailed && physicalStateUnchanged
    }
}
