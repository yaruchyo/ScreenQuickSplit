import XCTest
import CoreGraphics
@testable import SessionCore

final class SessionDesktopLayoutTests: XCTestCase {
    func testResizingSavedSplitUpdatesBothRegionsWithoutGaps() throws {
        let old = Geometry.Resolved(totalWidth: 3440, totalHeight: 1440, presentationWidth: 2560)
        let next = Geometry.Resolved(totalWidth: 3440, totalHeight: 1440, presentationWidth: 1720)
        var layout = initial; layout.resolved = old
        var memory = SessionLayoutMemory(); memory.record(layout)
        let resized = try XCTUnwrap(memory.target(.split, resolved: next))
        XCTAssertEqual(resized.presentation.width, 1720)
        XCTAssertEqual(resized.privateDesktop.width, 1720)
        XCTAssertEqual(resized.presentation.maxX, resized.privateDesktop.minX)
        XCTAssertEqual(resized.resolved, next)
        let rects = SessionDesktopLayout.compositionRects(in: CGRect(origin: .zero, size: next.fullSize),
            split: true, privateFirst: false, resolved: next)
        XCTAssertEqual(rects[0].union(rects[1]).size, next.fullSize)
        XCTAssertTrue(rects[0].intersection(rects[1]).isEmpty)
        layout.privateDesktop.origin.x = -880
        let reversed = layout.converted(to: .split, resolved: next)
        XCTAssertEqual(reversed.privateDesktop.maxX, reversed.presentation.minX)
    }
    func testOnlyShrinkingMovingOrDisappearingDesktopsRequireWindowRelocation() {
        let split = SessionDesktopLayout(mode: .split,
            presentation: CGRect(x: 0, y: 0, width: 2560, height: 1440),
            privateDesktop: CGRect(x: 2560, y: 0, width: 880, height: 1440),
            laptop: CGRect(x: -1512, y: 0, width: 1512, height: 982), primary: .presentation)
        let full = split.converted(to: .full)
        XCTAssertFalse(split.requiresWindowRelocation(.laptop, to: full))
        XCTAssertFalse(split.requiresWindowRelocation(.presentation, to: full))
        XCTAssertTrue(split.requiresWindowRelocation(.privateDesktop, to: full))
        XCTAssertTrue(full.requiresWindowRelocation(.presentation, to: split))
        var moved = full
        moved.laptop.origin.y += 100
        XCTAssertTrue(split.requiresWindowRelocation(.laptop, to: moved))
    }

    let initial = SessionDesktopLayout(mode: .split,
        presentation: CGRect(x: 0, y: 0, width: 2560, height: 1440),
        privateDesktop: CGRect(x: 2560, y: 0, width: 880, height: 1440),
        laptop: CGRect(x: -1512, y: 666, width: 1512, height: 982), primary: .presentation)

    func testNativeSettingsLaptopOriginsCarryAcrossModes() {
        for origin in [CGPoint(x: -1512, y: 330), CGPoint(x: 3440, y: 100),
                       CGPoint(x: 200, y: -982), CGPoint(x: -100, y: 1440)] {
            var memory = SessionLayoutMemory()
            memory.record(initial.converted(to: .full)); memory.record(initial)
            var moved = initial; moved.laptop.origin = origin
            memory.acceptExternal(moved)
            XCTAssertEqual(memory.target(.split), moved)
            XCTAssertEqual(memory.target(.full)?.laptop.origin, origin)
        }
    }

    func testPrivateLeftAndPrimaryChangesRetainModeMemory() throws {
        var swapped = initial
        swapped.privateDesktop.origin = CGPoint(x: -880, y: 50)
        swapped.laptop.origin = CGPoint(x: 2560, y: -200)
        XCTAssertTrue(swapped.privateFirst)
        var memory = SessionLayoutMemory()
        memory.record(initial.converted(to: .full)); memory.record(swapped)
        let full = try XCTUnwrap(memory.target(.full)); memory.record(full)
        XCTAssertEqual(memory.target(.split), swapped)
        var moved = full; moved.laptop.origin.y += 150
        memory.acceptExternal(moved)
        XCTAssertEqual(memory.target(.split)?.privateDesktop, swapped.privateDesktop)
        XCTAssertEqual(memory.target(.split)?.laptop.minY, swapped.laptop.minY + 150)
        var primary = initial; primary.primary = .laptop
        let normalized = primary.normalized()
        XCTAssertEqual(normalized.laptop.origin, .zero)
        XCTAssertEqual(normalized.presentation.origin, CGPoint(x: 1512, y: -666))
        let frame = CGRect(x: 100, y: 100, width: 640, height: 480)
        XCTAssertEqual(initial.owner(of: frame), .presentation)
        XCTAssertEqual(initial.rebased(frame, role: .presentation, to: normalized).origin,
                       CGPoint(x: 1612, y: -566))
        swapped.primary = .privateDesktop
        let collapsed = swapped.converted(to: .full)
        XCTAssertEqual(collapsed.primary, .presentation)
        XCTAssertEqual(collapsed.presentation.origin, .zero)
        XCTAssertEqual(collapsed.privateDesktop, collapsed.presentation)
    }

