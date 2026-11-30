import Foundation
import Darwin
import ScreenQuickSplitProtocol

enum ClientEvent: Sendable {
    case started
    case reply(SessionCommand, SessionReply)
    case failure(String, unresolved: Bool)
    case exited(Int32)
}

@MainActor
protocol SessionClient: AnyObject {
    var eventHandler: ((ClientEvent) -> Void)? { get set }
    var running: Bool { get }
    var pending: SessionCommand? { get }
    func start()
    @discardableResult func send(_ command: SessionCommand, displayID: UInt32?, split: SplitConfiguration?) -> Bool
    func closeInput()
}

@MainActor
final class FIFOClient: SessionClient {
    var eventHandler: ((ClientEvent) -> Void)?
    private(set) var running = false
    private(set) var pending: SessionCommand?
    private let engine: FIFOEngine

    init(helperBundle: URL, stateDirectory: URL, observerExecutable: URL = URL(fileURLWithPath: "/usr/bin/open")) {
        engine = FIFOEngine(helperBundle: helperBundle, stateDirectory: stateDirectory,
                            observerExecutable: observerExecutable)
        engine.deliver = { [weak self] event in
            guard let self else { return }
            switch event {
            case .started: self.running = true
            case .reply: self.pending = nil
            case .failure(_, let unresolved):
                if !unresolved { self.pending = nil }
            case .exited: self.running = false; self.pending = nil
            }
            self.eventHandler?(event)
        }
    }

    func start() {
        guard !running else { return }
        running = true // Also covers LaunchServices startup; never launch twice.
        engine.start()
    }

    @discardableResult
    func send(_ command: SessionCommand, displayID: UInt32? = nil, split: SplitConfiguration? = nil) -> Bool {
        guard running, pending == nil else { return false }
        pending = command
        engine.send(command, displayID: displayID, split: split)
        return true
    }

    func closeInput() { engine.closeInput() }
}

/// All mutable transport state, reads, timer delivery and process-exit drainage
/// belong to this single serial queue. `open -W` is the lifetime observer, not
/// the renderer PID. It is never terminated to manufacture a renderer exit.
final class FIFOEngine: @unchecked Sendable {
    var deliver: (@MainActor @Sendable (ClientEvent) -> Void)?
    private let queue = DispatchQueue(label: "local.screenquicksplit.app.ipc", qos: .userInitiated)
    private let helperBundle: URL
    private let stateDirectory: URL
    private let observerExecutable: URL
    private var directory: URL?
    private var inputFD: Int32 = -1
    private var outputFD: Int32 = -1
    private var source: DispatchSourceRead?
    private var timer: DispatchSourceTimer?
    private var process: Process?
    private var framer = JSONLineFramer()
    private var correlation = RequestCorrelation()
    private var discardingOutput = false

    init(helperBundle: URL, stateDirectory: URL, observerExecutable: URL) {
        self.helperBundle = helperBundle; self.stateDirectory = stateDirectory
        self.observerExecutable = observerExecutable
    }

    static func arguments(bundle: URL, directory: URL) -> [String] {
        ["-W", "-n", "-g", "-i", directory.appendingPathComponent("input.pipe").path,
         "-o", directory.appendingPathComponent("output.pipe").path,
         "--stderr", "/dev/null", bundle.path]
    }

    func start() { queue.async { [self] in launch() } }
    func send(_ command: SessionCommand, displayID: UInt32?, split: SplitConfiguration? = nil) {
        queue.async { [self] in write(command, displayID: displayID, split: split) }
    }
    func closeInput() { queue.async { [self] in closeWriter() } }

    private func emit(_ event: ClientEvent) {
        let callback = deliver
        DispatchQueue.main.async { callback?(event) }
    }

