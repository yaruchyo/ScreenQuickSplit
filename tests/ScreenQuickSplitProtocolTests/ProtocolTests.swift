import Foundation
#if canImport(XCTest)
import XCTest
#endif
@testable import ScreenQuickSplitProtocol

final class ProtocolTests: XCTestCase {
    private func payload(_ replacements: [String: Any] = [:]) throws -> Data {
        var value: [String: Any] = ["id": 1, "protocol": 1, "ok": true, "backend": "native-session",
            "phase": "idle", "stage": "idle", "busy": false, "ready": false, "mode": "unknown",
            "attachment": "unavailable", "attachment_available": true, "frames_ready": false,
            "resources_retained": false, "renderer_restart_required": false,
            "accessibility": true, "screen_recording": true, "monitors": [["id": 7, "serial": 99]],
            "message": "Idle"]
        value.merge(replacements) { _, new in new }
        return try JSONSerialization.data(withJSONObject: value)
    }

    func testRejectsCoercedBooleanAndEnvelopeFields() throws {
        for key in ["ok", "busy", "ready", "frames_ready", "resources_retained", "renderer_restart_required",
                    "accessibility", "screen_recording", "attachment_available"] {
            XCTAssertThrowsError(try SessionReply.decode(payload([key: "false"])), key)
            XCTAssertThrowsError(try SessionReply.decode(payload([key: 1])), key)
        }
        for key in ["id", "protocol"] {
            XCTAssertThrowsError(try SessionReply.decode(payload([key: true])), key)
        }
        XCTAssertThrowsError(try SessionReply.decode(payload(["protocol": 2])))
        XCTAssertThrowsError(try SessionReply.decode(payload(["id": 0])))
    }

    func testMissingReadinessFieldFailsClosedButDiagnosticsAreOptional() throws {
        var value = try XCTUnwrap(JSONSerialization.jsonObject(with: payload()) as? [String: Any])
        value.removeValue(forKey: "frames_ready")
        XCTAssertThrowsError(try SessionReply.decode(JSONSerialization.data(withJSONObject: value)))
        let reply = try SessionReply.decode(payload(["diagnostic": ["new_field": [1, 2, 3]]]))
        XCTAssertFalse(reply.verifiedReady)
    }

    func testReadinessRequiresCompleteAttachedSession() throws {
        let ready: [String: Any] = ["phase": "ready", "ready": true, "mode": "split", "attachment": "attached",
                                   "frames_ready": true, "resources_retained": true]
        XCTAssertTrue(try SessionReply.decode(payload(ready)).verifiedReady)
        for (key, value) in ["frames_ready": false, "resources_retained": false, "renderer_restart_required": true] {
            var invalid = ready; invalid[key] = value
            XCTAssertFalse(try SessionReply.decode(payload(invalid)).verifiedReady)
        }
    }

    func testCancelledActivationIsNotSuccessAndNeverHidesCleanupFailure() throws {
        let cancellation: [String: Any] = ["ok": false, "command_cancelled": true,
            "end_reason": "display-disconnected", "renderer_restart_required": true]
        let reply = try SessionReply.decode(payload(cancellation))
        XCTAssertFalse(reply.ok); XCTAssertFalse(reply.verifiedReady)
        XCTAssertNil(reply.failure)
        XCTAssertEqual(reply.endReason, .displayDisconnected)
        var failed = cancellation; failed["fault"] = "Capture stop failed"
        XCTAssertEqual(try SessionReply.decode(payload(failed)).failure, "Capture stop failed")
        XCTAssertNotNil(try SessionReply.decode(payload(["ok": false, "command_cancelled": true])).failure)
        XCTAssertNil(try SessionReply.decode(payload()).endReason)
    }

    func testFragmentationAndMultipleFrames() throws {
        var framer = JSONLineFramer(maximumFrameBytes: 20)
        XCTAssertEqual(try framer.append(Data("{\"id\":".utf8)), [])
        XCTAssertEqual(try framer.append(Data("1}\n{}\npar".utf8)), [Data("{\"id\":1}".utf8), Data("{}".utf8)])
        XCTAssertEqual(try framer.append(Data("tial\n".utf8)), [Data("partial".utf8)])
    }

