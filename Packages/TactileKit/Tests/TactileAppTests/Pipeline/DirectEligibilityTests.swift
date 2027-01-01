import CoreGraphics
import XCTest
@testable import TactileApp
import TactileDirect
import TactileDevices
import TactileScreens

@MainActor
final class DirectEligibilityTests: XCTestCase {
    private typealias D = DeskFixture

    func testGrantKeepsIdleServiceResponsiveUntilStopWithoutPreventingSleep() {
        var started: [ProcessInfo.ActivityOptions] = []
        var ended: [Int] = []
        let access = DirectAccess(beginActivity: { options in
            started.append(options)
            return NSNumber(value: started.count)
        }, endActivity: { token in
            ended.append((token as? NSNumber)?.intValue ?? -1)
        })
        XCTAssertTrue(started.isEmpty)
        let reasons: [DirectEnd] = [.stopped, .timeout, .transport, .focus, .device, .covered]
        for (index, reason) in reasons.enumerated() {
            access.beginGrant(for: D.ilitekID)
            XCTAssertEqual(started.count, index + 1)
            XCTAssertEqual(started.last, .userInitiatedAllowingIdleSystemSleep)
            XCTAssertEqual(ended.count, index)
            access.stop(reason)
            access.stop(reason)
            XCTAssertEqual(ended, Array(1...(index + 1)))
            XCTAssertNil(access.selected)
        }
    }

    func testConnectTapSettlesBeforeFirstIndependentGroup() throws {
        let h = try ModelHarness(settings: D.settings)
        defer { h.cleanUp() }
        h.source.plugIn(D.ilitek())
        h.model.start()
        let p = try XCTUnwrap(h.model.directPipeline(for: D.ilitekID))
        let start = h.clock
        h.send([glassFrame(start, (1,0.2,0.2)), glassFrame(start + 0.06)], from: D.ilitekHandle)
        XCTAssertEqual(h.outputs.count(.down), 1)
        XCTAssertEqual(h.outputs.count(.up), 1)
        XCTAssertFalse(p.canStartDirect)
        XCTAssertEqual(DirectHandoff.evaluate(idle: p.canStartDirect, elapsed: 0) {
            XCTFail("Do not start while the click is settling")
            return nil
        }, .waiting)
        XCTAssertNil(h.model.direct.target)
        h.tick(after: 0.65)
        XCTAssertTrue(p.canStartDirect)
        XCTAssertEqual(DirectHandoff.evaluate(idle: p.canStartDirect, elapsed: 0.65) { nil }, .ready)
        var counts: [Int] = []
        h.model.direct.register(p.id, source: DirectSource(touchscreen: UUID(), display: p.driving.displayID),
                                check: { _ in nil }, send: { counts.append($0.points.count); return true },
                                end: { _ in })
        h.send([glassFrame(h.clock + 0.01, (1,0.2,0.2), (2,0.8,0.7)), glassFrame(h.clock + 0.06)],
               from: D.ilitekHandle)
        XCTAssertEqual(counts, [2,0])
        XCTAssertEqual(h.outputs.count(.down), 1)
        XCTAssertEqual(h.outputs.count(.up), 1)
    }

    func testConnectWaitIsBoundedAndNeverAcceptsAnObstruction() {
        XCTAssertEqual(DirectHandoff.evaluate(idle: true, elapsed: 0) { nil }, .ready)
        XCTAssertEqual(DirectHandoff.evaluate(idle: false, elapsed: 0.4) { nil }, .waiting)
        XCTAssertEqual(DirectHandoff.evaluate(idle: false, elapsed: 1) { nil }, .refused(.busy))
        XCTAssertEqual(DirectHandoff.evaluate(idle: true, elapsed: 1.1) { nil }, .refused(.busy))
        XCTAssertEqual(DirectHandoff.evaluate(idle: true, elapsed: 0) { .covered }, .waiting)
        XCTAssertEqual(DirectHandoff.evaluate(idle: true, elapsed: 1) { .covered }, .refused(.covered))
        for error in [DirectEnd.focus, .device, .geometry, .invalid] {
            XCTAssertEqual(DirectHandoff.evaluate(idle: true, elapsed: 0.5) { error }, .refused(error))
        }
    }

    func testReturnWaitsForDesktopGestureButStillRefusesIneligibleWindow() {
        XCTAssertEqual(DirectHandoff.evaluate(idle: false, elapsed: 1.012, automatic: true) {
            XCTFail("No registration during a gesture")
            return nil
        }, .waiting)
        XCTAssertEqual(DirectHandoff.evaluate(idle: true, elapsed: 2.1, automatic: true) { nil }, .ready)
        XCTAssertEqual(DirectHandoff.evaluate(idle: true, elapsed: 2.1, automatic: true) { .focus }, .refused(.focus))
        XCTAssertEqual(DirectHandoff.evaluate(idle: false, elapsed: 4, automatic: true) { nil }, .refused(.busy))
    }

