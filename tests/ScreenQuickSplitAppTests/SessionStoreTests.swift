import Foundation
import Observation
#if canImport(XCTest)
import XCTest
#endif
import ScreenQuickSplitProtocol
@testable import ScreenQuickSplitApp

@MainActor
private final class FakeClient: SessionClient {
    var eventHandler: ((ClientEvent) -> Void)?
    var running = false
    var pending: SessionCommand?
    var requests: [(SessionCommand, UInt32?)] = []
    var requestedSplits: [SplitConfiguration?] = []
    var starts = 0
    var inputClosed = false
    var automaticallyRespond = false
    func start() { starts += 1; running = true; eventHandler?(.started) }
    func send(_ command: SessionCommand, displayID: UInt32?, split: SplitConfiguration?) -> Bool {
        guard running, pending == nil else { return false }
        requests.append((command, displayID)); pending = command
        requestedSplits.append(split)
        if automaticallyRespond {
            DispatchQueue.main.async { [self] in
                try! respond()
                if command == .quit { exit() }
            }
        }
        return true
    }
    func closeInput() { inputClosed = true }
    func respond(_ updates: [String: Any] = [:]) throws {
        let command = try XCTUnwrap(pending)
        var value: [String: Any] = ["id": requests.count, "protocol": 1, "ok": true, "backend": "native-session",
            "phase": "idle", "stage": "idle", "busy": false, "ready": false, "mode": "unknown",
            "attachment": "unavailable", "attachment_available": true, "frames_ready": false,
            "resources_retained": false, "renderer_restart_required": false,
            "accessibility": true, "screen_recording": true,
            "monitors": [["id": 7, "serial": 99, "width": 3440, "height": 1440,
                          "vendor": 4268, "product": 41539, "output_eligible": true]],
            "setup": ["can_restore": false, "phase": "not-configured", "message": "Setup available"],
            "message": "Native session ready."]
        value.merge(updates) { _, next in next }
        let reply = try SessionReply.decode(JSONSerialization.data(withJSONObject: value))
        pending = nil; eventHandler?(.reply(command, reply))
    }
    func exit(_ code: Int32 = 0) { running = false; pending = nil; eventHandler?(.exited(code)) }
    func timeout() { eventHandler?(.failure("Timed out; unresolved", unresolved: true)) }
    var commands: [SessionCommand] { requests.map(\.0) }
}

@MainActor
private final class MemorySettings: SettingsPersistence {
    var settings = AppSettings()
    var saves = 0
    var failSave = false
    func load() throws -> AppSettings { settings }
    func save(_ settings: AppSettings) throws {
        if failSave { throw ClientFailure("storage unavailable") }
        self.settings = settings; saves += 1
    }
}

@MainActor
private final class FakeClock: SessionClock {
    var now: TimeInterval = 100
    func sleep(seconds: TimeInterval) async throws { throw CancellationError() }
}

@MainActor
private final class RecordingDiagnostics: StatusDiagnostics {
    var values: [SessionViewState] = []
    func record(_ state: SessionViewState) { values.append(state) }
}

final class SessionStoreTests: XCTestCase {
    @MainActor private func ready(_ mode: String = "full", overrides: [String: Any] = [:]) -> [String: Any] {
        var values: [String: Any] = ["phase": "ready", "ready": true, "mode": mode, "attachment": "attached",
                                    "frames_ready": true, "resources_retained": true,
                                    "split": ["numerator": 32, "denominator": 43]]
        values.merge(overrides) { _, new in new }; return values
    }
    @MainActor private func setup() throws -> (SessionStore, FakeClient, MemorySettings, FakeClock) {
        let client = FakeClient(); let persistence = MemorySettings(); let clock = FakeClock()
        let store = SessionStore(client: client, persistence: persistence, clock: clock)
        store.start(polling: false); try client.respond()
        return (store, client, persistence, clock)
    }

    @MainActor func testSetupNeedsExplicitIntentAndRuntimeRoleBeforeActivation() throws {
        let (store, client, _, _) = try setup()
        let monitor: [String: Any] = ["id": 7, "serial": 99, "vendor": 4268,
                                      "product": 41539, "output_eligible": false]
        store.poll(); try client.respond(["monitors": [monitor]])
        XCTAssertTrue(store.state.canConfigureDisplay)
        XCTAssertFalse(store.state.canToggle)
        store.setPresentationEnabled(true)
        XCTAssertFalse(client.commands.contains(.prepare))
        store.configureDisplay()
        XCTAssertEqual(client.commands.last, .configureDisplay)
        XCTAssertFalse(store.state.canConfigureDisplay)
        XCTAssertFalse(store.state.canToggle)
        try client.respond(["monitors": [monitor], "setup": ["can_restore": true, "phase": "installed", "message": "Reconnect"]])
        XCTAssertFalse(store.state.canToggle, "Installed bytes do not prove runtime eligibility")
        XCTAssertTrue(store.state.canRestoreDisplay)
        XCTAssertFalse(client.commands.contains(.prepare))
        store.poll(); try client.respond()
        XCTAssertTrue(store.state.canToggle)
        XCTAssertFalse(client.commands.contains(.prepare), "Setup never auto-activates")
    }

