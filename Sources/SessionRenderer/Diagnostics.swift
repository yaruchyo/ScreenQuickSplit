import Foundation

/// Local bounded diagnostics: stages, application names, geometry, timings and AX error metadata.
/// Never stores window titles, captured pixels, keystrokes or document contents.
enum Diagnostics {
    static let traceFrames = ProcessInfo.processInfo.environment["SQS_TRACE_FRAMES"] == "1"
    static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/ScreenQuickSplit")
    private static let queue = DispatchQueue(label: "local.screenquicksplit.diagnostics", qos: .utility)
    // A bounded producer queue prevents recovery failures from retaining unlimited
    // payloads when filesystem I/O stalls. All formatting and file work is off main.
    private static let slots = DispatchSemaphore(value: 64)
    private static let formatter = ISO8601DateFormatter() // Used only by queue.

    static func record(_ event: String, _ fields: [String: Any] = [:]) {
        guard slots.wait(timeout: .now()) == .success else { return }
        let time = Date()
        queue.async {
            defer { slots.signal() }
            write(event, fields, time: time)
        }
    }

    /// Let an explicit read-only diagnostic finish its writes before process exit.
    static func flush() async {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume() }
        }
    }

    private static func write(_ event: String, _ fields: [String: Any], time: Date) {
        var row = fields
        row["event"] = event
        row["time"] = formatter.string(from: time)
        row["helper_pid"] = ProcessInfo.processInfo.processIdentifier
        guard var data = try? JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]) else { return }
        data.append(10)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let path = directory.appendingPathComponent("helper.jsonl")
        let fd = open(path.path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == getuid() else { return }
        if info.st_size > 256 * 1024 { _ = ftruncate(fd, 0) }
        data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(fd, base.advanced(by: offset), bytes.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { break }
                offset += count
            }
        }
    }
}
