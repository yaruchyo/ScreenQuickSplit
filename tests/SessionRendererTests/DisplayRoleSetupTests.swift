import XCTest
import Foundation
import SessionCore
@testable import ScreenQuickSplitHelper

final class DisplayRoleSetupTests: XCTestCase {
    private func sandbox(_ body: (URL, URL) throws -> Void) throws {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("build/setup-tests/display-setup-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(root.appendingPathComponent("receipt"), root.appendingPathComponent("override.plist"))
    }

    private func shell(_ command: String) throws {
        // Runs only the production command redirected to this test's temp folder;
        // no administrator request and no /Library paths.
        let process = Process(); process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
        try process.run(); process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw SplitError("Test shell failed.") }
    }

    func testExistingOverrideRoundTripPreservesBytesPermissionsAndFirstBackup() throws {
        try sandbox { receipt, target in
            let original = try PropertyListSerialization.data(fromPropertyList: ["UserSetting": "retained"], format: .xml, options: 0)
            try original.write(to: target)
            try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: target.path)
            let setup = DisplayRoleSetup(receipt: receipt, target: target, authorize: shell)
            try setup.withLock {
                let state = try setup.prepare()
                // Test user owns the sandbox; avoid root ownership in this simulated install.
                let testSetup = DisplayRoleSetup(receipt: receipt, target: target, authorize: { command in
                    try self.shell(command.replacingOccurrences(of: "/usr/sbin/chown 0:0", with: "/usr/sbin/chown \(getuid()):\(getgid())"))
                })
                try testSetup.apply(state, restore: false)
                XCTAssertNotEqual(try Data(contentsOf: target), original)
                XCTAssertEqual(try Data(contentsOf: receipt.appendingPathComponent("original.plist")), original)
                try testSetup.apply(testSetup.prepare(), restore: false)
                try testSetup.apply(testSetup.load(), restore: true)
                XCTAssertEqual(try Data(contentsOf: target), original)
                XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: target.path)[.posixPermissions] as? Int, 0o640)
                XCTAssertEqual(try testSetup.load().phase, "restored")
                try testSetup.apply(testSetup.prepare(), restore: false)
                XCTAssertEqual(try Data(contentsOf: receipt.appendingPathComponent("original.plist")), original)
            }
        }
    }

    func testAbsentOriginalRestoreRemovesOnlyOwnedOverride() throws {
        try sandbox { receipt, originalTarget in
            let existingParent = originalTarget.deletingLastPathComponent()
            try FileManager.default.setAttributes([.posixPermissions: 0o750], ofItemAtPath: existingParent.path)
            let target = existingParent.appendingPathComponent("Overrides/DisplayVendorID-10ac/DisplayProductID-a243")
            let setup = DisplayRoleSetup(receipt: receipt, target: target, authorize: { command in
                try self.shell(command.replacingOccurrences(of: "/usr/sbin/chown 0:0", with: "/usr/sbin/chown \(getuid()):\(getgid())"))
            })
            try setup.withLock {
                let prepared = try setup.prepare()
                let json = try JSONSerialization.jsonObject(with: Data(contentsOf: receipt.appendingPathComponent("state.json"))) as! [String: Any]
                for key in ["original_sha256", "original_uid", "original_gid", "original_mode"] {
                    XCTAssertTrue(json[key] is NSNull, "Python receipt compatibility: \(key)")
                }
                try setup.apply(prepared, restore: false)
                XCTAssertTrue(FileManager.default.fileExists(atPath: target.path))
                for directory in [target.deletingLastPathComponent(), existingParent.appendingPathComponent("Overrides")] {
                    XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: directory.path)[.posixPermissions] as? Int,
                                   0o755, "New system directories must be traversable by the unprivileged helper")
                }
                XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: existingParent.path)[.posixPermissions] as? Int,
                               0o750, "Existing directory permissions must be preserved")
                XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: target.path)[.posixPermissions] as? Int, 0o644)
                try setup.apply(setup.load(), restore: true)
                XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
                XCTAssertEqual(try setup.load().phase, "restored")
            }
        }
    }

    func testCancelledAuthorizationRetainsPreparedReceiptForRetry() throws {
        try sandbox { receipt, target in
            var calls = 0
            let setup = DisplayRoleSetup(receipt: receipt, target: target, authorize: { _ in
                calls += 1; throw SplitError("Cancelled")
            })
            try setup.withLock {
                let prepared = try setup.prepare()
                XCTAssertThrowsError(try setup.apply(prepared, restore: false))
                XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
                XCTAssertEqual(try setup.load().phase, "prepared")
                XCTAssertEqual(calls, 1)
            }
        }
    }

    func testModifiedOverrideAndCorruptBackupNeverAuthorize() throws {
        try sandbox { receipt, target in
            let original = try PropertyListSerialization.data(fromPropertyList: ["Existing": true], format: .xml, options: 0)
            try original.write(to: target)
            var calls = 0
            let setup = DisplayRoleSetup(receipt: receipt, target: target, authorize: { _ in calls += 1 })
            try setup.withLock {
                let prepared = try setup.prepare()
                try Data("another tool".utf8).write(to: target)
                XCTAssertThrowsError(try setup.apply(prepared, restore: false))
                XCTAssertEqual(calls, 0)
                try Data("corrupted backup".utf8).write(to: receipt.appendingPathComponent("original.plist"))
                XCTAssertThrowsError(try setup.load())
                XCTAssertEqual(calls, 0)
            }
        }
    }

    func testSymlinkAndConcurrentSetupAreRejected() throws {
        try sandbox { receipt, target in
            let setup = DisplayRoleSetup(receipt: receipt, target: target, authorize: { _ in XCTFail("Must not authorize") })
            try setup.withLock {
                let other = DisplayRoleSetup(receipt: receipt, target: target)
                XCTAssertThrowsError(try other.withLock { try other.prepare() })
                try FileManager.default.createSymbolicLink(at: target, withDestinationURL: target.deletingLastPathComponent().appendingPathComponent("missing"))
                XCTAssertThrowsError(try setup.prepare())
            }
        }
    }

    func testCrashAfterSystemWriteCanFinishReceiptWithoutSecondAuthorization() throws {
        try sandbox { receipt, target in
            let setup = DisplayRoleSetup(receipt: receipt, target: target, authorize: { _ in XCTFail("Already installed") })
            try setup.withLock {
                let prepared = try setup.prepare()
                try Data(contentsOf: receipt.appendingPathComponent("television.plist")).write(to: target)
                try setup.apply(prepared, restore: false)
                XCTAssertEqual(try setup.load().phase, "installed")
            }
        }
    }

    func testAuthorizationRechecksTargetAfterPromptAndPreservesPythonReceiptFields() throws {
        try sandbox { receipt, target in
            let setup = DisplayRoleSetup(receipt: receipt, target: target, authorize: { command in
                // A concurrent tool changes the destination while approval is pending.
                try Data("external configuration".utf8).write(to: target)
                try self.shell(command)
            })
            try setup.withLock {
                let prepared = try setup.prepare()
                let path = receipt.appendingPathComponent("state.json")
                var json = try JSONSerialization.jsonObject(with: Data(contentsOf: path)) as! [String: Any]
                json["baseline"] = ["existing_python_receipt": true]
                json["original_sha256"] = NSNull()
                json["original_uid"] = NSNull()
                json["original_gid"] = NSNull()
                json["original_mode"] = NSNull()
                try JSONSerialization.data(withJSONObject: json).write(to: path)
                XCTAssertEqual(try setup.load(), prepared)
                XCTAssertThrowsError(try setup.apply(prepared, restore: false))
                XCTAssertEqual(try Data(contentsOf: target), Data("external configuration".utf8))
                try FileManager.default.removeItem(at: target)
                // Simulate a completed write with the phase update interrupted.
                try Data(contentsOf: receipt.appendingPathComponent("television.plist")).write(to: target)
                try setup.apply(prepared, restore: false)
                let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: path)) as! [String: Any]
                XCTAssertEqual((saved["baseline"] as? [String: Bool])?["existing_python_receipt"], true)
            }
        }
    }
}