    @MainActor func testUnknownRoleAndActiveSessionBlockSetupMutations() throws {
        let (store, client, _, _) = try setup()
        store.poll(); try client.respond(["monitors": [["id": 7, "serial": 99, "vendor": 4268, "product": 41539]]])
        XCTAssertFalse(store.state.canToggle)
        XCTAssertFalse(store.state.canConfigureDisplay)
        store.poll(); try client.respond()
        store.setPresentationEnabled(true); try client.respond(ready()); try client.respond(ready("split"))
        XCTAssertFalse(store.state.canConfigureDisplay)
        XCTAssertFalse(store.state.canRestoreDisplay)
        let count = client.commands.count
        store.configureDisplay(); store.restoreDisplay()
        XCTAssertEqual(client.commands.count, count)
    }

    @MainActor func testSetupCancellationAndTimeoutRemainVisibleAndQuitWaits() throws {
        let (store, client, _, _) = try setup()
        let monitor: [String: Any] = ["id": 7, "serial": 99, "vendor": 4268, "product": 41539, "output_eligible": false]
        store.poll(); try client.respond(["monitors": [monitor]])
        store.configureDisplay()
        try client.respond(["monitors": [monitor], "ok": false, "error": "Authorization cancelled"])
        XCTAssertTrue(store.state.message.contains("cancelled"))
        store.configureDisplay(); client.timeout()
        XCTAssertTrue(store.state.busy)
        store.requestQuit()
        XCTAssertEqual(client.commands.last, .configureDisplay)
        try client.respond(["monitors": [monitor]])
        XCTAssertEqual(client.commands.last, .quit)
        XCTAssertFalse(client.commands.contains(.prepare))
    }

    @MainActor func testDirectSplitPreparationConfirmsOnceAndReleases() throws {
        let (store, client, _, clock) = try setup()
        store.setPresentationEnabled(true)
        clock.now += 0.25
        try client.respond(ready("split"))
        XCTAssertEqual(client.commands, [.status, .prepare])
        XCTAssertTrue(store.state.presentationEnabled)
        XCTAssertFalse(store.state.preparingSplit)
        XCTAssertFalse(store.state.busy)
        XCTAssertEqual(store.state.requestToReplyMS ?? 0, 250, accuracy: 0.01)
        store.setPresentationEnabled(false)
        XCTAssertEqual(client.commands.last, .release)
    }

    @MainActor func testTurningOffReleasesAndNextActivationPreparesAgain() throws {
        let (store, client, _, clock) = try setup()
        XCTAssertEqual(client.commands, [.status]); XCTAssertTrue(store.state.canToggle)
        store.setPresentationEnabled(true)
        XCTAssertEqual(client.commands, [.status, .prepare]); XCTAssertEqual(client.requests.last?.1, 7)
        XCTAssertTrue(store.state.preparingSplit); XCTAssertFalse(store.state.presentationEnabled)
        clock.now += 0.2
        try client.respond(ready())
        XCTAssertEqual(client.commands.last, .split); XCTAssertTrue(store.state.busy)
        clock.now += 0.3
        try client.respond(ready("split"))
        XCTAssertTrue(store.state.presentationEnabled); XCTAssertFalse(store.state.busy)
        XCTAssertEqual(store.state.requestToReplyMS ?? 0, 500, accuracy: 0.01)
        store.setPresentationEnabled(false)
        XCTAssertEqual(client.commands.last, .release)
        XCTAssertTrue(store.state.presentationEnabled, "UI retains observed Split during transition")
        try client.respond(["renderer_restart_required": true])
        XCTAssertEqual(client.commands.last, .quit)
        try client.respond(); client.exit(); try client.respond()
        XCTAssertFalse(store.state.presentationEnabled)
        XCTAssertFalse(store.state.resourcesRetained)
        store.setPresentationEnabled(true)
        XCTAssertEqual(client.commands.last, .prepare)
        try client.respond(ready())
        XCTAssertEqual(client.commands.last, .split)
        XCTAssertEqual(client.commands.filter { $0 == .prepare }.count, 2)
    }

