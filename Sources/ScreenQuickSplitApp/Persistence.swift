import Foundation
import Darwin
import ScreenQuickSplitProtocol

struct AppSettings: Codable, Equatable {
    let serviceTag: String?
    let schema: Int
    let monitorSerial: UInt32?
    let splits: [String: SplitConfiguration]
    enum CodingKeys: String, CodingKey {
        case schema; case serviceTag = "service_tag"; case monitorSerial = "monitor_serial"
        case splitNumerator = "split_numerator"; case splitDenominator = "split_denominator"
        case splits
    }
    init(serviceTag: String? = nil, schema: Int = 1, monitorSerial: UInt32? = nil,
         split: SplitConfiguration? = nil, splits: [String: SplitConfiguration] = [:]) {
        self.serviceTag = serviceTag; self.schema = schema; self.monitorSerial = monitorSerial
        var preferences = splits
        if let monitorSerial, let split { preferences[String(monitorSerial)] = split }
        self.splits = preferences
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schema = try values.decode(Int.self, forKey: .schema)
        serviceTag = try values.decodeIfPresent(String.self, forKey: .serviceTag)
        monitorSerial = try values.decodeIfPresent(UInt32.self, forKey: .monitorSerial)
        var preferences = try values.decodeIfPresent([String: SplitConfiguration].self, forKey: .splits) ?? [:]
        // Migrate the old single-monitor preference on read. An explicit per-monitor
        // entry wins; subsequent saves write only the canonical dictionary.
        if let serial = monitorSerial, preferences[String(serial)] == nil,
           let n = try values.decodeIfPresent(Int.self, forKey: .splitNumerator),
           let d = try values.decodeIfPresent(Int.self, forKey: .splitDenominator),
           n > 0, n < d, d <= 1_000_000 {
            preferences[String(serial)] = SplitConfiguration(numerator: n, denominator: d)
        }
        splits = preferences
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(schema, forKey: .schema)
        try values.encodeIfPresent(serviceTag, forKey: .serviceTag)
        try values.encodeIfPresent(monitorSerial, forKey: .monitorSerial)
        try values.encode(splits, forKey: .splits)
    }

    func split(for serial: UInt32) -> SplitConfiguration {
        splits[String(serial)] ?? .default
    }
}

@MainActor
protocol SettingsPersistence {
    func load() throws -> AppSettings
    func save(_ settings: AppSettings) throws
}

@MainActor
final class FileSettings: SettingsPersistence {
    let directory: URL
    init(directory: URL) { self.directory = directory }
    static func applicationDirectory() throws -> URL {
        let directory = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/ScreenQuickSplit", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory,
              (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid() else {
            throw ClientFailure("\(ProductIdentity.name)'s settings directory must belong to your account and cannot be a symbolic link.")
        }
        guard chmod(directory.path, 0o700) == 0 else { throw ClientFailure("Cannot protect the settings directory.") }
        return directory
    }
    func load() throws -> AppSettings {
        let path = directory.appendingPathComponent("settings.json")
        guard FileManager.default.fileExists(atPath: path.path) else { return AppSettings() }
        let settings = try JSONDecoder().decode(AppSettings.self, from: Data(contentsOf: path))
        guard settings.schema == 1, settings.monitorSerial != 0,
              settings.serviceTag.map({ $0.range(of: "^[A-Za-z0-9]{7}$", options: .regularExpression) != nil }) ?? true else {
            throw ClientFailure("The existing monitor settings are invalid or use an unsupported schema.")
        }
        return settings
    }
    func save(_ settings: AppSettings) throws {
        let destination = directory.appendingPathComponent("settings.json")
        let temporary = directory.appendingPathComponent("state-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temporary) }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(settings)
        guard FileManager.default.createFile(atPath: temporary.path, contents: data,
                                             attributes: [.posixPermissions: 0o600]) else {
            throw ClientFailure("Cannot save the selected monitor.")
        }
        guard rename(temporary.path, destination.path) == 0 else { throw ClientFailure("Cannot replace monitor settings.") }
    }
}

/// Same path and flock semantics as the previous Python controller. The file is
/// retained when unlocked; removing it would allow a second inode/second owner.
final class InstanceLock {
    private let descriptor: Int32
    init(directory: URL) throws {
        let fd = open(directory.appendingPathComponent("instance.lock").path,
                      O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw ClientFailure("Cannot open \(ProductIdentity.name)'s instance lock.") }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            throw ClientFailure("\(ProductIdentity.name) is already running. Check its menu-bar icon.")
        }
        descriptor = fd
    }
    deinit { close(descriptor) }
}

enum HelperLocation {
    static func bundled(in bundle: Bundle = .main) -> URL {
        if bundle.bundleURL.pathExtension == "app" {
            return bundle.bundleURL.appendingPathComponent("Contents/Helpers/\(ProductIdentity.helperBundleName)")
        }
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("dist/\(ProductIdentity.bundleName)/Contents/Helpers/\(ProductIdentity.helperBundleName)")
    }
}
