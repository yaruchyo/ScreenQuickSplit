import Foundation
import ScreenQuickSplitProtocol

@MainActor
final class InstallationCheck {
    private let client: SessionClient
    private let helper: URL
    private var status: SessionReply?
    private var quitConfirmed = false
    private var observedExit = false
    private var errors: [String] = []
    private var done = false
    private var failing = false
    private var cleanupDeadline: Date?
    private let timeout: TimeInterval
    private let output: ([String: Any]) -> Void
    init(client: SessionClient, helper: URL, timeout: TimeInterval = 65,
         output: (([String: Any]) -> Void)? = nil) {
        self.client = client; self.helper = helper; self.timeout = timeout
        self.output = output ?? { Self.printJSON($0) }
    }

    func run() -> Int32 {
        client.eventHandler = { [weak self] event in
            guard let self else { return }
            switch event {
            case .started:
                if !self.client.send(.status, displayID: nil, split: nil) { self.fail("Cannot request renderer status.") }
            case .reply(.status, let reply):
                self.status = reply
                if !self.failing && !self.client.send(.quit, displayID: nil, split: nil) { self.fail("Cannot request renderer shutdown.") }
            case .reply(.quit, let reply):
                self.quitConfirmed = reply.clean && reply.failure == nil
                if !self.quitConfirmed { self.fail(reply.failure ?? "Renderer shutdown was not confirmed.") }
            case .reply: self.fail("Unexpected renderer response during installation check.")
            case .failure(let message, _): self.fail(message)
            case .exited(let code):
                self.observedExit = true
                if code != 0 { self.errors.append("Renderer launch observer exited with \(code).") }
                self.done = true
            }
        }
        client.start()
        let deadline = Date().addingTimeInterval(timeout)
        // Foundation services Process/Dispatch callbacks without creating
        // NSApplication, UI, or a blocking process wait.
        while !done && Date() < deadline {
            if let cleanupDeadline, Date() >= cleanupDeadline { break }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        if !done && !failing { fail("Installation check timed out; renderer cleanup remains owned by the helper.") }
        if !observedExit { client.closeInput() }
        var result = Self.baseResult()
        result["helper"] = helper.path
        result["helper_exists"] = FileManager.default.fileExists(atPath: helper.appendingPathComponent("Contents/MacOS/\(ProductIdentity.helperName)").path)
        if let status, let data = try? JSONEncoder().encode(status),
           let json = try? JSONSerialization.jsonObject(with: data) { result["status"] = json }
        result["quit_confirmed"] = quitConfirmed
        result["renderer_exit_observed"] = observedExit
        result["errors"] = errors
        output(result)
        return quitConfirmed && observedExit && errors.isEmpty && status?.ok == true && status?.attachmentAvailable == true ? 0 : 1
    }

    private func fail(_ message: String) {
        errors.append(message)
        failing = true
        cleanupDeadline = Date().addingTimeInterval(8)
        client.closeInput()
    }
    private static func baseResult() -> [String: Any] {
        ["application": ProductIdentity.name, "version": ProductIdentity.version, "build": ProductIdentity.build,
         "backend": "native-session", "runtime": "native-swift-appkit", "executable": CommandLine.arguments[0],
         "status": NSNull(), "quit_confirmed": false, "renderer_exit_observed": false,
         "display_preparation_requested": false, "errors": []]
    }
    static func printFailure(_ error: String) {
        var result = baseResult(); result["errors"] = [error]; printJSON(result)
    }
    private static func printJSON(_ result: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) else { return }
        FileHandle.standardOutput.write(data + Data([10]))
    }
}