    @MainActor func testDividerDraftNotifiesWithoutSavingOrSendingUntilCommit() throws {
        let (store, client, settings, _) = try setup()
        final class Change: @unchecked Sendable { var changed = false }
        let change = Change()
        withObservationTracking { _ = store.splitFraction } onChange: { change.changed = true }
        for fraction in [0.5, 0.6, 0.7] { store.setSplitFraction(fraction) }
        XCTAssertTrue(change.changed)
        XCTAssertTrue(store.editingSplit)
        XCTAssertEqual(settings.saves, 0)
        XCTAssertEqual(client.commands, [.status])
        store.commitSplit()
        XCTAssertEqual(settings.saves, 1)
        XCTAssertEqual(store.splitDimensions.0, 2408)
        XCTAssertEqual(store.splitDimensions.1, 1032)
        XCTAssertFalse(store.editingSplit)
    }

    @MainActor func testActivePresetSendsOneResizeAndWaitsForGeometryConfirmation() throws {
        let (store, client, settings, _) = try setup()
        store.setPresentationEnabled(true); try client.respond(ready()); try client.respond(ready("split"))
        let saved = settings.saves
        store.selectSplit(.fiftyFifty)
        XCTAssertEqual(client.requestedSplits.last!, .fiftyFifty)
        XCTAssertTrue(store.state.busy)
        XCTAssertEqual(settings.saves, saved)
        store.selectSplit(.ninetyTen)
        XCTAssertEqual(client.requestedSplits.last!, .fiftyFifty)
        try client.respond(ready("split", overrides: ["split": ["numerator": 1720, "denominator": 3440]]))
        XCTAssertEqual(store.currentSplit, .fiftyFifty)
        XCTAssertFalse(store.splitIsPending)
        XCTAssertEqual(settings.saves, saved + 1)
    }

    @MainActor func testRejectedSplitKeepsConfirmedLayoutAndReportsFailure() throws {
        let (store, client, settings, _) = try setup()
        store.setPresentationEnabled(true); try client.respond(ready()); try client.respond(ready("split"))
        let saved = settings.saves
        store.selectSplit(.ninetyTen)
        try client.respond(ready("split", overrides: ["ok": false, "error": "344 × 1440 is unsupported"]))
        XCTAssertEqual(store.currentSplit, .default)
        XCTAssertEqual(settings.saves, saved)
        XCTAssertTrue(store.state.error)
        XCTAssertTrue(store.state.message.contains("unsupported"))
    }

    @MainActor func testWrongConfirmedSplitIsNotSavedAsSuccess() throws {
        let (store, client, settings, _) = try setup()
        store.setPresentationEnabled(true); try client.respond(ready()); try client.respond(ready("split"))
        let saved = settings.saves
        store.selectSplit(.fiftyFifty)
        try client.respond(ready("split"))
        XCTAssertTrue(store.state.error)
        XCTAssertTrue(store.state.message.contains("partition sizes"))
        XCTAssertEqual(settings.saves, saved)
    }

    @MainActor func testFullModeSavesNextSplitWithoutChangingDisplays() throws {
        let (store, client, _, _) = try setup()
        store.setPresentationEnabled(true); try client.respond(ready()); try client.respond(ready("split"))
        store.setPresentationEnabled(false); try client.respond(ready())
        let count = client.requests.count
        store.selectSplit(.fiftyFifty)
        XCTAssertEqual(client.requests.count, count)
        store.setPresentationEnabled(true)
        XCTAssertEqual(client.requestedSplits.last!, .fiftyFifty)
    }

    @MainActor func testSplitPreferencesArePerMonitorAndSaveErrorsVisible() throws {
        let (store, client, settings, _) = try setup()
        store.selectSplit(.fiftyFifty)
        store.poll()
        let monitors = [["id": 7, "serial": 99, "width": 3440, "height": 1440],
                        ["id": 8, "serial": 100, "width": 2560, "height": 1440]]
        try client.respond(["monitors": monitors])
        store.selectMonitor(serial: 100); try client.respond(["monitors": monitors])
        XCTAssertEqual(store.currentSplit, .default)
        store.selectSplit(.ninetyTen)
        store.selectMonitor(serial: 99); try client.respond(["monitors": monitors])
        XCTAssertEqual(store.currentSplit, .fiftyFifty)
        settings.failSave = true
        store.selectSplit(.default)
        XCTAssertTrue(store.state.message.contains("storage unavailable"))
    }

    @MainActor func testConfirmedResizeDoesNotHideSettingsSaveFailure() throws {
        let (store, client, settings, _) = try setup()
        store.setPresentationEnabled(true); try client.respond(ready()); try client.respond(ready("split"))
        settings.failSave = true
        store.selectSplit(.fiftyFifty)
        let applied = ready("split", overrides: ["split": ["numerator": 1, "denominator": 2]])
        try client.respond(applied)
        XCTAssertTrue(store.state.ready)
        XCTAssertEqual(store.currentSplit, .fiftyFifty)
        XCTAssertEqual(store.appliedSplit, .fiftyFifty)
        XCTAssertTrue(store.state.error)
        XCTAssertTrue(store.state.message.contains("storage unavailable"))
        XCTAssertEqual(settings.settings.split(for: 99), .default)
        store.poll(); try client.respond(applied)
        XCTAssertTrue(store.state.message.contains("storage unavailable"))
    }

