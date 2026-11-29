import Foundation

/// Mirror changes can temporarily restore old global positions at the old width.
/// Ownership must hold at every commit, but carrier geometry is meaningful only
/// after the complete mode/origin/mirror sequence, not at those intermediate states.
public enum SessionTopologySequence {
    public enum Step: Equatable { case unmirror, modesAndOrigins, mirror }

    public static func run(unmirror: Bool, mirror: Bool,
                    checkOwnership: () throws -> Void,
                    commit: (Step) throws -> Void,
                    settleCarrier: () throws -> Void) throws {
        try checkOwnership()
        if unmirror {
            try commit(.unmirror)
            try checkOwnership()
        }
        try commit(.modesAndOrigins)
        try checkOwnership()
        if mirror {
            try commit(.mirror)
            try checkOwnership()
        }
        try settleCarrier()
    }
}
