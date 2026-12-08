import XCTest
import ApplicationServices
import SessionCore
@testable import ScreenQuickSplitHelper

final class WindowInspectionTests: XCTestCase {
    private enum Failure: Error { case noValue, cannotComplete }

    func testFinderScrollAreaDoesNotRequireAWindowSubrole() throws {
        var attributes: [String] = []
        let managed = try AXWindowClassification.isManaged { key in
            attributes.append(key)
            if key == kAXRoleAttribute { return kAXScrollAreaRole }
            throw Failure.noValue
        }
        XCTAssertFalse(managed)
        XCTAssertEqual(attributes, [kAXRoleAttribute])
    }

    func testStandardWindowsAndDialogsRemainManaged() throws {
        for subrole in [kAXStandardWindowSubrole, kAXDialogSubrole] {
            XCTAssertTrue(try AXWindowClassification.isManaged {
                $0 == kAXRoleAttribute ? kAXWindowRole : subrole
            })
        }
    }

    func testUnreadableRealWindowSubroleStillFailsClosed() {
        XCTAssertThrowsError(try AXWindowClassification.isManaged { key in
            if key == kAXRoleAttribute { return kAXWindowRole }
            throw Failure.noValue
        })
    }

    func testUnreadableRoleIsNotTreatedAsANonWindow() {
        XCTAssertThrowsError(try AXWindowClassification.isManaged { _ in throw Failure.cannotComplete })
    }

    func testNonstandardWindowIsNotMoved() throws {
        XCTAssertFalse(try AXWindowClassification.isManaged {
            $0 == kAXRoleAttribute ? kAXWindowRole : kAXFloatingWindowSubrole
        })
    }

    private let desktop = CGRect(x: 0, y: 0, width: 3440, height: 1440)
    private let laptop = CGRect(x: -1512, y: 666, width: 1512, height: 982)

    private func record(id: CGWindowID, frame: CGRect, layer: Int = 0) -> [String: Any] {
        [kCGWindowNumber as String: id, kCGWindowOwnerPID as String: pid_t(42),
         kCGWindowLayer as String: layer, kCGWindowBounds as String: frame.dictionaryRepresentation]
    }

    func testMenuBarSurfacesDoNotBecomeRequiredApplicationWindows() {
        let bar = CGRect(x: 0, y: 0, width: 3440, height: 30)
        let records = [record(id: 1, frame: bar),
                       record(id: 2, frame: CGRect(x: 50, y: 100, width: 600, height: 30)),
                       record(id: 3, frame: CGRect(x: 0, y: 20, width: 600, height: 100)),
                       record(id: 4, frame: desktop, layer: 3)]
        XCTAssertEqual(VisibleWindow.candidates(records, menuBars: [bar]).map(\.id), [2, 3])
        // A height-only heuristic would incorrectly drop the short real window.
        XCTAssertEqual(VisibleWindow.candidates([record(id: 1, frame: bar)], menuBars: []).map(\.id), [1])
    }

    func testUnchangedPresentationWindowDoesNotNeedAccessibilityToSplit() throws {
        let full = SessionDesktopLayout(mode: .full, presentation: desktop, privateDesktop: desktop,
                                        laptop: laptop, primary: .presentation)
        let requirement = try XCTUnwrap(full.windowRequirement(.presentation, to: full.converted(to: .split)))
        XCTAssertFalse(requirement.requiresMove(CGRect(x: 20, y: 30, width: 1200, height: 800)))
        XCTAssertTrue(requirement.requiresMove(CGRect(x: 2200, y: 30, width: 1200, height: 800)))
        // Touching the desktop edge is not an overlap.
        XCTAssertFalse(requirement.requiresMove(CGRect(x: -500, y: 700, width: 500, height: 300)))
    }

    func testPrivateRemovalAndOriginChangesAlwaysRequireRelocation() throws {
        let full = SessionDesktopLayout(mode: .full, presentation: desktop, privateDesktop: desktop,
                                        laptop: laptop, primary: .presentation)
        let split = full.converted(to: .split)
        let removal = try XCTUnwrap(split.windowRequirement(.privateDesktop, to: full))
        XCTAssertTrue(removal.requiresMove(CGRect(x: 2600, y: 50, width: 200, height: 200)))
        var moved = split
        moved.presentation.origin.x = 100
        let originChange = try XCTUnwrap(split.windowRequirement(.presentation, to: moved))
        XCTAssertTrue(originChange.requiresMove(CGRect(x: 200, y: 50, width: 200, height: 200)))
        XCTAssertNil(split.windowRequirement(.presentation, to: full))
    }