    func testLegacySplitMigratesToCanonicalDictionaryWithoutLosingPreferences() throws {
        let legacy = Data(#"{"schema":1,"service_tag":"ABC1234","monitor_serial":99,"split_numerator":32,"split_denominator":43}"#.utf8)
        let migrated = try JSONDecoder().decode(AppSettings.self, from: legacy)
        XCTAssertEqual(migrated.split(for: 99), .default)
        XCTAssertEqual(migrated.serviceTag, "ABC1234")
        let data = try JSONEncoder().encode(migrated)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNil(json["split_numerator"])
        XCTAssertNil(json["split_denominator"])
        XCTAssertNotNil(json["splits"])
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: data), migrated)
        let mixed = Data(#"{"schema":1,"monitor_serial":99,"split_numerator":9,"split_denominator":10,"splits":{"99":{"numerator":1,"denominator":2},"100":{"numerator":32,"denominator":43}}}"#.utf8)
        let settings = try JSONDecoder().decode(AppSettings.self, from: mixed)
        XCTAssertEqual(settings.split(for: 99), .fiftyFifty)
        XCTAssertEqual(settings.split(for: 100), .default)
        let changed = AppSettings(monitorSerial: 99, split: .ninetyTen, splits: settings.splits)
        XCTAssertEqual(changed.split(for: 99), .ninetyTen)
        XCTAssertEqual(changed.split(for: 100), .default)
    }

    @MainActor func testUnverifiedPrepareDoesNotContinueToSplit() throws {
        let (store, client, _, _) = try setup()
        store.setPresentationEnabled(true)
        try client.respond(ready(overrides: ["frames_ready": false]))
        XCTAssertEqual(client.commands.last, .prepare)
        XCTAssertFalse(store.state.preparingSplit); XCTAssertFalse(store.state.ready)
        XCTAssertTrue(store.state.error)
    }

    @MainActor func testCleanRollbackFaultAllowsExplicitRetryAfterStatus() throws {
        let (store, client, _, _) = try setup()
        store.setPresentationEnabled(true)
        try client.respond(["ok": false, "fault": "Cannot inspect windows. Native desktops restored."])
        XCTAssertFalse(store.state.canToggle)
        store.poll()
        try client.respond(["fault": "Cannot inspect windows. Native desktops restored."])
        XCTAssertTrue(store.state.canToggle)
        XCTAssertTrue(store.state.error)
        XCTAssertEqual(client.commands.filter { $0 == .prepare }.count, 1)
        store.poll() // A timer poll may already be in flight when the user retries.
        store.setPresentationEnabled(true)
        try client.respond(["fault": "Cannot inspect windows. Native desktops restored."])
        XCTAssertEqual(client.commands.filter { $0 == .prepare }.count, 2)
    }

    @MainActor func testPermissionDrivenExitAllowsOneIdleStatusRestart() throws {
        let (store, client, _, _) = try setup()
        store.poll()
        try client.respond(["screen_recording": false])
        store.grantPermissions()
        XCTAssertEqual(client.commands.last, .permissions)
        client.exit(0)
        XCTAssertEqual(client.starts, 2)
        XCTAssertEqual(client.commands.last, .status)
        try client.respond()
        XCTAssertTrue(store.state.canToggle)
        XCTAssertFalse(client.commands.contains(.prepare))
        client.exit(0)
        XCTAssertEqual(client.starts, 2)
    }

    @MainActor func testUnsupportedProviderExplainsDisabledActivation() throws {
        let (store, client, _, _) = try setup()
        store.poll()
        try client.respond(["attachment_available": false,
                            "message": "Output framework UUID differs from the reviewed ABI."])
        XCTAssertFalse(store.state.canToggle)
        XCTAssertEqual(store.state.message, "Output framework UUID differs from the reviewed ABI.")
        store.setPresentationEnabled(true)
        XCTAssertFalse(client.commands.contains(.prepare))
    }

    @MainActor func testQueuedEnableCancelledByMonitorReplacementOrRemoval() throws {
        for monitors in [[], [["id": 8, "serial": 99]]] as [[[String: Int]]] {
            let (store, client, _, _) = try setup()
            store.poll()
            store.setPresentationEnabled(true)
            XCTAssertTrue(store.state.preparingSplit)
            try client.respond(["monitors": monitors])
            XCTAssertEqual(client.commands, [.status, .status])
            XCTAssertFalse(store.state.preparingSplit)
            store.poll(); try client.respond()
            XCTAssertEqual(client.commands.filter { $0 == .prepare }.count, 0, "Reconnect never auto-enables")
        }
    }

