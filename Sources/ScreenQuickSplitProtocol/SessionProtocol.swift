import Foundation

public enum ProductIdentity {
    public static let name = "Screen Quick Split"
    public static let bundleName = "Screen Quick Split.app"
    public static let presentationName = "Screen Quick Split Presentation"
    public static let privateName = "Screen Quick Split Private"
    public static let version = "0.5.10"
    public static let build = "16"
    public static let applicationID = "local.screenquicksplit.app"
    public static let helperName = "ScreenQuickSplitHelper"
    public static let helperDisplayName = "Screen Quick Split Helper"
    public static let helperBundleName = "Screen Quick Split Helper.app"
    public static let helperID = "local.screenquicksplit.helper"
}

public enum SessionCommand: String, Codable, Sendable {
    case status, permissions, prepare, split, full, release, quit
    case configureDisplay = "configure-display", restoreDisplay = "restore-display"

    public var timeout: TimeInterval {
        switch self {
        case .configureDisplay, .restoreDisplay: return 180
        case .prepare, .permissions, .release, .quit: return 45
        default: return 15
        }
    }
}

public struct SessionRequest: Codable, Equatable, Sendable {
    public let id: Int
    public let command: SessionCommand
    public let displayID: UInt32?
    public let split: SplitConfiguration?
    enum CodingKeys: String, CodingKey { case id, command; case displayID = "display_id"; case split }

    public init(id: Int, command: SessionCommand, displayID: UInt32? = nil, split: SplitConfiguration? = nil) {
        self.id = id; self.command = command; self.displayID = displayID; self.split = split
    }

    public func frame() throws -> Data {
        var data = try JSONEncoder().encode(self)
        data.append(10)
        return data
    }

    public static func decode(_ data: Data) throws -> Self {
        guard data.count <= 8192 else { throw ProtocolFailure.oversizedFrame }
        let value = try JSONDecoder().decode(Self.self, from: data)
        guard value.id > 0,
              ![SessionCommand.prepare, .configureDisplay].contains(value.command) || (value.displayID ?? 0) > 0 else {
            throw ProtocolFailure.invalidEnvelope
        }
        return value
    }
}

public struct Monitor: Codable, Equatable, Identifiable, Sendable {
    public let id: UInt32
    public let serial: UInt32
    public let name: String?
    public let width: Int?
    public let height: Int?
    public let vendor: UInt32?
    public let product: UInt32?
    public let outputEligible: Bool?
    enum CodingKeys: String, CodingKey {
        case id, serial, name, width, height, vendor, product
        case outputEligible = "output_eligible"
    }
    public init(id: UInt32, serial: UInt32, name: String? = nil, width: Int? = nil, height: Int? = nil,
                vendor: UInt32? = nil, product: UInt32? = nil, outputEligible: Bool? = nil) {
        self.id = id; self.serial = serial; self.name = name; self.width = width; self.height = height
        self.vendor = vendor; self.product = product; self.outputEligible = outputEligible
    }
    public var label: String {
        let display = name ?? "Display"
        let dims = width.flatMap { w in height.map { h in " · \(w)×\(h)" } } ?? ""
        return "\(display)\(dims) · \(serial)"
    }
}

public struct DisplaySetupStatus: Codable, Equatable, Sendable {
    public let canRestore: Bool
    public let phase: String
    public let message: String
    enum CodingKeys: String, CodingKey {
        case phase, message
        case canRestore = "can_restore"
    }
    public init(canRestore: Bool, phase: String, message: String) {
        self.canRestore = canRestore; self.phase = phase; self.message = message
    }
}

public struct SplitConfiguration: Codable, Equatable, Sendable {
    public let numerator: Int
    public let denominator: Int

    public init(numerator: Int, denominator: Int) {
        precondition(numerator > 0 && denominator <= 1_000_000 && numerator < denominator)
        self.numerator = numerator; self.denominator = denominator
    }

    private enum CodingKeys: String, CodingKey { case numerator, denominator }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let n = try values.decode(Int.self, forKey: .numerator)
        let d = try values.decode(Int.self, forKey: .denominator)
        guard n > 0, n < d, d <= 1_000_000 else { throw ProtocolFailure.invalidEnvelope }
        self.init(numerator: n, denominator: d)
    }

    public var fraction: Double { Double(numerator) / Double(denominator) }

    public static func custom(fraction: Double) -> Self {
        let value = fraction.isFinite ? min(0.95, max(0.05, fraction)) : Self.default.fraction
        return Self(numerator: Int((value * 10_000).rounded()), denominator: 10_000)
    }

    public func matches(_ other: Self, totalWidth: Int) -> Bool {
        presentationWidth(totalWidth: totalWidth) == other.presentationWidth(totalWidth: totalWidth)
    }

    public static let fiftyFifty = SplitConfiguration(numerator: 1, denominator: 2)
    public static let seventyFourTwentySix = SplitConfiguration(numerator: 32, denominator: 43)
    public static let ninetyTen = SplitConfiguration(numerator: 9, denominator: 10)
    public static let `default` = seventyFourTwentySix

    public func presentationWidth(totalWidth: Int) -> Int {
        Int((Double(totalWidth) * Double(numerator) / Double(denominator)).rounded())
    }

    public func privateWidth(totalWidth: Int) -> Int {
        totalWidth - presentationWidth(totalWidth: totalWidth)
    }

    public var percentLabel: String {
        let pct = Int((Double(numerator) / Double(denominator) * 100).rounded())
        return "\(pct) / \(100 - pct)"
    }
}

