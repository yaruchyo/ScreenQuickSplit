import Foundation
import CryptoKit
import ScreenQuickSplitProtocol
import SessionCore

/// Native equivalent of tools/display_role.py. The receipt and lock are shared
/// with that tool; the first backup is never replaced. No compiler/Python at runtime.
final class DisplayRoleSetup: @unchecked Sendable {
    static let targetPath = "/Library/Displays/Contents/Resources/Overrides/DisplayVendorID-10ac/DisplayProductID-a243"
    private let queue = DispatchQueue(label: "local.screenquicksplit.display-setup", qos: .userInitiated)
    private let receipt: URL
    private let target: URL
    private let authorize: (String) throws -> Void
    private let fm = FileManager.default

    init(receipt: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/ScreenQuickSplit/setup/display-role"),
         target: URL = URL(fileURLWithPath: DisplayRoleSetup.targetPath),
         authorize: @escaping (String) throws -> Void = DisplayRoleSetup.authorize) {
        self.receipt = receipt; self.target = target; self.authorize = authorize
    }

    func perform(restore: Bool) async throws {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    try self.withLock {
                        let state = restore ? try self.load() : try self.prepare()
                        try self.apply(state, restore: restore)
                    }
                    continuation.resume(returning: ())
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    func inspect() async -> DisplaySetupStatus {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.status()) }
        }
    }

    // Internal synchronous operations are exposed to hardware-free sandbox tests.
    func withLock<T>(_ body: () throws -> T) throws -> T {
        try checkPath(receipt)
        let parent = receipt.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        let lock = parent.appendingPathComponent(".display-role.lock")
        let fd = open(lock.path, O_RDWR | O_CREAT | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw SplitError("Cannot open display-setup lock.") }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            throw SplitError("Another display-setup operation is in progress. Retry after it finishes.")
        }
        return try body()
    }

    private func checkPath(_ url: URL) throws {
        // URL.standardizedFileURL can rewrite /private/var to the /var symlink.
        // Inspect the supplied absolute path component by component instead.
        var path = url.path as NSString
        while path as String != "/" {
            var info = stat()
            if lstat(path as String, &info) == 0 {
                let kind = info.st_mode & S_IFMT
                guard kind == S_IFREG || kind == S_IFDIR else {
                    throw SplitError("Display setup refuses a symlink or special file at \(path).")
                }
            } else if errno != ENOENT { throw SplitError("Cannot inspect \(path).") }
            path = path.deletingLastPathComponent as NSString
        }
    }

    private func bytes(_ url: URL) throws -> Data? {
        try checkPath(url)
        guard fm.fileExists(atPath: url.path) else { return nil }
        let attributes = try fm.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              (attributes[.size] as? NSNumber)?.intValue ?? Int.max <= 4_000_000 else {
            throw SplitError("Unexpected or oversized display-setup file: \(url.lastPathComponent).")
        }
        return try Data(contentsOf: url)
    }

    static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    struct Receipt: Codable, Equatable {
        let target: String
        let vendor: Int
        let product: Int
        var phase: String
        let originalExists: Bool
        let originalSHA256: String?
        let originalUID: Int?
        let originalGID: Int?
        let originalMode: Int?
        let proposedSHA256: String
        enum CodingKeys: String, CodingKey {
            case target, vendor, product, phase
            case originalExists = "original_exists", originalSHA256 = "original_sha256"
            case originalUID = "original_uid", originalGID = "original_gid", originalMode = "original_mode"
            case proposedSHA256 = "proposed_sha256"
        }
    }

    private func plist(_ data: Data) throws -> [String: Any] {
        guard let result = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw SplitError("Display override is not a property-list dictionary.")
        }
        return result
    }

    func load() throws -> Receipt {
        try checkPath(receipt)
        let attrs = try fm.attributesOfItem(atPath: receipt.path)
        guard attrs[.type] as? FileAttributeType == .typeDirectory,
              (attrs[.ownerAccountID] as? NSNumber)?.uint32Value == getuid() else {
            throw SplitError("The setup receipt must be a directory owned by your account.")
        }
        guard let data = try bytes(receipt.appendingPathComponent("state.json")),
              let proposed = try bytes(receipt.appendingPathComponent("television.plist")) else {
            throw SplitError("The display-setup receipt is incomplete; retain it for recovery.")
        }
        let state = try JSONDecoder().decode(Receipt.self, from: data)
        guard state.target == target.path, state.vendor == 0x10ac, state.product == 0xa243,
              ["prepared", "installed", "restored"].contains(state.phase),
              state.proposedSHA256 == Self.hash(proposed) else {
            throw SplitError("The display-setup receipt failed identity or integrity checks.")
        }
        let values = try plist(proposed)
        guard values["DisplayVendorID"] as? Int == state.vendor,
              values["DisplayProductID"] as? Int == state.product, values["DisplayIsTV"] as? Bool == true else {
            throw SplitError("The prepared display configuration is invalid.")
        }
        let original = try bytes(receipt.appendingPathComponent("original.plist"))
        if state.originalExists {
            guard let original, Self.hash(original) == state.originalSHA256,
                  let uid = state.originalUID, uid >= 0, let gid = state.originalGID, gid >= 0,
                  let mode = state.originalMode, (0...0o7777).contains(mode) else {
                throw SplitError("Original display configuration backup is invalid.")
            }
        } else if original != nil || state.originalSHA256 != nil || state.originalUID != nil ||
                    state.originalGID != nil || state.originalMode != nil {
            throw SplitError("The receipt's absent-original record is inconsistent.")
        }
        return state
    }

    private func durableWrite(_ data: Data, to url: URL) throws {
        try checkPath(url)
        try data.write(to: url, options: .atomic)
        guard chmod(url.path, 0o600) == 0 else { throw SplitError("Cannot protect setup receipt.") }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { throw SplitError("Cannot open setup receipt for synchronization.") }
        defer { close(fd) }
        guard fsync(fd) == 0 else { throw SplitError("Cannot synchronize setup receipt.") }
    }

    private func save(_ state: Receipt, in directory: URL? = nil) throws {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let path = (directory ?? receipt).appendingPathComponent("state.json")
        var values = (try bytes(path)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        // Keep baseline/notes from receipts created by the Python maintenance tool.
        guard let encoded = try JSONSerialization.jsonObject(with: encoder.encode(state)) as? [String: Any] else {
            throw SplitError("Cannot encode setup receipt.")
        }
        values.merge(encoded) { _, new in new }
        // The Python maintenance tool indexes these nullable keys directly.
        for key in ["original_sha256", "original_uid", "original_gid", "original_mode"] where encoded[key] == nil {
            values[key] = NSNull()
        }
        try durableWrite(JSONSerialization.data(withJSONObject: values, options: [.prettyPrinted, .sortedKeys]), to: path)
    }

    func prepare() throws -> Receipt {
        if fm.fileExists(atPath: receipt.path) { return try load() }
        let original = try bytes(target)
        var values = try original.map(plist) ?? [:]
        values["DisplayVendorID"] = 0x10ac; values["DisplayProductID"] = 0xa243; values["DisplayIsTV"] = true
        let proposed = try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0)
        let attributes = original == nil ? nil : try fm.attributesOfItem(atPath: target.path)
        let state = Receipt(target: target.path, vendor: 0x10ac, product: 0xa243, phase: "prepared",
            originalExists: original != nil, originalSHA256: original.map(Self.hash),
            originalUID: (attributes?[.ownerAccountID] as? NSNumber)?.intValue,
            originalGID: (attributes?[.groupOwnerAccountID] as? NSNumber)?.intValue,
            originalMode: (attributes?[.posixPermissions] as? NSNumber)?.intValue,
            proposedSHA256: Self.hash(proposed))
        let staged = receipt.deletingLastPathComponent().appendingPathComponent(".receipt-\(UUID().uuidString)")
        try fm.createDirectory(at: staged, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: staged) }
        if let original { try durableWrite(original, to: staged.appendingPathComponent("original.plist")) }
        try durableWrite(proposed, to: staged.appendingPathComponent("television.plist"))
        try save(state, in: staged)
        try fm.moveItem(at: staged, to: receipt)
        return try load()
    }

    static func quote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    private func guardCommand(expected: String?) -> String {
        var path = target
        var guards = [String]()
        while path.path != "/" {
            guards.append("test ! -L \(Self.quote(path.path))")
            path.deleteLastPathComponent()
        }
        let q = Self.quote(target.path)
        if let expected {
            guards.append("test -f \(q)")
            guards.append("test \"$(/usr/bin/shasum -a 256 \(q) | /usr/bin/cut -d ' ' -f 1)\" = \(Self.quote(expected))")
        } else { guards.append("test ! -e \(q)") }
        return guards.joined(separator: " && ")
    }

    func apply(_ state: Receipt, restore: Bool) throws {
        let verified = try load()
        guard verified == state else { throw SplitError("Setup receipt changed during the operation.") }
        let current = try bytes(target).map(Self.hash)
        let desired = restore ? state.originalSHA256 : state.proposedSHA256
        if current != desired {
            let expected = restore ? state.proposedSHA256 : state.originalSHA256
            guard current == expected else {
                throw SplitError("The display override was changed by another tool. Nothing was overwritten; preserve the setup receipt.")
            }
            let data = try bytes(receipt.appendingPathComponent(restore ? "original.plist" : "television.plist"))
            guard data.map(Self.hash) == desired else {
                throw SplitError("Prepared bytes changed before authorization. Retry after checking the receipt.")
            }
            let action: String
            if let data {
                let mode = restore ? state.originalMode! : 0o644
                let uid = restore ? state.originalUID! : 0
                let gid = restore ? state.originalGID! : 0
                let parent = Self.quote(target.deletingLastPathComponent().path)
                // Embed the already-verified bytes, not a user-writable script or
                // source file that can change while the authorization dialog is open.
                // mkdir preserves existing directory modes. New system directories
                // must be traversable by the ordinary helper after authorization.
                action = "set -eu; umask 022; /bin/mkdir -p \(parent); umask 077; " +
                    "tmp=$(/usr/bin/mktemp \(parent)/.screenquicksplit.XXXXXX); " +
                    "trap '/bin/rm -f \"$tmp\"' EXIT; " +
                    "/usr/bin/printf %s \(Self.quote(data.base64EncodedString())) | /usr/bin/base64 -D > \"$tmp\" && " +
                    "/usr/sbin/chown \(uid):\(gid) \"$tmp\" && /bin/chmod \(String(mode, radix: 8)) \"$tmp\" && " +
                    "\(guardCommand(expected: expected)) && /bin/mv -f \"$tmp\" \(Self.quote(target.path))"
            } else {
                guard restore && !state.originalExists else { throw SplitError("Missing prepared configuration.") }
                action = "/bin/rm \(Self.quote(target.path))"
            }
            try authorize("\(guardCommand(expected: expected)) && (\(action))")
            guard try bytes(target).map(Self.hash) == desired else {
                throw SplitError("Display override verification failed. The original receipt is retained for retry.")
            }
        }
        var updated = state; updated.phase = restore ? "restored" : "installed"
        try save(updated)
    }

    private func status() -> DisplaySetupStatus {
        guard fm.fileExists(atPath: receipt.path) else {
            return DisplaySetupStatus(canRestore: false, phase: "not-configured",
                message: "Configure the Dell once, then reconnect it. macOS will request administrator authorization.")
        }
        do {
            return try withLock {
                let state = try load()
                let current = try bytes(target).map(Self.hash)
                guard current == state.originalSHA256 || current == state.proposedSHA256 else {
                    throw SplitError("The display override was changed by another tool. Retain the setup backup for recovery.")
                }
                return DisplaySetupStatus(canRestore: state.phase != "restored" || current == state.proposedSHA256,
                    phase: state.phase,
                    message: state.phase == "restored" ? "Original configuration restored. Reconnect the monitor to refresh its role." :
                        "Original configuration backed up. Reconnect the monitor after setup, then Refresh to check its runtime role.")
            }
        } catch {
            return DisplaySetupStatus(canRestore: false, phase: "error", message: error.localizedDescription)
        }
    }

    private static func authorize(_ command: String) throws {
        // AppleScript quoting is independent of shell quoting.
        let escaped = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let script = "with timeout of 150 seconds\ndo shell script \"\(escaped)\" with administrator privileges\nend timeout"
        let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        let pipe = Pipe(); process.standardError = pipe; process.standardOutput = FileHandle.nullDevice
        try process.run()
        let error = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw SplitError("Display setup was cancelled or failed: \(String(decoding: error, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }
}