    /// Fake AX elements are identity handles only. All attribute reads below are
    /// supplied in memory; these tests never message another application.
    private func inspect(frames: [CGRect], failures: [Int: String] = [:],
                         excludedRegions: [CGRect] = [],
                         previous: AXApplicationInspection? = nil,
                         elements: [AXUIElement]? = nil,
                         tokens: [AXWindowToken]? = nil,
                         onRead: ((Int, String) -> Void)? = nil) throws -> AXApplicationInspection {
        let elements = elements ?? frames.indices.map { AXUIElementCreateApplication(pid_t(100 + $0)) }
        let tokens = tokens ?? elements.map { AXWindowToken($0) }
        func index(_ element: AXUIElement) -> Int { elements.firstIndex { CFEqual($0, element) }! }
        return try AXWindowReader.inspect(elements: elements, regions: [desktop, laptop], requiredWindows: [],
            excludedRegions: excludedRegions, previous: previous, read: { element, key in
                let i = index(element)
                onRead?(i, key)
                if failures[i] == key { throw AXReadFailure.response(.cannotComplete) }
                switch key {
                case kAXRoleAttribute: return kAXWindowRole as CFString
                case kAXSubroleAttribute: return kAXStandardWindowSubrole as CFString
                case kAXMinimizedAttribute, "AXFullScreen": return kCFBooleanFalse
                case kAXPositionAttribute:
                    var point = frames[i].origin
                    return AXValueCreate(.cgPoint, &point)!
                case kAXSizeAttribute:
                    var size = frames[i].size
                    return AXValueCreate(.cgSize, &size)!
                default: throw AXReadFailure.response(.attributeUnsupported)
                }
            }, makeWindow: { element, frame, fullscreen in
                ManagedWindow(token: tokens[index(element)], pid: 42, frame: frame,
                              fullScreen: fullscreen, appName: "Test App")
            }, token: { tokens[index($0)] }, failed: { _ in })
    }

    func testUnreadableLaptopSiblingKeepsReadableRequiredWindow() throws {
        let frames = [CGRect(x: 2200, y: 30, width: 1000, height: 800),
                      CGRect(x: -1400, y: 700, width: 900, height: 600)]
        let result = try inspect(frames: frames, failures: [1: kAXSubroleAttribute])
        XCTAssertEqual(result.windows.map(\.frame), [frames[0]])
        XCTAssertEqual(result.issues.count, 1)
        XCTAssertEqual(result.issues[0].frame, frames[1])
        XCTAssertTrue(result.requiredIssues(requirements: [WindowRelocationRequirement(source: desktop)],
            visible: [VisibleWindow(id: 1, pid: 42, frame: frames[0])], requiredWindows: []).isEmpty)
    }

    func testAuxiliaryAXSiblingDoesNotPoisonOrJoinRealWindowPlacement() throws {
        let bar = CGRect(x: 0, y: 0, width: 3440, height: 30)
        let ordinary = CGRect(x: 2200, y: 30, width: 1000, height: 800)
        for failures in [[:], [1: kAXSubroleAttribute]] {
            let result = try inspect(frames: [ordinary, bar], failures: failures, excludedRegions: [bar])
            XCTAssertEqual(result.windows.map(\.frame), [ordinary])
            XCTAssertTrue(result.issues.isEmpty)
        }
    }

    func testUnreadableRequiredWindowDoesNotDiscardReadableSiblingOrPermitSwitch() throws {
        let frames = [CGRect(x: 30, y: 30, width: 1000, height: 800),
                      CGRect(x: 2200, y: 30, width: 1000, height: 800)]
        let result = try inspect(frames: frames, failures: [1: "AXFullScreen"])
        XCTAssertEqual(result.windows.map(\.frame), [frames[0]])
        XCTAssertEqual(result.requiredIssues(requirements: [WindowRelocationRequirement(source: desktop)],
            visible: [VisibleWindow(id: 2, pid: 42, frame: frames[1])], requiredWindows: []).count, 1)
    }

    func testRetriesOnlyReadUnresolvedElementsAndKeepPartialResults() throws {
        let frames = [CGRect(x: 30, y: 30, width: 1000, height: 800),
                      CGRect(x: 2200, y: 30, width: 1000, height: 800)]
        let elements = [AXUIElementCreateApplication(100), AXUIElementCreateApplication(101)]
        let tokens = elements.map { AXWindowToken($0) }
        let first = try inspect(frames: frames, failures: [1: kAXRoleAttribute], elements: elements, tokens: tokens)
        var reads: [Int] = []
        let second = try inspect(frames: frames, previous: first, elements: elements, tokens: tokens,
                                 onRead: { i, _ in reads.append(i) })
        XCTAssertEqual(second.windows.count, 2)
        XCTAssertTrue(second.issues.isEmpty)
        XCTAssertFalse(reads.contains(0))
        XCTAssertTrue(reads.contains(1))
    }

    func testFreshAXMembershipDropsClosedPreviouslyReadableWindow() throws {
        let element = AXUIElementCreateApplication(100)
        let identity = AXWindowToken(element)
        let window = ManagedWindow(token: identity, pid: 42, frame: desktop, fullScreen: false, appName: "Test")
        let result = try inspect(frames: [], previous: AXApplicationInspection(windows: [window]), elements: [], tokens: [])
        XCTAssertTrue(result.windows.isEmpty)
        XCTAssertEqual(result.listedTokens, [])
    }

