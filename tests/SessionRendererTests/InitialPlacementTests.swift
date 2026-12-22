import XCTest
import CoreGraphics
import SessionCore
@testable import ScreenQuickSplitHelper

@MainActor
final class InitialPlacementTests: XCTestCase {
    func testRecordedOverflowRequestsTheVerifiedClampedPosition() {
        let desktop = CGRect(x: 0, y: 0, width: 3440, height: 1440)
        let frame = SessionWindowMemory.initialFrame(local: CGRect(x: 1961, y: 30, width: 1499, height: 1195),
                                                     destination: desktop, relocating: true)
        XCTAssertEqual(frame, CGRect(x: 1941, y: 30, width: 1499, height: 1195))
        XCTAssertEqual(WindowPlacementAcceptance.evaluate(actual: frame, requested: frame, destination: desktop), .exact)
    }

    func testOptionalLaptopIntentAndContainedTargetsArePreserved() {
        let desktop = CGRect(x: -1512, y: 666, width: 1512, height: 982)
        let local = CGRect(x: -20, y: 15, width: 800, height: 600)
        XCTAssertEqual(SessionWindowMemory.initialFrame(local: local, destination: desktop, relocating: false),
                       local.offsetBy(dx: desktop.minX, dy: desktop.minY))
        let contained = CGRect(x: 20, y: 15, width: 800, height: 600)
        XCTAssertEqual(SessionWindowMemory.initialFrame(local: contained, destination: desktop, relocating: true),
                       contained.offsetBy(dx: desktop.minX, dy: desktop.minY))
    }

    func testDirectSplitFitsWideDellWindowWithoutChangingLaptopWindow() {
        let desktop = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let local = CGRect(x: 0, y: 30, width: 2647, height: 1410)
        let frame = SessionWindowMemory.initialFrame(local: local, destination: desktop,
                                                      relocating: true, physicalWidth: 3440)
        XCTAssertEqual(frame, CGRect(x: 0, y: 30, width: 2560, height: 1410))
        XCTAssertEqual(WindowPlacementAcceptance.evaluate(actual: frame, requested: frame, destination: desktop), .exact)
        XCTAssertNil(WindowPlacementAcceptance.evaluate(actual: local, requested: frame, destination: desktop))
        XCTAssertEqual(SessionWindowMemory.initialFrame(local: local, destination: desktop,
                                                        relocating: false, physicalWidth: 3440), local)
    }

    func testEvacuationRestoresFittedWideWindowAndStopsRightwardRatchet() {
        let pres = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let dell = CGRect(x: 1512, y: 208, width: 3440, height: 1440)
        let dellUsable = CGRect(x: 1512, y: 238, width: 3440, height: 1410)
        // Unfitted window on Presentation keeps its exact display-local X and Y (no stretch or +30px menu-bar drift).
        let unmoved = SessionWindowMemory.evacuationFrame(
            windowFrame: CGRect(x: 465, y: 314, width: 1211, height: 949),
            sourceBounds: pres, targetDisplayBounds: dell, targetUsableBounds: dellUsable, privateWindow: false)
        XCTAssertEqual(unmoved, CGRect(x: 1512 + 465, y: 208 + 314, width: 1211, height: 949))
        // Wide window shrunk during Direct Split restores its original Dell width if user left it alone.
        let restored = SessionWindowMemory.evacuationFrame(
            windowFrame: CGRect(x: 0, y: 30, width: 2560, height: 1410),
            sourceBounds: pres, targetDisplayBounds: dell, targetUsableBounds: dellUsable, privateWindow: false,
            fittedOriginal: CGRect(x: 0, y: 30, width: 2647, height: 1410),
            fittedTemporary: CGRect(x: 0, y: 30, width: 2560, height: 1410))
        XCTAssertEqual(restored, CGRect(x: 1512, y: 238, width: 2647, height: 1410))
        // User-moved window does NOT snap back to stale fittedOriginal.
        let userMoved = SessionWindowMemory.evacuationFrame(
            windowFrame: CGRect(x: 100, y: 30, width: 1800, height: 1000),
            sourceBounds: pres, targetDisplayBounds: dell, targetUsableBounds: dellUsable, privateWindow: false,
            fittedOriginal: CGRect(x: 0, y: 30, width: 2647, height: 1410),
            fittedTemporary: CGRect(x: 0, y: 30, width: 2560, height: 1410))
        XCTAssertEqual(userMoved, CGRect(x: 1612, y: 238, width: 1800, height: 1000))
    }

    func testParkedWindowStoreIsOneShotScopedByMonitorAndBootSession() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sqs-park-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ParkedWindowStore(directory: dir, bootSession: { "BOOT-A" })
        let record = ParkedWindowRecord(pid: 42, windowID: 9001,
            privateLocal: [20, 40, 800, 1000], laptopLocal: [100, 80, 800, 800],
            monitorSerial: 777, bootSession: "BOOT-A")
        store.save([record])
        // Different monitor serial rejects and consumes (one-shot).
        XCTAssertTrue(store.consume(monitorSerial: 888).isEmpty)
        XCTAssertTrue(store.consume(monitorSerial: 777).isEmpty)
        // Matching monitor and boot session returns record once, then empties.
        store.save([record])
        XCTAssertEqual(store.consume(monitorSerial: 777), [record])
        XCTAssertTrue(store.consume(monitorSerial: 777).isEmpty)
        // Different boot session rejects.
        store.save([record])
        let rebooted = ParkedWindowStore(directory: dir, bootSession: { "BOOT-B" })
        XCTAssertTrue(rebooted.consume(monitorSerial: 777).isEmpty)
        // Restored Private frame fits cleanly into a narrower Private desktop.
        let fitted = SessionWindowMemory.restoredPrivateFrame(
            local: CGRect(x: 100, y: 40, width: 800, height: 1000),
            destination: CGRect(x: 2800, y: 0, width: 640, height: 1440))
        XCTAssertEqual(fitted, CGRect(x: 2800, y: 40, width: 640, height: 1000))
    }

    func testParkedWindowStoreRejectsReadableByOthers() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ParkedWindowStore(directory: dir, bootSession: { "test" })
        store.save([ParkedWindowRecord(pid: 42, windowID: 1, privateLocal: [0, 0, 100, 100],
                                      laptopLocal: [10, 10, 100, 100], monitorSerial: 77, bootSession: "test")])
        let file = dir.appendingPathComponent("parked-windows.json")
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        XCTAssertTrue(store.consume(monitorSerial: 77).isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testOversizedRequiredWindowStillFailsContainment() {
        let desktop = CGRect(x: 0, y: 0, width: 3440, height: 1440)
        let frame = SessionWindowMemory.initialFrame(local: CGRect(x: 100, y: 20, width: 4000, height: 1600),
                                                     destination: desktop, relocating: true)
        XCTAssertEqual(frame.size, CGSize(width: 4000, height: 1600))
        XCTAssertNil(WindowPlacementAcceptance.evaluate(actual: frame, requested: frame, destination: desktop))
    }
}