    @MainActor func testPrepareReplyMustMatchCapturedMonitor() throws {
        let (store, client, _, _) = try setup()
        store.setPresentationEnabled(true)
        try client.respond(ready(overrides: ["monitors": [["id": 8, "serial": 99]]]))
        XCTAssertFalse(client.commands.contains(.split)); XCTAssertTrue(store.state.error)
    }

    @MainActor func testTimeoutKeepsMutationOwnedAndLateReplyCannotAutoSplit() throws {
        let (store, client, _, _) = try setup()
        store.setPresentationEnabled(true)
        client.timeout()
        XCTAssertTrue(store.state.unresolved); XCTAssertTrue(store.state.busy)
        store.refresh(); store.poll(); store.setPresentationEnabled(true)
        XCTAssertEqual(client.starts, 1); XCTAssertEqual(client.commands, [.status, .prepare])
        try client.respond(ready())
        XCTAssertFalse(store.state.unresolved); XCTAssertFalse(store.state.busy)
        XCTAssertEqual(client.commands.last, .prepare)
    }

    @MainActor func testCleanReleaseRestartRequiresQuitAcknowledgementAndObservedExit() throws {
        let (store, client, _, _) = try setup()
        store.setPresentationEnabled(true); try client.respond(ready()); try client.respond(ready("split"))
        store.release(); try client.respond(["renderer_restart_required": true])
        XCTAssertEqual(client.commands.last, .quit); XCTAssertEqual(client.starts, 1)
        try client.respond()
        XCTAssertEqual(client.starts, 1, "Acknowledgement alone cannot launch a second helper")
        client.exit()
        XCTAssertEqual(client.starts, 2); XCTAssertEqual(client.commands.last, .status)
        try client.respond()
        XCTAssertFalse(store.state.presentationEnabled); XCTAssertTrue(store.state.canToggle)
        XCTAssertEqual(client.commands.filter { $0 == .prepare }.count, 1)
    }

    @MainActor func testFailedQuitOrMissingAcknowledgementNeverRestartsRenderer() throws {
        for acknowledge in [false, true] {
            let (store, client, _, _) = try setup()
            store.poll(); try client.respond(["renderer_restart_required": true])
            XCTAssertEqual(client.commands.last, .quit)
            if acknowledge { try client.respond(["ok": false, "resources_retained": true, "error": "Cleanup failed"]) }
            client.exit()
            XCTAssertEqual(client.starts, 1)
            store.refresh()
            XCTAssertEqual(client.starts, 1)
        }
    }

    @MainActor func testReconnectReleasesAndRestartsIdleUntilNewToggle() throws {
        for fastReconnect in [false, true] {
            let (store, client, settings, _) = try setup()
            store.selectSplit(.fiftyFifty)
            let split = ["split": ["numerator": 1, "denominator": 2]]
            store.setPresentationEnabled(true)
            try client.respond(ready(overrides: split))
            try client.respond(ready("split", overrides: split))
            store.poll()
            var lost: [String: Any] = ["phase": "recovery-required", "resources_retained": true,
                "end_reason": "display-disconnected", "message": "Display disconnected. Releasing session…"]
            if !fastReconnect { lost["monitors"] = [] }
            try client.respond(lost)
            XCTAssertFalse(store.state.canToggle)
            XCTAssertFalse(store.state.presentationEnabled)
            XCTAssertFalse(store.state.error)
            XCTAssertTrue(store.state.message.contains("Releasing"))
            store.poll()
            try client.respond(["end_reason": "display-disconnected", "renderer_restart_required": true])
            XCTAssertEqual(client.commands.last, .quit)
            XCTAssertEqual(client.starts, 1)
            store.setPresentationEnabled(true)
            try client.respond(["end_reason": "display-disconnected"])
            XCTAssertEqual(client.starts, 1)
            client.exit()
            try client.respond(fastReconnect ? [:] : ["monitors": []])
            if !fastReconnect { store.poll(); try client.respond() }
            XCTAssertEqual(client.starts, 2)
            XCTAssertFalse(store.state.error)
            XCTAssertFalse(store.state.presentationEnabled)
            XCTAssertTrue(store.state.canToggle)
            XCTAssertEqual(client.commands.filter { $0 == .prepare }.count, 1)
            XCTAssertEqual(client.commands.filter { $0 == .split }.count, 1)
            XCTAssertEqual(settings.settings.split(for: 99), .fiftyFifty)
            store.setPresentationEnabled(true)
            XCTAssertEqual(client.commands.last, .prepare)
            XCTAssertEqual(client.requestedSplits.last!, .fiftyFifty)
            try client.respond(ready(overrides: split))
            try client.respond(ready("split", overrides: split))
            XCTAssertTrue(store.state.presentationEnabled)
        }
    }

