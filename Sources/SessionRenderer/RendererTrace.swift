import os

enum RendererTrace {
    static let logger = Logger(subsystem: "local.dellquicksplit.legacy-session", category: "renderer")
    static let signposter = OSSignposter(logger: logger)

    static func begin(_ name: StaticString) -> OSSignpostIntervalState {
        signposter.beginInterval(name, id: signposter.makeSignpostID())
    }
    static func end(_ name: StaticString, _ state: OSSignpostIntervalState) {
        signposter.endInterval(name, state)
    }
}