public enum WorkspaceMode: String, Codable, Sendable { case full, split, unknown }

public enum SessionEndReason: String, Codable, Sendable {
    case displayDisconnected = "display-disconnected"
    case outputChanged = "output-changed"
}

/// All readiness/ownership fields are required. JSONDecoder's Bool/Int decoding
/// deliberately rejects strings and JSON booleans masquerading as numbers.
/// Unknown diagnostic dictionaries are ignored; they never authorize a transition.
public struct SessionReply: Codable, Equatable, Sendable {
    public let id: Int
    public let protocolVersion: Int
    public let ok: Bool
    public let backend: String
    public let phase: String
    public let stage: String
    public let busy: Bool
    public let ready: Bool
    public let mode: WorkspaceMode
    public let attachment: String
    public let attachmentAvailable: Bool
    public let framesReady: Bool
    public let resourcesRetained: Bool
    public let rendererRestartRequired: Bool
    public let accessibility: Bool
    public let screenRecording: Bool
    public let monitors: [Monitor]
    public let message: String
    public let fault: String?
    public let error: String?
    public let provider: String?
    /// The helper's confirmed geometry ratio, never the UI's uncommitted draft.
    public let split: SplitConfiguration?
    public let setup: DisplaySetupStatus?
    public let endReason: SessionEndReason?
    /// A revoked Prepare/Split is not successful activation or a command failure.
    public let commandCancelled: Bool?

    enum CodingKeys: String, CodingKey {
        case id, ok, backend, phase, stage, busy, ready, mode, attachment, accessibility, monitors, message, fault, error, provider, split, setup
        case protocolVersion = "protocol", attachmentAvailable = "attachment_available"
        case framesReady = "frames_ready", resourcesRetained = "resources_retained"
        case rendererRestartRequired = "renderer_restart_required", screenRecording = "screen_recording"
        case endReason = "end_reason", commandCancelled = "command_cancelled"
    }

    public static func decode(_ data: Data) throws -> Self {
        let value = try JSONDecoder().decode(Self.self, from: data)
        guard value.protocolVersion == 1, value.id > 0 else { throw ProtocolFailure.invalidEnvelope }
        return value
    }

    public var permissionsGranted: Bool { accessibility && screenRecording }
    public var verifiedReady: Bool {
        backend == "native-session" && phase == "ready" && ready && attachment == "attached"
            && framesReady && resourcesRetained && !rendererRestartRequired && mode != .unknown
            && endReason == nil && commandCancelled != true
    }
    public var failure: String? {
        fault ?? error ?? (ok || (commandCancelled == true && endReason != nil) ? nil :
            "The renderer rejected the command without an error description.")
    }
    public var clean: Bool { ok && !busy && !resourcesRetained }
}

public enum ProtocolFailure: Error, LocalizedError, Equatable {
    case invalidEnvelope, oversizedFrame, requestInFlight
    public var errorDescription: String? {
        switch self {
        case .invalidEnvelope: return "The renderer returned an invalid protocol envelope."
        case .oversizedFrame: return "The renderer returned an oversized response."
        case .requestInFlight: return "A renderer request is still unresolved."
        }
    }
}

/// One reader owns this decoder. Both incomplete and complete frames are bounded,
/// including when a single read contains multiple messages.
public struct JSONLineFramer: Sendable {
    private var buffer = Data()
    public let maximumFrameBytes: Int
    public init(maximumFrameBytes: Int = 1_000_000) { self.maximumFrameBytes = maximumFrameBytes }
    public mutating func append(_ bytes: Data) throws -> [Data] {
        var frames: [Data] = []
        for byte in bytes {
            if byte == 10 {
                frames.append(buffer); buffer.removeAll(keepingCapacity: true)
            } else {
                guard buffer.count < maximumFrameBytes else { throw ProtocolFailure.oversizedFrame }
                buffer.append(byte)
            }
        }
        return frames
    }
}

/// Timing out does not clear pending. Only a valid matching reply or observed
/// process exit can resolve ownership of a delivered mutation.
public struct RequestCorrelation: Sendable {
    public private(set) var pending: SessionRequest?
    private var nextID = 0
    public init() {}
    public mutating func begin(_ command: SessionCommand, displayID: UInt32? = nil,
                              split: SplitConfiguration? = nil) throws -> SessionRequest {
        guard pending == nil else { throw ProtocolFailure.requestInFlight }
        nextID += 1
        let request = SessionRequest(id: nextID, command: command, displayID: displayID, split: split)
        pending = request
        return request
    }
    public mutating func accept(_ reply: SessionReply) -> SessionRequest? {
        guard reply.protocolVersion == 1, let request = pending, request.id == reply.id else { return nil }
        pending = nil
        return request
    }
    public mutating func deliveryFailed() { pending = nil }
    public mutating func processExited() { pending = nil }
}