    func testBoundsApplyToCompleteAndIncompleteFrames() throws {
        var complete = JSONLineFramer(maximumFrameBytes: 4)
        XCTAssertThrowsError(try complete.append(Data("12345\n".utf8)))
        var fragmented = JSONLineFramer(maximumFrameBytes: 4)
        _ = try fragmented.append(Data("1234".utf8))
        XCTAssertThrowsError(try fragmented.append(Data("5".utf8)))
        var exact = JSONLineFramer(maximumFrameBytes: 4)
        XCTAssertEqual(try exact.append(Data("1234\n".utf8)), [Data("1234".utf8)])
    }

    func testCorrelationIgnoresUnknownIDAndKeepsOperationUnresolved() throws {
        var correlation = RequestCorrelation()
        let request = try correlation.begin(.prepare, displayID: 7)
        XCTAssertNil(correlation.accept(try SessionReply.decode(payload(["id": request.id + 1]))))
        XCTAssertEqual(correlation.pending, request)
        XCTAssertThrowsError(try correlation.begin(.split))
        XCTAssertEqual(correlation.accept(try SessionReply.decode(payload(["id": request.id]))), request)
        XCTAssertNil(correlation.pending)
        let next = try correlation.begin(.status)
        XCTAssertGreaterThan(next.id, request.id)
        XCTAssertNil(correlation.accept(try SessionReply.decode(payload(["id": request.id]))))
        correlation.processExited()
        XCTAssertNil(correlation.pending)
    }

    func testRequestWireCompatibility() throws {
        let data = try SessionRequest(id: 3, command: .prepare, displayID: 42).frame()
        XCTAssertEqual(data.last, 10)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["id"] as? Int, 3)
        XCTAssertEqual(json["command"] as? String, "prepare")
        XCTAssertEqual(json["display_id"] as? Int, 42)
        XCTAssertEqual(try SessionRequest.decode(data).displayID, 42)
        for value in [
            #"{"id":true,"command":"status"}"#,
            #"{"id":1,"command":"prepare","display_id":true}"#,
            #"{"id":1,"command":"prepare","display_id":0}"#,
            #"{"id":1,"command":"prepare"}"#,
            #"{"id":1,"command":"configure-display"}"#,
            #"{"id":1,"command":"configure-display","display_id":0}"#,
            #"{"id":1,"command":"unsupported"}"#,
            #"{"id":1,"command":"split","split":{"numerator":1,"denominator":0}}"#,
            #"{"id":1,"command":"split","split":{"numerator":-1,"denominator":100}}"#,
            #"{"id":1,"command":"split","split":{"numerator":100,"denominator":100}}"#,
            #"{"id":1,"command":"split","split":{"numerator":1,"denominator":999999999}}"#,
        ] {
            XCTAssertThrowsError(try SessionRequest.decode(Data(value.utf8)))
        }
        let resize = try SessionRequest.decode(SessionRequest(id: 4, command: .split,
                                                              split: .seventyFourTwentySix).frame())
        XCTAssertEqual(resize.split?.presentationWidth(totalWidth: 3440), 2560)
        XCTAssertEqual(resize.split?.privateWidth(totalWidth: 3440), 880)
        XCTAssertEqual(try SessionRequest.decode(SessionRequest(id: 5, command: .configureDisplay, displayID: 7).frame()).command, .configureDisplay)
        XCTAssertEqual(try SessionRequest.decode(SessionRequest(id: 6, command: .restoreDisplay).frame()).command, .restoreDisplay)
        for width in [1920, 2560, 3440, 3441, 5120] {
            for ratio in [SplitConfiguration.default, .fiftyFifty, .ninetyTen, .custom(fraction: 0.6345)] {
                XCTAssertEqual(ratio.presentationWidth(totalWidth: width) + ratio.privateWidth(totalWidth: width), width)
            }
        }
    }
}