    func testPickerExplainsFirstTouchBeforeGrant() throws {
        let h = try ModelHarness(settings: D.settings)
        defer { h.cleanUp() }
        h.source.statusWhenTaken[D.ilitekHandle] = D.taken(origin: .undetermined)
        h.source.plugIn(D.ilitek())
        h.model.start()
        let access = DirectAccess()
        access.model = h.model
        XCTAssertNil(h.model.directPipeline(for: D.ilitekID))
        XCTAssertTrue(h.model.needsFirstDirectTouch(on: D.hdmi.displayID))
        access.choose(D.ilitekID)
        XCTAssertTrue(access.message.hasPrefix("Tap this touchscreen once"))
        XCTAssertNil(access.selected)
    }

    func testIndicatorAndCursorExceptionsCannotHideRealWindows() {
        let screen = CGRect(x: -1600, y: -300, width: 720, height: 480)
        let surface = DirectSurface(window: 7, display: 2, screen: screen, bounds: screen,
                                    region: screen.insetBy(dx: 20, dy: 20), scale: 1)
        let cursor = CGWindowLevelForKey(.cursorWindow)
        let indicator = CGWindowLevelForKey(.assistiveTechHighWindow)
        func row(_ number: Int, _ pid: pid_t, _ level: Int32) -> [String: Any] {
            [kCGWindowNumber as String: number, kCGWindowOwnerPID as String: pid,
             kCGWindowBounds as String: screen.dictionaryRepresentation,
             kCGWindowLayer as String: level, kCGWindowOwnerName as String: "Window Server"]
        }
        let target = row(7, 42, 0)
        let hidden = row(8, getpid(), indicator)
        let pointer = row(9, 468, cursor)
        func reason(_ rows: [[String: Any]], hiddenID: Int? = 8) -> DirectEnd? {
            WindowEligibility.evaluate(surface, pid: 42, points: [CGPoint(x: 0.4, y: 0.3)],
                hiddenIndicator: hiddenID, isWindowServer: { $0 == 468 }, windows: rows)
        }
        XCTAssertNil(reason([hidden, pointer, target]))
        XCTAssertEqual(reason([hidden, target], hiddenID: nil), .covered)
        XCTAssertEqual(reason([hidden, pointer]), .focus)
        for blocker in [row(8, 41, indicator), row(10, getpid(), indicator),
                        row(8, getpid(), 0), row(11, 468, 0), row(12, 41, cursor),
                        row(13, 42, 0), row(14, getpid(), cursor)] {
            XCTAssertEqual(reason([hidden, pointer, blocker, target]), .covered)
        }
        XCTAssertFalse(WindowEligibility.isSystemServer(getpid()))
    }

    func testSeveralSmallOverlapsOnOneSliderStillBlockUntilAllRealWindowsLeave() {
        let screen = CGRect(x: 0, y: 0, width: 720, height: 480)
        let surface = DirectSurface(window: 7, display: 2, screen: screen, bounds: screen,
                                    region: screen.insetBy(dx: 20, dy: 20), scale: 1)
        let patch = CGRect(x: 350, y: 230, width: 28, height: 40)
        func row(_ number: Int, _ pid: pid_t, _ level: Int32, _ bounds: CGRect) -> [String: Any] {
            [kCGWindowNumber as String: number, kCGWindowOwnerPID as String: pid,
             kCGWindowLayer as String: level, kCGWindowBounds as String: bounds.dictionaryRepresentation]
        }
        let target = row(7, 42, 0, screen)
        let cursor = row(8, 468, CGWindowLevelForKey(.cursorWindow), patch)
        let menu = row(9, 468, CGWindowLevelForKey(.mainMenuWindow), patch)
        let notice = row(10, 52, CGWindowLevelForKey(.statusWindow), patch)
        for (stack, expected) in [([cursor, menu, notice], [9]), ([cursor, notice, menu], [10]),
                                  ([cursor, notice], [10]), ([cursor, menu], [9]), ([cursor], [])] {
            var blockers: [Int] = []
            let reason = WindowEligibility.evaluate(surface, pid: 42, points: [CGPoint(x: 0.5, y: 0.5)],
                isWindowServer: { $0 == 468 }, windows: stack + [target]) { blockers.append($0.window ?? -1) }
            XCTAssertEqual(reason, expected.isEmpty ? nil : .covered)
            XCTAssertEqual(blockers, expected)
        }
    }