    private func launch() {
        guard process == nil else { return }
        do {
            let binary = helperBundle.appendingPathComponent("Contents/MacOS/\(ProductIdentity.helperName)")
            guard helperBundle.pathExtension == "app", FileManager.default.isExecutableFile(atPath: binary.path) else {
                throw ClientFailure("The bundled \(ProductIdentity.helperDisplayName) is missing. Rebuild \(ProductIdentity.name).")
            }
            let folder = stateDirectory.appendingPathComponent("ipc-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                     attributes: [.posixPermissions: 0o700])
            directory = folder
            for name in ["input.pipe", "output.pipe"] {
                guard mkfifo(folder.appendingPathComponent(name).path, 0o600) == 0 else {
                    throw posixFailure("Create renderer pipe")
                }
            }
            // RDWR avoids premature EOF while LaunchServices opens the peer. No
            // other parent descriptor owns input's write side; closing it requests cleanup.
            inputFD = open(folder.appendingPathComponent("input.pipe").path, O_RDWR | O_NONBLOCK | O_CLOEXEC)
            outputFD = open(folder.appendingPathComponent("output.pipe").path, O_RDWR | O_NONBLOCK | O_CLOEXEC)
            guard inputFD >= 0, outputFD >= 0 else { throw posixFailure("Open renderer pipes") }
            framer = JSONLineFramer()
            discardingOutput = false
            let fd = outputFD
            let reader = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            reader.setEventHandler { [weak self] in self?.readAvailable() }
            // This source is the sole output-reader owner, including closing it.
            reader.setCancelHandler { Darwin.close(fd) }
            source = reader
            reader.resume()
            let child = Process()
            child.executableURL = observerExecutable
            child.arguments = Self.arguments(bundle: helperBundle, directory: folder)
            child.environment = ProcessInfo.processInfo.environment.filter {
                !$0.key.hasPrefix("DYLD_") && !$0.key.hasPrefix("LD_")
            }
            child.standardOutput = FileHandle.nullDevice
            child.standardError = FileHandle.nullDevice
            child.terminationHandler = { [weak self] child in
                guard let self else { return }
                let status = child.terminationStatus
                self.queue.async { self.finished(status) }
            }
            process = child
            try child.run()
            emit(.started)
        } catch {
            process = nil
            dispose()
            emit(.failure(error.localizedDescription, unresolved: false))
            emit(.exited(-1))
        }
    }

    private func write(_ command: SessionCommand, displayID: UInt32?, split: SplitConfiguration? = nil) {
        do {
            guard inputFD >= 0, process != nil else { throw ClientFailure("The renderer is not connected.") }
            let request = try correlation.begin(command, displayID: displayID, split: split)
            let payload = try request.frame()
            let atomicLimit = fpathconf(inputFD, _PC_PIPE_BUF)
            guard atomicLimit > 0, payload.count <= atomicLimit else {
                throw ClientFailure("The renderer request exceeds the atomic pipe limit.")
            }
            let written = payload.withUnsafeBytes { Darwin.write(inputFD, $0.baseAddress, $0.count) }
            guard written == payload.count else { throw posixFailure("Deliver renderer command") }
            timer?.cancel()
            let deadline = DispatchSource.makeTimerSource(queue: queue)
            deadline.schedule(deadline: .now() + command.timeout)
            deadline.setEventHandler { [weak self] in
                guard let self, self.correlation.pending?.id == request.id else { return }
                self.emit(.failure("The renderer is taking longer than expected. Its operation is still unresolved; waiting for its reply before another display change.", unresolved: true))
            }
            timer = deadline
            deadline.resume()
        } catch {
            correlation.deliveryFailed()
            emit(.failure(error.localizedDescription, unresolved: false))
        }
    }

    private func readAvailable() {
        guard outputFD >= 0 else { return }
        var bytes = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = Darwin.read(outputFD, &bytes, bytes.count)
            if count < 0 {
                if errno == EINTR { continue }
                if errno != EAGAIN {
                    emit(.failure(posixFailure("Read renderer reply").localizedDescription,
                                  unresolved: correlation.pending != nil))
                }
                return
            }
            guard count > 0 else { return }
            if discardingOutput { continue }
            do {
                for frame in try framer.append(Data(bytes.prefix(count))) {
                    let reply = try SessionReply.decode(frame)
                    guard let request = correlation.accept(reply) else { continue }
                    timer?.cancel(); timer = nil
                    emit(.reply(request.command, reply))
                }
            } catch {
                emit(.failure("Invalid renderer data: \(error.localizedDescription)", unresolved: correlation.pending != nil))
                // EOF leaves recovery owned by the renderer. Malformed output
                // cannot authorize a competing mutation or replacement helper.
                closeWriter()
                discardingOutput = true
                framer = JSONLineFramer()
                return
            }
        }
    }

    private func finished(_ status: Int32) {
        readAvailable() // Consume a final quit acknowledgement before exit.
        correlation.processExited()
        process = nil
        dispose()
        emit(.exited(status))
    }

    private func closeWriter() {
        if inputFD >= 0 { Darwin.close(inputFD); inputFD = -1 }
    }

    private func dispose() {
        timer?.cancel(); timer = nil
        closeWriter()
        if let source { source.cancel(); self.source = nil }
        else if outputFD >= 0 { Darwin.close(outputFD) }
        outputFD = -1
        if let directory { try? FileManager.default.removeItem(at: directory); self.directory = nil }
    }

    private func posixFailure(_ operation: String) -> ClientFailure {
        ClientFailure("\(operation): \(String(cString: strerror(errno)))")
    }
}

struct ClientFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