    @MainActor func testDisconnectCancelsPrepareAndSplitRepliesWithoutFalseErrors() throws {
        for duringSplit in [false, true] {
            let (store, client, _, _) = try setup()
            store.setPresentationEnabled(true)
            if duringSplit { try client.respond(ready()) }
            try client.respond(["ok": false, "command_cancelled": true,
                "end_reason": "display-disconnected", "renderer_restart_required": true])
            XCTAssertEqual(client.commands.last, .quit)
            XCTAssertFalse(store.state.error)
            XCTAssertFalse(store.state.preparingSplit)
            try client.respond(); client.exit(); try client.respond()
            XCTAssertFalse(store.state.error)
            XCTAssertTrue(store.state.canToggle)
            XCTAssertEqual(client.commands.filter { $0 == .split }.count, duringSplit ? 1 : 0)
            XCTAssertEqual(client.commands.filter { $0 == .prepare }.count, 1)
        }
    }

    @MainActor func testDisconnectCleanupErrorClearsOnlyAfterVerifiedRelease() throws {
        let (store, client, _, _) = try setup()
        store.setPresentationEnabled(true); try client.respond(ready()); try client.respond(ready("split"))
        store.poll()
        try client.respond(["phase": "recovery-required", "resources_retained": true,
            "end_reason": "display-disconnected", "fault": "Capture stop failed"])
        XCTAssertTrue(store.state.error)
        XCTAssertEqual(client.starts, 1)
        store.poll()
        try client.respond(["phase": "recovery-required", "resources_retained": true,
            "end_reason": "display-disconnected"])
        XCTAssertTrue(store.state.error)
        store.poll()
        try client.respond(["end_reason": "display-disconnected", "renderer_restart_required": true])
        XCTAssertFalse(store.state.error)
        try client.respond(); client.exit(); try client.respond()
        XCTAssertFalse(store.state.error)
        XCTAssertTrue(store.state.canToggle)
    }

    @MainActor func testNormalDisconnectDoesNotErasePreferenceSaveFailure() throws {
        let (store, client, settings, _) = try setup()
        store.setPresentationEnabled(true); try client.respond(ready()); try client.respond(ready("split"))
        settings.failSave = true
        store.selectSplit(.fiftyFifty)
        try client.respond(ready("split", overrides: ["split": ["numerator": 1, "denominator": 2]]))
        store.poll()
        try client.respond(["end_reason": "display-disconnected", "renderer_restart_required": true])
        try client.respond(["end_reason": "display-disconnected"])
        client.exit(); try client.respond()
        XCTAssertTrue(store.state.message.contains("storage unavailable"))
        XCTAssertTrue(store.state.error)
    }

    @MainActor func testCleanupReasonCanChangeBeforeSuccessfulRelease() throws {
        let (store, client, _, _) = try setup()
        store.setPresentationEnabled(true); try client.respond(ready()); try client.respond(ready("split"))
        store.poll()
        try client.respond(["phase": "recovery-required", "resources_retained": true,
            "end_reason": "output-changed", "fault": "Capture stop failed"])
        let generation = store.state.sessionGeneration
        XCTAssertTrue(store.state.error)
        store.poll()
        try client.respond(["end_reason": "display-disconnected", "renderer_restart_required": true])
        XCTAssertFalse(store.state.error, "The same helper confirmed cleanup despite a refined reason")
        XCTAssertEqual(client.commands.last, .quit)
        try client.respond(["end_reason": "display-disconnected"])
        XCTAssertEqual(client.starts, 1, "Still wait for observed exit")
        client.exit(); try client.respond()
        XCTAssertEqual(store.state.sessionGeneration, generation + 1)
        XCTAssertFalse(store.state.error)
        XCTAssertTrue(store.state.canToggle)
        XCTAssertEqual(client.commands.filter { $0 == .prepare }.count, 1)
    }

    @MainActor func testLateDisconnectDoesNotHidePreservedPreparationFault() throws {
        let (store, client, _, _) = try setup()
        store.setPresentationEnabled(true)
        try client.respond(["ok": false, "phase": "recovery-required", "resources_retained": true,
            "fault": "Preparation failed; cleanup pending"])
        store.poll()
        try client.respond(["end_reason": "display-disconnected", "renderer_restart_required": true,
            "fault": "Preparation failed. Native desktops were restored."])
        try client.respond(["end_reason": "display-disconnected"])
        client.exit(); try client.respond()
        XCTAssertEqual(store.state.message, "Preparation failed. Native desktops were restored.")
        XCTAssertTrue(store.state.error)
        XCTAssertTrue(store.state.canToggle)
    }