    func testLogicalVerticalLayoutStillComposesNativeHorizontalPixels() {
        var vertical = initial; vertical.privateDesktop.origin = CGPoint(x: 300, y: -1440)
        var memory = SessionLayoutMemory(); memory.record(vertical)
        XCTAssertEqual(memory.target(.split), vertical)
        let panel = CGRect(x: 0, y: 0, width: 3440, height: 1440)
        let resolved = Geometry.Resolved(totalWidth: 3440, totalHeight: 1440, presentationWidth: 2560)
        let normal = SessionDesktopLayout.compositionRects(in: panel, split: true, privateFirst: false, resolved: resolved)
        let reversed = SessionDesktopLayout.compositionRects(in: panel, split: true, privateFirst: true, resolved: resolved)
        XCTAssertEqual(normal, [initial.presentation, initial.privateDesktop])
        XCTAssertEqual(reversed[0], CGRect(x: 880, y: 0, width: 2560, height: 1440))
        XCTAssertEqual(reversed[1], CGRect(x: 0, y: 0, width: 880, height: 1440))
        XCTAssertTrue(reversed[0].intersection(reversed[1]).isEmpty)
        XCTAssertEqual(reversed[0].union(reversed[1]), panel)
        XCTAssertEqual(SessionDesktopLayout.compositionRects(in: panel, split: false, privateFirst: true), [panel])
    }

    func testMissingCompositionGeometryUsesEqualFiniteRegions() {
        for size in [CGSize.zero, CGSize(width: 3441, height: 1440)] {
            let bounds = CGRect(origin: CGPoint(x: 10, y: 20), size: size)
            let regions = SessionDesktopLayout.compositionRects(in: bounds, split: true, privateFirst: false)
            XCTAssertEqual(regions[0].width, size.width / 2)
            XCTAssertEqual(regions[1].width, size.width / 2)
            XCTAssertEqual(regions[0].maxX, regions[1].minX)
            XCTAssertEqual(regions[1].maxX, bounds.maxX)
            XCTAssertTrue(regions.allSatisfy { $0.minX.isFinite && $0.width.isFinite })
        }
    }

    func testSplitCarrierIsolationAcrossMainDisplayChanges() {
        let carrier = CGRect(x: -600, y: 1080, width: 400, height: 200)
        let presentation = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let other = CGRect(x: -880, y: -400, width: 880, height: 400)
        XCTAssertTrue(SessionLayout.isolatesCarrier(carrier, mainHeight: 1440,
            presentation: presentation, privateDesktop: other))
        // The same AppKit window now intersects a source above the main display.
        XCTAssertFalse(SessionLayout.isolatesCarrier(carrier, mainHeight: 982,
            presentation: presentation, privateDesktop: other))
        XCTAssertFalse(SessionLayout.isolatesCarrier(carrier, mainHeight: 982,
            presentation: other, privateDesktop: presentation))
        XCTAssertFalse(SessionLayout.isolatesCarrier(carrier, mainHeight: 1440,
            presentation: presentation, privateDesktop: .null))
        XCTAssertFalse(SessionLayout.isolatesCarrier(carrier, mainHeight: 0,
            presentation: presentation, privateDesktop: other))
    }

    func testCarrierCornersAndDisconnectedLayoutRefusal() throws {
        let size = CGSize(width: 1512, height: 982)
        let targetSize = CGSize(width: 3440, height: 1440)
        let inferred = SessionLayout.infer(laptop: CGRect(origin: .zero, size: size),
            target: CGRect(x: 1512, y: -626, width: 3440, height: 1440))
        XCTAssertEqual(inferred.side, .left); XCTAssertEqual(inferred.offset, 626)
        XCTAssertEqual(try inferred.origin(laptop: size, targetSize: targetSize), CGPoint(x: -1512, y: 626))
        for side in SessionLayout.Side.allCases {
            let origin = try SessionLayout(side: side, offset: 0).origin(laptop: size, targetSize: targetSize)
            let laptop = CGRect(origin: origin, size: size)
            let group = CGRect(x: 0, y: 0, width: 3440, height: 1440)
            XCTAssertTrue(laptop.intersection(group).isEmpty)
            let screen = CGRect(x: origin.x, y: 1440 - laptop.maxY, width: size.width, height: size.height)
            let visible = CGRect(x: screen.minX, y: screen.minY + 24, width: size.width, height: size.height - 56)
            let carrier = try XCTUnwrap(SessionLayout.carrierFrame(screen: screen, visible: visible,
                size: CGSize(width: 1720, height: 720), sources: [group]))
            XCTAssertFalse(carrier.intersects(group)); XCTAssertFalse(carrier.intersects(visible))
            XCTAssertEqual(screen.intersection(carrier).size, CGSize(width: 8, height: 8))
        }
        XCTAssertThrowsError(try SessionLayout(side: .left, offset: 1440).origin(laptop: size, targetSize: targetSize))
    }
}
