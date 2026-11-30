// The Command Line Tools SDK omits XCTest. These assertions let the same
// hardware-free test methods run as a small swiftc executable in that environment.
// On Xcode installations SwiftPM uses the real XCTest suite unchanged.
#if !canImport(XCTest)
import Foundation

class XCTestCase {}
struct TestFailure: Error {}
func XCTUnwrap<T>(_ value: T?, file: StaticString = #file, line: UInt = #line) throws -> T {
    guard let value else { assertionFailure("Expected non-nil value", file: file, line: line); throw TestFailure() }
    return value
}
func XCTAssertTrue(_ expression: @autoclosure () throws -> Bool, _ message: String = "",
                   file: StaticString = #file, line: UInt = #line) {
    let value = try! expression(); precondition(value, "Expected true: \(message)", file: file, line: line)
}
func XCTAssertFalse(_ expression: @autoclosure () throws -> Bool, _ message: String = "",
                    file: StaticString = #file, line: UInt = #line) {
    let value = try! expression(); precondition(!value, "Expected false: \(message)", file: file, line: line)
}
func XCTAssertEqual<T: Equatable>(_ lhs: @autoclosure () throws -> T, _ rhs: @autoclosure () throws -> T,
                                  _ message: String = "", file: StaticString = #file, line: UInt = #line) {
    let a = try! lhs(); let b = try! rhs()
    precondition(a == b, "Expected \(a) == \(b): \(message)", file: file, line: line)
}
func XCTAssertEqual(_ lhs: Double, _ rhs: Double, accuracy: Double,
                     file: StaticString = #file, line: UInt = #line) {
    precondition(abs(lhs - rhs) <= accuracy, "Expected \(lhs) ~= \(rhs)", file: file, line: line)
}
func XCTAssertNil<T>(_ value: @autoclosure () throws -> T?, _ message: String = "",
                     file: StaticString = #file, line: UInt = #line) {
    let result = try! value(); precondition(result == nil, "Expected nil: \(message)", file: file, line: line)
}
func XCTAssertGreaterThan<T: Comparable>(_ lhs: T, _ rhs: T, file: StaticString = #file, line: UInt = #line) {
    precondition(lhs > rhs, "Expected \(lhs) > \(rhs)", file: file, line: line)
}
func XCTAssertThrowsError<T>(_ expression: @autoclosure () throws -> T, _ message: String = "",
                            file: StaticString = #file, line: UInt = #line) {
    do { _ = try expression() } catch { return }
    preconditionFailure("Expected error: \(message)", file: file, line: line)
}
func XCTFail(_ message: String = "", file: StaticString = #file, line: UInt = #line) {
    preconditionFailure(message, file: file, line: line)
}
func XCTAssertNoThrow<T>(_ expression: @autoclosure () throws -> T, _ message: String = "",
                        file: StaticString = #file, line: UInt = #line) {
    do { _ = try expression() }
    catch { preconditionFailure("Unexpected error: \(error) \(message)", file: file, line: line) }
}
func XCTAssertNotEqual<T: Equatable>(_ lhs: T, _ rhs: T, _ message: String = "",
                                    file: StaticString = #file, line: UInt = #line) {
    precondition(lhs != rhs, "Unexpected equality: \(message)", file: file, line: line)
}
func XCTAssertNotNil<T>(_ value: T?, _ message: String = "",
                       file: StaticString = #file, line: UInt = #line) {
    precondition(value != nil, "Unexpected nil: \(message)", file: file, line: line)
}
#endif

#if CLT_PROTOCOL_TESTS
@main enum ProtocolTestRunner {
    static func main() throws {
        let tests = ProtocolTests()
        try tests.testRejectsCoercedBooleanAndEnvelopeFields()
        try tests.testMissingReadinessFieldFailsClosedButDiagnosticsAreOptional()
        try tests.testReadinessRequiresCompleteAttachedSession()
        try tests.testCancelledActivationIsNotSuccessAndNeverHidesCleanupFailure()
        try tests.testFragmentationAndMultipleFrames()
        try tests.testBoundsApplyToCompleteAndIncompleteFrames()
        try tests.testCorrelationIgnoresUnknownIDAndKeepsOperationUnresolved()
        try tests.testRequestWireCompatibility()
        print("ScreenQuickSplitProtocol: 8 hardware-free tests passed")
    }
}
#endif