    @MainActor func testNewLocalErrorDoesNotInheritCleanupErrorLifetime() throws {
        let (store, client, settings, _) = try setup()
        store.setPresentationEnabled(true); try client.respond(ready()); try client.respond(ready("split"))
        store.poll()
        try client.respond(["phase": "recovery-required", "resources_retained": true,
            "end_reason": "output-changed", "fault": "Capture stop failed"])
        store.poll()
        // Resources disappeared, but the helper has not confirmed an idle release.
        try client.respond(["phase": "recovery-required", "end_reason": "output-changed"])
        settings.failSave = true
        store.selectSplit(.fiftyFifty)
        XCTAssertTrue(store.state.message.contains("storage unavailable"))
        store.poll()
        try client.respond(["end_reason": "display-disconnected", "renderer_restart_required": true])
        try client.respond(["end_reason": "display-disconnected"])
        client.exit(); try client.respond()
        XCTAssertTrue(store.state.error)
        XCTAssertTrue(store.state.message.contains("storage unavailable"))
    }

    @MainActor func testQuitDuringPrepareCancelsSplitAndWaitsForRendererExit() throws {
        let (store, client, _, _) = try setup()
        var quitReady = false
        store.onQuitReady = { quitReady = true }
        store.setPresentationEnabled(true); store.requestQuit()
        try client.respond(ready())
        XCTAssertEqual(client.commands.last, .quit); XCTAssertFalse(client.commands.contains(.split))
        try client.respond(); XCTAssertFalse(quitReady)
        client.exit(); XCTAssertTrue(quitReady)
    }

    @MainActor func testPermissionsAreExplicitAndRecheckUsesCleanRestart() throws {
        let client = FakeClient()
        let store = SessionStore(client: client, persistence: MemorySettings(), clock: FakeClock())
        store.start(polling: false)
        try client.respond(["accessibility": false, "screen_recording": false])
        XCTAssertEqual(client.commands, [.status]); XCTAssertFalse(store.state.canToggle)
        store.grantPermissions(); XCTAssertEqual(client.commands.last, .permissions)
        try client.respond(["accessibility": false, "screen_recording": false])
        store.refresh(); XCTAssertEqual(client.commands.last, .quit)
        try client.respond(); client.exit(); try client.respond()
        XCTAssertEqual(client.starts, 2); XCTAssertTrue(store.state.permissionsGranted)
        XCTAssertFalse(client.commands.contains(.prepare))
    }

    @MainActor func testSelectionPersistsAndNewSessionUsesNewDisplayID() throws {
        let (store, client, persistence, _) = try setup()
        store.selectMonitor(serial: 99)
        XCTAssertEqual(persistence.settings.monitorSerial, 99)
        try client.respond(["monitors": [["id": 77, "serial": 99, "output_eligible": true]]])
        store.setPresentationEnabled(true)
        XCTAssertEqual(client.requests.last?.1, 77)
    }

    @MainActor func testIdenticalIdlePollDoesNotRewriteSemanticDiagnostics() throws {
        let client = FakeClient(); let diagnostics = RecordingDiagnostics()
        let store = SessionStore(client: client, persistence: MemorySettings(), clock: FakeClock(), diagnostics: diagnostics)
        store.start(polling: false); try client.respond()
        let initialCount = diagnostics.values.count
        for _ in 0..<3 { store.poll(); try client.respond() }
        XCTAssertEqual(diagnostics.values.count, initialCount)
    }

    @MainActor func testFaultPreservesRestorationContextAndUnknownFailureIsVisible() throws {
        let (store, client, _, _) = try setup()
        store.setPresentationEnabled(true)
        try client.respond(["ok": false, "error": "Original failure", "fault": "Restoration still pending", "resources_retained": true])
        XCTAssertEqual(store.state.message, "Restoration still pending")
        store.poll(); try client.respond(["resources_retained": true])
        XCTAssertEqual(store.state.message, "Restoration still pending")
        store.poll(); try client.respond(["renderer_restart_required": true,
            "fault": "Mail inspection failed. Native desktops restored."])
        XCTAssertEqual(client.commands.last, .quit)
        try client.respond(); client.exit(); try client.respond()
        XCTAssertTrue(store.state.canToggle)
        XCTAssertEqual(store.state.message, "Mail inspection failed. Native desktops restored.")
        store.setPresentationEnabled(true)
        XCTAssertFalse(store.state.error)
    }