    func testAPIDisabledCanBeOptionalButCannotAuthorizeRequiredMove() {
        let issue = AXWindowReadIssue(token: nil, frame: nil, error: AXReadFailure.response(.apiDisabled))
        let result = AXApplicationInspection(issues: [issue])
        let requirement = WindowRelocationRequirement(source: desktop,
            unchanged: CGRect(x: 0, y: 28, width: 2560, height: 1412))
        XCTAssertFalse(issue.retryable)
        XCTAssertTrue(result.requiredIssues(requirements: [requirement],
            visible: [VisibleWindow(id: 1, pid: 42, frame: CGRect(x: 20, y: 30, width: 1000, height: 800))],
            requiredWindows: []).isEmpty)
        XCTAssertEqual(result.requiredIssues(requirements: [requirement],
            visible: [VisibleWindow(id: 1, pid: 42, frame: desktop)], requiredWindows: []).count, 1)
    }

    func testFreshCGAbsenceDischargesTransientCandidateButNotRememberedPrivateWindow() {
        let issue = AXWindowReadIssue(token: nil, frame: nil, error: AXReadFailure.response(.cannotComplete))
        let result = AXApplicationInspection(issues: [issue])
        XCTAssertTrue(result.requiredIssues(requirements: [WindowRelocationRequirement(source: desktop)],
                                           visible: [], requiredWindows: []).isEmpty)
        let window = ManagedWindow(token: AXWindowToken(AXUIElementCreateApplication(100)), pid: 42,
                                   frame: laptop, fullScreen: false, appName: "Test")
        XCTAssertEqual(result.requiredIssues(requirements: [], visible: [], requiredWindows: [window]).count, 1)
        // A successful fresh AX membership query, unlike missing CG visibility,
        // can prove that the remembered window no longer belongs to the app.
        let closed = AXApplicationInspection(issues: [issue], listedTokens: [])
        XCTAssertTrue(closed.requiredIssues(requirements: [], visible: [], requiredWindows: [window]).isEmpty)
    }

    func testPrivateObligationIsPerWindowInsteadOfPerApplication() {
        let remembered = ManagedWindow(token: AXWindowToken(AXUIElementCreateApplication(100)), pid: 42,
                                       frame: laptop, fullScreen: false, appName: "Test")
        let sibling = AXWindowToken(AXUIElementCreateApplication(101))
        let optionalFailure = AXWindowReadIssue(token: sibling, frame: laptop,
                                               error: AXReadFailure.response(.cannotComplete))
        let result = AXApplicationInspection(windows: [remembered], issues: [optionalFailure],
                                            listedTokens: [remembered.token.id, sibling.id])
        XCTAssertTrue(result.requiredIssues(requirements: [], visible: [], requiredWindows: [remembered]).isEmpty)
        let privateFailure = AXWindowReadIssue(token: remembered.token, frame: laptop,
                                              error: AXReadFailure.response(.cannotComplete))
        let unresolved = AXApplicationInspection(issues: [privateFailure], listedTokens: [remembered.token.id])
        XCTAssertEqual(unresolved.requiredIssues(requirements: [], visible: [], requiredWindows: [remembered]).count, 1)
    }

    func testUnknownWindowFrameRemainsRequiredWhenAffectedContentIsVisible() {
        let result = AXApplicationInspection(issues: [AXWindowReadIssue(
            token: AXWindowToken(AXUIElementCreateApplication(100)), frame: nil,
            error: AXReadFailure.response(.invalidUIElement))])
        XCTAssertEqual(result.requiredIssues(requirements: [WindowRelocationRequirement(source: desktop)],
            visible: [VisibleWindow(id: 1, pid: 42, frame: desktop)], requiredWindows: []).count, 1)
    }

    func testCancellationIsNotDowngradedToOptionalFailure() {
        let element = AXUIElementCreateApplication(100)
        XCTAssertThrowsError(try AXWindowReader.inspect(elements: [element], regions: [], requiredWindows: [],
            previous: nil, read: { _, _ in throw CancellationError() },
            makeWindow: { _, _, _ in preconditionFailure("No window should be manufactured") },
            token: { AXWindowToken($0) }, failed: { _ in XCTFail("Cancellation must propagate") }))
    }

    func testGeometryFallbackDoesNotApproveChangedRequiredCandidates() {
        let safe = CGRect(x: 20, y: 30, width: 1000, height: 800)
        let result = AXApplicationInspection(issues: [AXWindowReadIssue(token: nil, frame: safe,
            error: AXReadFailure.response(.apiDisabled))])
        let requirement = WindowRelocationRequirement(source: desktop,
            unchanged: CGRect(x: 0, y: 28, width: 2560, height: 1412))
        let initial = [VisibleWindow(id: 1, pid: 42, frame: safe)]
        XCTAssertFalse(result.hasChangedRequiredCandidates(from: initial, to: initial, requirements: [requirement]))
        XCTAssertTrue(result.hasChangedRequiredCandidates(from: initial,
            to: [VisibleWindow(id: 1, pid: 42, frame: desktop)], requirements: [requirement]))
        XCTAssertTrue(result.hasChangedRequiredCandidates(from: initial,
            to: [VisibleWindow(id: 2, pid: 42, frame: desktop)], requirements: [requirement]))
    }
}
