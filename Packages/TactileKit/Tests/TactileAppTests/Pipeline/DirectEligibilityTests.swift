import CoreGraphics
import XCTest
@testable import TactileApp
import TactileDirect
import TactileDevices
import TactileScreens

@MainActor
final class DirectEligibilityTests: XCTestCase {
    private typealias D = DeskFixture

    func testNegativeOriginAndOverlaysIncludingSameProcess() {
        let rect = CGRect(x: -1000, y: -50, width: 1000, height: 800)
        let s = DirectSurface(window: 7, display: 2, screen: rect, bounds: rect,
                              region: rect.insetBy(dx: 100, dy: 80), scale: 2)
        func row(_ number: Int, _ pid: Int, _ r: CGRect) -> [String: Any] {
            [kCGWindowNumber as String: number, kCGWindowOwnerPID as String: pid,
             kCGWindowBounds as String: r.dictionaryRepresentation, kCGWindowLayer as String: 0]
        }
        let target = row(7, 42, rect)
        let point = CGPoint(x: 0.5, y: 0.5)
        func reason(_ rows: [[String: Any]], _ extra: [CGPoint] = []) -> DirectEnd? {
            WindowEligibility.evaluate(s, pid: 42, points: [point] + extra, windows: rows)
        }
        XCTAssertEqual(s.relative(point), point)
        XCTAssertNil(reason([target]))
        XCTAssertEqual(reason([row(8, 42, rect.offsetBy(dx: 1200, dy: 0)), target]), .focus)
        XCTAssertEqual(reason([]), .focus)
        XCTAssertEqual(reason([row(7, 43, rect)]), .geometry)
        XCTAssertEqual(reason([row(7, 42, rect.offsetBy(dx: 1, dy: 0))]), .geometry)
        XCTAssertEqual(reason([target], [.zero]), .geometry)
        XCTAssertNil(reason([row(5, 6, CGRect(x: -1000, y: -50, width: 20, height: 10)), target]))
        for pid in [42, 44] {
            XCTAssertEqual(reason([row(8, pid, rect.insetBy(dx: 200, dy: 200)), target]), .covered)
        }
    }

    func testOneFingerOrNonexclusiveInputCannotBeGranted() throws {
        for status in [D.taken(origin: .mouseInterface), D.taken(exclusive: .failed), D.taken()] {
            var settings = D.settings
            if status == D.taken() { settings.touchscreens[D.ilitekID]?.gestures = D.noGestures }
            let h = try ModelHarness(settings: settings)
            defer { h.cleanUp() }
            h.source.statusWhenTaken[D.ilitekHandle] = status
            h.source.plugIn(D.ilitek())
            h.model.start()
            XCTAssertNil(h.model.directPipeline(for: D.ilitekID))
        }
    }

    func testAnotherPanelKeepsItsOwnPointer() throws {
        let h = try ModelHarness(settings: D.settings)
        defer { h.cleanUp() }
        h.source.plugIn(D.ilitek())
        h.source.plugIn(D.stripScreen())
        h.model.start()
        let p = try XCTUnwrap(h.model.directPipeline(for: D.ilitekID))
        var counts: [Int] = []
        h.model.direct.register(p.id, source: DirectSource(touchscreen: UUID(), display: p.driving.displayID),
                                check: { _ in nil }, send: { counts.append($0.points.count); return true },
                                end: { XCTAssertEqual($0, .stopped) })
        h.send([glassFrame(h.clock, (1,0.2,0.2))], from: D.ilitekHandle)
        h.send([glassFrame(h.clock + 0.01, (1,0.5,0.5)), glassFrame(h.clock + 0.06)], from: D.stripHandle)
        h.send([glassFrame(h.clock + 0.01)], from: D.ilitekHandle)
        XCTAssertEqual(counts, [1,0])
        XCTAssertEqual(h.outputs.count(.down), 1)
        XCTAssertEqual(h.outputs.count(.up), 1)
        h.model.direct.revoke(.stopped)
    }

    func testCalibrationAfterInterruptionAcceptsTheFirstFreshTouch() throws {
        let h = try ModelHarness(settings: D.settings)
        defer { h.cleanUp() }
        h.source.plugIn(D.ilitek())
        h.model.start()
        let p = try XCTUnwrap(h.model.directPipeline(for: D.ilitekID))
        var sent = 0
        var ended = 0
        h.model.direct.register(p.id, source: DirectSource(touchscreen: UUID(), display: p.driving.displayID),
                                check: { _ in nil }, send: { _ in sent += 1; return true },
                                end: { _ in ended += 1 })
        h.send([glassFrame(h.clock, (3,0.2,0.2))], from: D.ilitekHandle)
        h.model.perform(.beginSetUp(D.ilitekID, .calibrate))
        h.send([glassFrame(h.clock + 0.1, (3,0.4,0.4)), glassFrame(h.clock + 0.2)], from: D.ilitekHandle)
        XCTAssertEqual(sent, 1)
        XCTAssertEqual(ended, 1)
        guard case .corners(_, _, 0, nil)? = h.model.snapshot.setUp?.step else {
            return XCTFail("The interrupted drag must not choose a corner")
        }
        h.tick(after: 1.1)
        let point = try XCTUnwrap(SetUpDesk.cornerTaps(on: D.hdmi).first)
        h.send([glassFrame(h.clock, (4,point.x,point.y)), glassFrame(h.clock + 0.1)], from: D.ilitekHandle)
        guard case .corners(_, _, 1, nil)? = h.model.snapshot.setUp?.step else {
            return XCTFail("The first new tap should count")
        }
        XCTAssertTrue(h.outputs.events.isEmpty)
    }

    func testReleaseSleepUnplugAndPermissionLoss() throws {
        for interruption in 0...4 {
            let h = try ModelHarness(settings: D.settings)
            defer { h.cleanUp() }
            h.source.plugIn(D.ilitek())
            h.model.start()
            let p = try XCTUnwrap(h.model.directPipeline(for: D.ilitekID))
            let src = DirectSource(touchscreen: UUID(), display: p.driving.displayID)
            var ended = 0
            var count = 0
            h.model.direct.register(p.id, source: src, check: { _ in nil },
                                    send: { _ in count += 1; return true }, end: { _ in ended += 1 })
            h.send([glassFrame(h.clock, (3,0.2,0.2))], from: D.ilitekHandle)
            switch interruption {
            case 0: h.conditions.sleep(); h.conditions.wake()
            case 1: h.conditions.setAccessibility(false); h.conditions.setAccessibility(true)
            case 2: h.source.unplug(D.ilitekHandle); h.source.plugIn(D.ilitek())
            case 3: h.displays.set([]); h.displays.set(D.displays)
            default: h.conditions.setSessionActive(false); h.conditions.setSessionActive(true)
            }
            h.send([glassFrame(h.clock + 2, (3,0.4,0.3)), glassFrame(h.clock + 2.1)], from: D.ilitekHandle)
            XCTAssertEqual(ended, 1)
            XCTAssertEqual(count, 1)
            XCTAssertTrue(h.outputs.events.isEmpty)
            h.send([glassFrame(h.clock + 3, (4,0.3,0.4)), glassFrame(h.clock + 3.05)], from: D.ilitekHandle)
            XCTAssertEqual(h.outputs.count(.down), 1)
        }
    }
}