    @MainActor func testQuitWhileRendererRestartAwaitsExitDoesNotLaunchReplacement() throws {
        let (store, client, _, _) = try setup()
        store.poll(); try client.respond(["renderer_restart_required": true])
        try client.respond()
        var quit = false
        store.onQuitReady = { quit = true }
        store.requestQuit()
        XCTAssertEqual(client.commands.filter { $0 == .quit }.count, 1)
        client.exit()
        XCTAssertTrue(quit); XCTAssertEqual(client.starts, 1)
    }

    @MainActor func testInstallationCheckIsStatusThenQuitAndReportsExit() throws {
        let client = FakeClient(); client.automaticallyRespond = true
        var report: [String: Any] = [:]
        let check = InstallationCheck(client: client, helper: URL(fileURLWithPath: "/missing/Screen Quick Split Helper.app"),
                                      timeout: 1, output: { report = $0 })
        XCTAssertEqual(check.run(), 0)
        XCTAssertEqual(client.commands, [.status, .quit])
        XCTAssertEqual(report["display_preparation_requested"] as? Bool, false)
        XCTAssertEqual(report["quit_confirmed"] as? Bool, true)
        XCTAssertEqual(report["renderer_exit_observed"] as? Bool, true)
        XCTAssertEqual(report["runtime"] as? String, "native-swift-appkit")
    }

    @MainActor func testExistingSettingsAndInstanceLockRemainCompatible() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("sqs-state-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = Data("{\"schema\":1,\"service_tag\":\"ABC1234\",\"monitor_serial\":99}".utf8)
        try original.write(to: directory.appendingPathComponent("settings.json"))
        let persistence = FileSettings(directory: directory)
        let settings = try persistence.load()
        XCTAssertEqual(settings.monitorSerial, 99); XCTAssertEqual(settings.serviceTag, "ABC1234")
        try persistence.save(AppSettings(serviceTag: settings.serviceTag, monitorSerial: 77))
        XCTAssertEqual(try persistence.load().monitorSerial, 77)
        let lock = try InstanceLock(directory: directory)
        XCTAssertThrowsError(try InstanceLock(directory: directory))
        withExtendedLifetime(lock) {}
    }

    @MainActor func testFIFOReaderCorrelatesFragmentedRepliesBeforeObservedExit() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("sqs-fifo-test-\(UUID().uuidString)")
        let bundle = directory.appendingPathComponent("Screen Quick Split Helper.app")
        let binary = bundle.appendingPathComponent("Contents/MacOS/ScreenQuickSplitHelper")
        try FileManager.default.createDirectory(at: binary.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: binary)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)
        let observer = directory.appendingPathComponent("fake-open")
        // Standalone test peer only; it neither launches AppKit nor calls display APIs.
        let script = #"""
        #!/bin/sh
        exec /usr/bin/python3 - "$@" <<'PY'
        import json, os, sys
        args = sys.argv[1:]
        # Require background, independent LaunchServices ownership and exit tracking.
        assert all(flag in args for flag in ('-W', '-n', '-g'))
        assert os.path.isdir(args[-1])
        incoming = os.open(args[args.index('-i') + 1], os.O_RDONLY)
        outgoing = os.open(args[args.index('-o') + 1], os.O_WRONLY)
        with os.fdopen(incoming) as stream:
            for line in stream:
                request = json.loads(line)
                reply = dict(id=request['id'], protocol=1, ok=True, backend='native-session',
                    phase='idle', stage='idle', busy=False, ready=False, mode='unknown',
                    attachment='unavailable', attachment_available=True, frames_ready=False,
                    resources_retained=False, renderer_restart_required=False,
                    accessibility=True, screen_recording=True, monitors=[], message='Idle')
                if request['command'] == 'status':
                    unrelated = dict(reply, id=reply['id'] + 100)
                    os.write(outgoing, (json.dumps(unrelated) + '\n').encode())
                payload = (json.dumps(reply) + '\n').encode()
                os.write(outgoing, payload[:17])
                os.write(outgoing, payload[17:])
                if request['command'] == 'quit':
                    break
        os.close(outgoing)
        PY
        """#
        try Data(script.utf8).write(to: observer)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: observer.path)
        let client = FIFOClient(helperBundle: bundle, stateDirectory: directory, observerExecutable: observer)
        var report: [String: Any] = [:]
        let check = InstallationCheck(client: client, helper: bundle, timeout: 5, output: { report = $0 })
        XCTAssertEqual(check.run(), 0)
        XCTAssertEqual(report["renderer_exit_observed"] as? Bool, true)
        XCTAssertEqual(report["quit_confirmed"] as? Bool, true)
        XCTAssertFalse(client.running)
        XCTAssertNil(client.pending)
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: directory.path).contains { $0.hasPrefix("ipc-") })
    }
}