    func testLocalCursorOwnerCanBeVerifiedWithoutOpeningAWindow() throws {
        let cursor = CGWindowLevelForKey(.cursorWindow)
        let rows = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]]
        let row = rows?.first {
            ($0[kCGWindowLayer as String] as? NSNumber)?.int32Value == cursor &&
            ($0[kCGWindowOwnerName as String] as? String) == "Window Server"
        }
        guard let pid = (row?[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value else {
            throw XCTSkip("No system cursor row in this session")
        }
        XCTAssertTrue(WindowEligibility.isSystemServer(pid))
    }

    func testCoverageReportsOnlyTheFirstBlockingWindow() {
        let rect = CGRect(x: -1600, y: -300, width: 720, height: 480)
        let surface = DirectSurface(window: 7, display: 2, screen: rect, bounds: rect,
                                    region: rect.insetBy(dx: 20, dy: 20), scale: 1)
        func row(_ number: Int, _ pid: Int, _ frame: CGRect, alpha: Double = 1) -> [String: Any] {
            [kCGWindowNumber as String: number, kCGWindowOwnerPID as String: pid,
             kCGWindowBounds as String: frame.dictionaryRepresentation,
             kCGWindowAlpha as String: alpha, kCGWindowLayer as String: 0]
        }
        let target = row(7, 42, rect)
        let overlap = rect.insetBy(dx: 120, dy: 100)
        let settings = row(8, 41, overlap)
        let outside = row(9, 44, rect.offsetBy(dx: 800, dy: 0))
        var reports: [WindowObstruction] = []
        func check(_ rows: [[String: Any]]) -> DirectEnd? {
            WindowEligibility.evaluate(surface, pid: 42, points: [], windows: rows) { reports.append($0) }
        }
        XCTAssertNil(check([outside, row(5, 43, rect, alpha: 0), target, settings]))
        XCTAssertTrue(reports.isEmpty)
        XCTAssertEqual(check([outside, settings, row(6, 43, rect), target]), .covered)
        XCTAssertEqual(reports.count, 1)
        XCTAssertEqual(reports.first?.pid, 41)
        XCTAssertEqual(reports.first?.bounds, overlap)
        XCTAssertEqual(reports.first?.window, 8)
        XCTAssertEqual(reports.first?.kind(service: 41, settings: 8, overlay: 11, client: 42), .settings)
        XCTAssertEqual(reports.first?.kind(service: 41, settings: 11, overlay: 8, client: 42), .overlay)
        XCTAssertEqual(reports.first?.kind(service: 45, settings: 8, overlay: 8, client: 42), .other)
        XCTAssertEqual(check([row(10, 42, overlap), target]), .covered)
        XCTAssertEqual(reports.last?.kind(service: 41, settings: 8, overlay: nil, client: 42), .receiver)
        XCTAssertEqual(check([[kCGWindowOwnerPID as String: 43], target]), .covered)
        XCTAssertNil(reports.last?.bounds)
        XCTAssertEqual(reports.last?.pid, 43)
    }

    func testWindowOnTopOwnsHeaderTapAndTwoOutsideFingersGoToDesktop() {
        let screen = CGRect(x: -1000, y: -50, width: 1000, height: 800)
        let bounds = screen.insetBy(dx: 120, dy: 80)
        let surface = DirectSurface(window: 7, display: 2, screen: screen, bounds: bounds,
                                    region: bounds.insetBy(dx: 40, dy: 80), scale: 2)
        func row(_ number: Int, _ pid: Int, _ rect: CGRect) -> [String: Any] {
            [kCGWindowNumber as String: number, kCGWindowOwnerPID as String: pid,
             kCGWindowLayer as String: 0, kCGWindowBounds as String: rect.dictionaryRepresentation]
        }
        let target = row(7, 42, bounds)
        let note = row(8, 24, CGRect(x: -600, y: 35, width: 250, height: 60))
        let header = CGPoint(x: 0.5, y: 0.15)
        XCTAssertEqual(WindowEligibility.evaluate(surface, pid: 42, points: [header],
                                                   windows: [note, target]), .covered)
        XCTAssertEqual(WindowEligibility.evaluate(surface, pid: 42, points: [header],
                                                   windows: [target, note]), .outside)
        XCTAssertEqual(WindowEligibility.evaluate(surface, pid: 42,
            points: [CGPoint(x: 0.02, y: 0.3), CGPoint(x: 0.07, y: 0.4)], windows: [target]), .focus)
        XCTAssertNil(WindowEligibility.evaluate(surface, pid: 42, points: [CGPoint(x: 0.5, y: 0.5)],
                                                 windows: [note, target]))
    }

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
        XCTAssertEqual(reason([target], [.zero]), .outside)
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
