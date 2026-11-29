import Foundation

/// Cleanup obligations outlive failed/uncertain setter returns. No display APIs here.
/// The legacy selector is a process name, so this is a constrained source-set lease,
/// not a server-issued exact-window authorization token.
public struct LegacyBindingIdentity: Equatable {
    public let display: UInt32
    public let serial: UInt32
    public let window: UInt32
    public let pid: Int32

    public init(display: UInt32, serial: UInt32, window: UInt32, pid: Int32) {
        self.display = display; self.serial = serial; self.window = window; self.pid = pid
    }
}

public struct LegacyBindingObservation {
    public var identityMatches: Bool
    public var sourceIsExclusive: Bool
    public var independent: Bool?
    public var presentation: Bool?
    public var isDesktop: Bool

    public init(identityMatches: Bool, sourceIsExclusive: Bool, independent: Bool?,
                presentation: Bool?, isDesktop: Bool) {
        self.identityMatches = identityMatches; self.sourceIsExclusive = sourceIsExclusive
        self.independent = independent; self.presentation = presentation; self.isDesktop = isDesktop
    }

    public var bound: Bool {
        identityMatches && sourceIsExclusive && independent == true &&
            presentation == true && !isDesktop
    }
    public var restored: Bool {
        identityMatches && independent == false && presentation == false && isDesktop
    }
    public var relinquished: Bool {
        // Native mirroring need not expose the Dell as an independent NSScreen.
        identityMatches && independent == false && presentation == false
    }
}

public struct LegacyAttachmentState {
    public private(set) var identity: LegacyBindingIdentity?
    public private(set) var roleMayBeChanged = false
    public private(set) var presentationMayBeChanged = false
    public private(set) var nameMayBeChanged = false
    public private(set) var attachCompleted = false

    public init() {}

    public var cleanupPending: Bool {
        roleMayBeChanged || presentationMayBeChanged || nameMayBeChanged
    }

    public mutating func begin(_ next: LegacyBindingIdentity) throws {
        guard identity == nil, !cleanupPending else {
            throw SplitError("Release the previous legacy attachment before acquiring another.")
        }
        identity = next
        attachCompleted = false
    }

    public mutating func attemptingRole() { roleMayBeChanged = true }
    public mutating func attemptingName() { nameMayBeChanged = true }
    public mutating func attemptingPresentation() { presentationMayBeChanged = true }

    public mutating func confirmAttach(_ observed: LegacyBindingObservation) throws {
        guard identity != nil, roleMayBeChanged, nameMayBeChanged,
              presentationMayBeChanged, observed.bound else {
            throw SplitError("Legacy output and exclusive carrier state were not confirmed.")
        }
        attachCompleted = true
    }

    public func isBound(_ observed: LegacyBindingObservation) -> Bool {
        attachCompleted && identity != nil && observed.bound
    }

    public mutating func presentationDisabled(status: Int32, readback: Bool?) throws {
        attachCompleted = false
        guard status == 0, readback == false else {
            throw SplitError("Legacy presentation disable was not verified; cleanup remains pending.")
        }
        presentationMayBeChanged = false
    }

    public mutating func nameCleared() { nameMayBeChanged = false }

    public mutating func roleRestored(status: Int32, observed: LegacyBindingObservation) throws {
        guard !presentationMayBeChanged, !nameMayBeChanged,
              status == 0, observed.restored else {
            throw SplitError("Extended-display role was not restored; keep the carrier and retry release.")
        }
        roleMayBeChanged = false
    }

    public mutating func finishRelease(_ observed: LegacyBindingObservation) throws {
        guard !cleanupPending, observed.restored else {
            throw SplitError("Legacy attachment cleanup is incomplete.")
        }
        identity = nil
        attachCompleted = false
    }

    public mutating func finishExternalRelease(_ observed: LegacyBindingObservation) throws {
        guard observed.relinquished else {
            throw SplitError("External output handoff is not verified; cleanup remains pending.")
        }
        roleMayBeChanged = false; presentationMayBeChanged = false; nameMayBeChanged = false
        identity = nil; attachCompleted = false
    }

    public mutating func destinationRemoved(_ removedDisplay: UInt32) throws {
        guard let identity, identity.display == removedDisplay else {
            throw SplitError("Removal event does not match the owned destination.")
        }
        // Only a CG remove callback from this live session, never merely missing
        // from desktop enumeration (an output-only display is absent there too).
        roleMayBeChanged = false; presentationMayBeChanged = false; nameMayBeChanged = false
        self.identity = nil; attachCompleted = false
    }
}
