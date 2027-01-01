import AppKit
import CoreGraphics
import XCTest
@testable import DirectSliderDemo
@testable import TactileApp
import TactileDirect
import TactileGestures
import TactileReading
import TactileScreens

@MainActor
final class DirectRoutingTests: XCTestCase {
    private func interruptedPanel() throws -> SliderPanel {
        _ = NSApplication.shared
        let panel = SliderPanel()
        let window = try XCTUnwrap(panel.prepareSliderLayout().window)
        XCTAssertFalse(window.isVisible)
        panel.handle(.connecting)
        panel.handle(.ready(DirectSource(touchscreen: UUID(), display: 7)))
        panel.handle(.ended(.timeout))
        return panel
    }

    func testStopDuringRetryCancelsWorkAndPreventsActivationFromReconnecting() throws {
        let panel = try interruptedPanel()
        defer { panel.toggle.window?.close() }
        let retry = try XCTUnwrap(panel.scheduledReturn)
        let moved = Notification(name: NSWindow.didMoveNotification)
        panel.windowDidMove(moved)
        XCTAssertTrue(panel.scheduledReturn === retry)
        XCTAssertFalse(retry.isCancelled)
        XCTAssertEqual(panel.toggle.title, "Stop")
        XCTAssertTrue(panel.statusText.contains("Stop"))
        XCTAssertTrue(panel.setupButton.isHidden)
        XCTAssertTrue(panel.toggle.isEnabled)
        XCTAssertFalse(panel.setupButton.isEnabled)
        panel.toggle.performClick(nil)
        XCTAssertTrue(retry.isCancelled)
        XCTAssertNil(panel.scheduledReturn)
        XCTAssertEqual(panel.statusText, SliderPanel.endHint(.stopped))
        XCTAssertEqual(panel.toggle.title, "Use Manual Grant")
        XCTAssertEqual(panel.setupButton.title, "Reconnect")
        XCTAssertFalse(panel.setupButton.isHidden)
        XCTAssertTrue(panel.setupButton.isEnabled)
        panel.applicationDidBecomeActive(Notification(name: NSApplication.didBecomeActiveNotification))
        panel.windowDidMove(moved)
        XCTAssertNil(panel.scheduledReturn)
    }

    func testFocusLossCancelsRetryButAllowsANewForegroundReturn() throws {
        for resignKey in [true, false] {
            let panel = try interruptedPanel()
            defer { panel.toggle.window?.close() }
            let retry = try XCTUnwrap(panel.scheduledReturn)
            if resignKey {
                panel.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
            } else {
                panel.applicationDidResignActive(Notification(name: NSApplication.didResignActiveNotification))
            }
            XCTAssertTrue(retry.isCancelled)
            XCTAssertNil(panel.scheduledReturn)
            XCTAssertEqual(panel.statusText, SliderPanel.endHint(.focus))
            XCTAssertTrue(panel.setupButton.isHidden)
            XCTAssertEqual(panel.toggle.title, "Stop")
            panel.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
            XCTAssertNotNil(panel.scheduledReturn)
            panel.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
        }
    }

    func testDelayedReturnToHiddenWindowKeepsStopWithoutOpeningAChannel() throws {
        let panel = try interruptedPanel()
        defer { panel.toggle.window?.close() }
        let retry = try XCTUnwrap(panel.scheduledReturn)
        defer { retry.cancel() }
        retry.perform()
        XCTAssertNil(panel.scheduledReturn)
        XCTAssertEqual(panel.toggle.title, "Stop")
        XCTAssertEqual(panel.statusText, SliderPanel.endHint(.focus))
        XCTAssertTrue(panel.setupButton.isHidden)
    }

    func testFirstSliderPressAfterFocusLossOnlySchedulesReturnAndRespectsStop() throws {
        _ = NSApplication.shared
        let panel = SliderPanel()
        let surface = panel.prepareSliderLayout()
        let window = try XCTUnwrap(surface.window)
        defer { window.close() }
        let press = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero,
            modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        XCTAssertTrue(surface.acceptsFirstMouse(for: press))
        panel.handle(.connecting)
        panel.handle(.ready(DirectSource(touchscreen: UUID(), display: 7)))
        panel.handle(.ended(.focus))
        for _ in 0..<4 {
            XCTAssertTrue(panel.setupButton.isHidden)
            XCTAssertEqual(panel.toggle.title, "Stop")
            XCTAssertEqual(panel.statusText, "Tap a slider to return, then drag.")
            XCTAssertNil(panel.scheduledReturn)
            surface.mouseDown(with: press)
            let work = try XCTUnwrap(panel.scheduledReturn)
            XCTAssertFalse(window.isVisible)
            panel.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
            XCTAssertTrue(work.isCancelled)
        }
        surface.mouseDown(with: press)
        let pending = try XCTUnwrap(panel.scheduledReturn)
        panel.toggle.performClick(nil)
        XCTAssertTrue(pending.isCancelled)
        XCTAssertEqual(panel.statusText, SliderPanel.endHint(.stopped))
        XCTAssertEqual(panel.setupButton.title, "Reconnect")
        XCTAssertFalse(panel.setupButton.isHidden)
        surface.mouseDown(with: press)
        panel.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        XCTAssertNil(panel.scheduledReturn)
    }

    func testExpiredAccessAfterFocusLossReturnsToExplicitSetup() {
        _ = NSApplication.shared
        let panel = SliderPanel()
        panel.handle(.connecting)
        panel.handle(.ready(DirectSource(touchscreen: UUID(), display: 7)))
        panel.handle(.ended(.focus))
        panel.handle(.connecting)
        panel.handle(.ended(.rejected))
        XCTAssertTrue(panel.setupButton.isEnabled)
        XCTAssertFalse(panel.setupButton.isHidden)
        XCTAssertEqual(panel.setupButton.title, "Set Up Multi-Touch")
        XCTAssertNil(panel.scheduledReturn)
    }

    func testSliderSurfaceIsFullyVisibleInUnpresentedLayout() throws {
        _ = NSApplication.shared
        let panel = SliderPanel()
        let surface = panel.prepareSliderLayout()
        let window = try XCTUnwrap(surface.window)
        defer { window.close() }
        XCTAssertFalse(window.isVisible)
        for size in [CGSize(width: 760, height: 480), CGSize(width: 520, height: 360)] {
            window.setContentSize(size)
            window.contentView?.layoutSubtreeIfNeeded()
            XCTAssertFalse(surface.bounds.isEmpty)
            XCTAssertFalse(surface.isHiddenOrHasHiddenAncestor)
            XCTAssertTrue(surface.visibleRect.contains(surface.bounds))
            XCTAssertTrue(DirectSurface.fullyVisible(surface),
                          "visible: \(surface.visibleRect), bounds: \(surface.bounds)")
            XCTAssertEqual(panel.setupButton.title, "Set Up Multi-Touch")
            XCTAssertTrue(panel.setupButton.target === panel)
            XCTAssertGreaterThan(panel.setupButton.frame.minX, panel.toggle.frame.maxX)
            let registered = surface.frame
            panel.toggle.title = "Stop"
            window.contentView?.layoutSubtreeIfNeeded()
            XCTAssertEqual(surface.frame, registered)
            panel.toggle.title = "Use Manual Grant"
            XCTAssertFalse(window.isVisible)
        }
    }

    func testSurfaceAcceptsFullCoverageButRejectsRealClippingAndHiddenViews() {
        let parent = NSView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
        parent.clipsToBounds = true
        let child = NSView(frame: CGRect(x: 30, y: 10, width: 200, height: 100))
        parent.addSubview(child)
        child.clipsToBounds = false
        XCTAssertTrue(DirectSurface.fullyVisible(child),
                      "visible: \(child.visibleRect), bounds: \(child.bounds)")
        child.clipsToBounds = true
        XCTAssertTrue(DirectSurface.fullyVisible(child))
        child.clipsToBounds = false
        child.setFrameOrigin(CGPoint(x: -1, y: 10))
        XCTAssertFalse(DirectSurface.fullyVisible(child))
        child.setFrameOrigin(CGPoint(x: 30, y: 10))
        parent.isHidden = true
        XCTAssertFalse(DirectSurface.fullyVisible(child))
        parent.isHidden = false
        child.isHidden = true
        XCTAssertFalse(DirectSurface.fullyVisible(child))
        child.isHidden = false
        child.setFrameSize(.zero)
        XCTAssertFalse(DirectSurface.fullyVisible(child))
    }

    func testDetachedConnectButtonReachesTheWindowCheckAndStaysDisconnected() {
        _ = NSApplication.shared
        let panel = SliderPanel()
        let button = panel.toggle
        XCTAssertNil(button.window)
        XCTAssertTrue(button.isEnabled)
        XCTAssertTrue(button.target === panel)
        XCTAssertEqual(button.title, "Use Manual Grant")
        XCTAssertNotEqual(panel.statusText, SliderPanel.connectionHint(.focus))
        button.performClick(nil)
        XCTAssertEqual(panel.statusText, SliderPanel.connectionHint(.focus))
        XCTAssertEqual(button.title, "Use Manual Grant")
        XCTAssertNil(button.window)
    }

    func testSetupExplainsDismissalWithoutSuggestingAManualGrant() {
        for hint in [SliderPanel.endHint(.focus), SliderPanel.resumeHint(.focus), DirectAccess.endHint(.focus)] {
            XCTAssertFalse(hint.contains("Paused"))
            XCTAssertFalse(hint.contains("Reconnect"))
            XCTAssertFalse(hint.contains("Lift"))
        }
        for reason in [DirectEnd.rejected, .focus, .timeout] {
            let hint = SliderPanel.setupHint(reason)
            XCTAssertTrue(hint.contains("one minute"))
            XCTAssertFalse(hint.contains("Lift"))
        }
        XCTAssertTrue(SliderPanel.setupHint(.transport).contains("Set Up Multi-Touch"))
        XCTAssertTrue(SliderPanel.setupHint(.invalid).contains("publisher"))
        XCTAssertTrue(SliderPanel.setupHint(.invalid).contains("display"))
        XCTAssertTrue(SliderPanel.connectionHint(.transport).contains("Set Up Multi-Touch"))
        XCTAssertFalse(SliderPanel.endHint(.rejected).contains("one minute"))
    }

    func testConnectDistinguishesLocalFailuresWithoutOpeningAWindow() {
        let failures: [DirectEnd] = [.focus, .geometry, .transport, .invalid, .busy]
        let hints = failures.map { SliderPanel.connectionHint($0) }
        XCTAssertEqual(Set(hints).count, failures.count)
        XCTAssertTrue(hints[0].contains("front"))
        XCTAssertTrue(hints[1].contains("display"))
        XCTAssertTrue(hints[2].contains("grant"))
        XCTAssertTrue(hints[3].contains("verify"))
        XCTAssertTrue(hints[4].contains("connected"))
        let coverage = SliderPanel.connectionHint(.covered)
        XCTAssertNotEqual(coverage, SliderPanel.connectionHint(.focus))
        XCTAssertTrue(coverage.contains("all sliders"))
        XCTAssertTrue(coverage.contains("windows"))
        XCTAssertTrue(coverage.contains("Settings"))
        XCTAssertTrue(SliderPanel.endHint(.busy).contains("choose"))
        XCTAssertTrue(SliderPanel.endHint(.busy).contains("too long"))
        XCTAssertTrue(SliderPanel.endHint(.device).contains("touch settings"))
        XCTAssertEqual(SliderPanel.endHint(.covered), coverage)
        XCTAssertTrue(SliderPanel.endHint(.timeout).contains("Reconnect"))
    }

    private final class Capture {
        var frames: [DirectFrame] = []
        var failures: [DirectEnd] = []
        var blocked: DirectEnd?
        var accepts = true
    }

    private func setupRoute(rejection: RejectionRules = .none, mapping: TouchMapping? = nil,
                            pointerReturn: PointerReturn = .backWhereItWas,
                            check: @escaping ([CGPoint]) -> DirectEnd? = { _ in nil })
        -> (TouchPipeline, DirectRouter, RecordingOutputs, Capture) {
        let outputs = RecordingOutputs()
        let route = DirectRouter()
        let capture = Capture()
        var driving = DeskFixture.driving(on: DeskFixture.hdmi, diagonal: 23.8,
                                          pointerReturn: pointerReturn, rejection: rejection)
        if let mapping { driving.mapping = mapping }
        let pipeline = TouchPipeline(id: DeskFixture.ilitekID, driving: driving,
                                     outputs: outputs, cancelOther: { _, _ in XCTFail() })
        pipeline.direct = route
        route.register(pipeline.id, source: DirectSource(touchscreen: UUID(), display: driving.displayID),
                       check: { capture.blocked ?? check($0) },
                       send: { capture.frames.append($0); return capture.accepts },
                       end: { capture.failures.append($0) })
        return (pipeline, route, outputs, capture)
    }

    func testSplitScanKeepsFirstReportTimeAndMapsBothFingersBeforeDelivery() throws {
        var display = DeskFixture.hdmi
        display.rotation = 90
        let fit = GlassAlignment(pictureRect: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5))
        let mapping = try XCTUnwrap(TouchMapping(orientation: Orientation(quarterTurns: 0, isFlipped: true),
                                                 alignment: fit, display: display, content: nil))
        let (p, _, out, c) = setupRoute(mapping: mapping)
        var reader = TouchFrameBuilder()
        let a = SlotReading(slot: 0, contactID: 2, tip: true, position: CGPoint(x: 0.375, y: 0.5))
        let b = SlotReading(slot: 0, contactID: 9, tip: true, position: CGPoint(x: 0.625, y: 0.625))
        XCTAssertNil(reader.add(TouchReport(contactCount: 2, scanTime: 67, slots: [a]), at: 12.125))
        let scan = try XCTUnwrap(reader.add(TouchReport(contactCount: 0, slots: [b]), at: 12.130))
        p.handle(scan)
        let frame = try XCTUnwrap(c.frames.first)
        var receiver = DirectReceiver(source: frame.source)
        let batch = try receiver.receive(frame, now: 12.14)
        XCTAssertEqual(batch.source.display, display.displayID)
        XCTAssertEqual(batch.time, 12.125)
        XCTAssertEqual(batch.events.map(\.phase), [.down, .down])
        // Flip x, normalize to the middle half, then rotate clockwise.
        XCTAssertEqual(batch.events.map(\.point.position), [CGPoint(x: 0.5, y: 0.75), CGPoint(x: 0.25, y: 0.25)])
        XCTAssertTrue(out.events.isEmpty)
        XCTAssertTrue(out.record.warps.isEmpty)
    }

    func testLiveContactsBypassEveryPointerActionAndRenewIDs() throws {
        let (p, _, out, c) = setupRoute()
        let frames = [glassFrame(1, (4,0.2,0.3), (9,0.8,0.6)), glassFrame(1.01, (9,0.1,0.4), (4,0.9,0.7)),
                      glassFrame(1.02, (9,0.1,0.4)), glassFrame(1.03, (4,0.1,0.4), (9,0.2,0.5)), glassFrame(1.04)]
        frames.forEach { p.handle($0) }
        XCTAssertEqual(c.frames.map(\.time), frames.map(\.time))
        XCTAssertEqual(c.frames.map { $0.points.count }, [2,2,1,2,0])
        guard c.frames.count == 5 else { return }
        XCTAssertEqual(c.frames[0].points.first?.id, c.frames[1].points.last?.id)
        XCTAssertNotEqual(c.frames[0].points.first?.id, c.frames[3].points.first?.id)
        XCTAssertTrue(out.events.isEmpty)
        XCTAssertNil(out.arbiter.owner)
        XCTAssertTrue(out.record.warps.isEmpty)
    }

    func testTwoRegisteredWindowsAlternateFiftyTimesWithoutEndingEitherConnection() throws {
        let (p, router, out, _) = setupRoute()
        router.revoke(.stopped)
        let sources = (0..<2).map { _ in DirectSource(touchscreen: UUID(), display: p.driving.displayID) }
        var front = 0
        let receivers = [Capture(), Capture()]
        var cancellations = [0, 0]
        for index in 0..<2 {
            let capture = receivers[index]
            router.register(p.id, source: sources[index], check: { _ in front == index ? nil : .focus },
                            send: { capture.frames.append($0); return true },
                            end: { capture.failures.append($0) },
                            interrupt: { _ in cancellations[index] += 1; return true })
        }
        for cycle in 0..<50 {
            let t = 1 + Double(cycle) * 0.1
            let old = front
            p.handle(glassFrame(t, (1,0.2,0.2), (2,0.8,0.8)))
            front = 1 - old
            if cycle.isMultiple(of: 2) { router.setAvailable(sources[old].session, false) }
            else { router.checkWindow() }
            router.setAvailable(sources[front].session, true)
            p.handle(glassFrame(t + 0.01, (1,0.5,0.4), (3,0.7,0.7)))
            p.handle(glassFrame(t + 0.02))
            XCTAssertEqual(receivers[0].frames.count + receivers[1].frames.count, cycle + 1)
            XCTAssertEqual(receivers[old].frames.last?.source, sources[old])
            XCTAssertEqual(cancellations[0] + cancellations[1], cycle + 1)
        }
        for capture in receivers {
            XCTAssertTrue(capture.failures.isEmpty)
            XCTAssertEqual(capture.frames.map(\.number), (1...25).map { UInt64($0) })
            XCTAssertEqual(Set(capture.frames.flatMap { $0.points.map(\.id) }).count, 50)
        }
        router.unregister(sources[1].session, .stopped)
        p.handle(glassFrame(7, (1,0.2,0.2)))
        p.handle(glassFrame(7.03))
        XCTAssertEqual(receivers[1].failures, [.stopped])
        XCTAssertEqual(receivers[0].frames.count, 27)
        XCTAssertTrue(out.events.isEmpty)
        XCTAssertTrue(out.record.warps.isEmpty)
    }

    func testReceiverExitDuringDragDoesNotHandHeldContactsToNextWindow() {
        let (p, router, out, _) = setupRoute()
        router.revoke(.stopped)
        let a = DirectSource(touchscreen: UUID(), display: p.driving.displayID)
        let b = DirectSource(touchscreen: UUID(), display: p.driving.displayID)
        let first = Capture(), second = Capture()
        for (source, capture) in [(a, first), (b, second)] {
            router.register(p.id, source: source, check: { _ in nil },
                            send: { capture.frames.append($0); return true },
                            end: { capture.failures.append($0) },
                            interrupt: { _ in XCTFail(); return false })
        }
        router.setAvailable(b.session, false)
        p.handle(glassFrame(1, (1,0.2,0.3), (2,0.8,0.4)))
        p.handle(glassFrame(1.02, (1,0.2,0.6), (2,0.8,0.2)))
        router.unregister(a.session, .transport)
        router.setAvailable(b.session, true)
        p.handle(glassFrame(1.04, (2,0.8,0.5), (3,0.4,0.6)))
        p.handle(glassFrame(1.06, (3,0.4,0.7)))
        p.handle(glassFrame(1.08))
        XCTAssertEqual(first.failures, [.transport])
        XCTAssertEqual(first.frames.map { $0.points.count }, [2,2])
        XCTAssertTrue(second.frames.isEmpty)
        p.handle(glassFrame(1.10, (1,0.2,0.5)))
        p.handle(glassFrame(1.12))
        XCTAssertEqual(second.frames.map { $0.points.count }, [1,0])
        XCTAssertTrue(second.failures.isEmpty)
        XCTAssertTrue(out.events.isEmpty)
        XCTAssertTrue(out.record.warps.isEmpty)
    }

    func testFirstDragAfterSwitchIgnoresOnlyOurHiddenIndicatorAndSystemCursor() {
        let (p, router, out, capture) = setupRoute()
        router.revoke(.stopped)
        capture.failures.removeAll()
        let source = DirectSource(touchscreen: UUID(), display: p.driving.displayID)
        let screen = CGRect(x: -2560, y: -770, width: 2560, height: 1440)
        let bounds = CGRect(x: -1525, y: -402, width: 760, height: 508)
        let surface = DirectSurface(window: 7, display: source.display, screen: screen, bounds: bounds,
                                    region: bounds.insetBy(dx: 24, dy: 110), scale: 1)
        func row(_ number: Int, _ pid: pid_t, _ level: Int32, _ rect: CGRect) -> [String: Any] {
            [kCGWindowNumber as String: number, kCGWindowOwnerPID as String: pid,
             kCGWindowLayer as String: level, kCGWindowBounds as String: rect.dictionaryRepresentation]
        }
        let target = row(7, 42, 0, bounds)
        let indicator = row(8, getpid(), CGWindowLevelForKey(.assistiveTechHighWindow), screen)
        let cursor = row(9, 468, CGWindowLevelForKey(.cursorWindow),
                         CGRect(x: -994, y: -59, width: 28, height: 40))
        var rows = [target]
        router.register(p.id, source: source, check: { points in
            WindowEligibility.evaluate(surface, pid: 42, points: points, hiddenIndicator: 8,
                                       isWindowServer: { $0 == 468 }, windows: rows)
        }, send: { capture.frames.append($0); return true },
           end: { capture.failures.append($0) }, interrupt: { _ in XCTFail(); return false })
        for (index, group) in [[cursor, target], [indicator, target], [cursor, indicator, target]].enumerated() {
            router.setAvailable(source.session, false)
            rows = group
            router.setAvailable(source.session, true)
            let t = Double(index + 1)
            p.handle(glassFrame(t, (1,0.46,0.41), (2,0.63,0.48)))
            p.handle(glassFrame(t + 0.03, (1,0.46,0.45), (2,0.63,0.43)))
            p.handle(glassFrame(t + 0.06))
            p.tick(at: t + 0.8)
            XCTAssertEqual(capture.frames.count, (index + 1) * 3)
        }
        XCTAssertEqual(capture.frames.map { $0.points.count }, [2,2,0,2,2,0,2,2,0])
        XCTAssertTrue(capture.failures.isEmpty)
        XCTAssertTrue(out.events.isEmpty)
        XCTAssertTrue(out.record.warps.isEmpty)
    }

    func testTapToFocusThenImmediateFreshDragDoesNotBecomeADoubleClick() {
        checkQuickReturn(.backWhereItWas, expected: [DeskFixture.pointerHome])
        checkQuickReturn(.staysWhereTouched, expected: [])
    }

    private func checkQuickReturn(_ mode: PointerReturn, expected: [CGPoint]) {
        let (p, router, out, capture) = setupRoute(pointerReturn: mode)
        router.revoke(.stopped)
        capture.failures.removeAll()
        let source = DirectSource(touchscreen: UUID(), display: p.driving.displayID)
        router.register(p.id, source: source, check: { _ in nil },
                        send: { capture.frames.append($0); return true },
                        end: { capture.failures.append($0) }, interrupt: { _ in XCTFail(); return false })
        router.setAvailable(source.session, false)
        p.handle(glassFrame(1, (1,0.3,0.3)))
        p.handle(glassFrame(1.05))
        XCTAssertTrue(capture.frames.isEmpty)
        XCTAssertEqual(out.count(.down), 1)
        XCTAssertEqual(out.count(.up), 1)
        XCTAssertFalse(p.canStartDirect)
        router.setAvailable(source.session, true)
        let events = out.events.count
        XCTAssertTrue(out.record.warps.isEmpty)
        p.handle(glassFrame(1.13, (2,0.3,0.3)))
        XCTAssertEqual(out.record.warps, expected)
        p.handle(glassFrame(1.17, (2,0.3,0.5), (3,0.7,0.4)))
        p.handle(glassFrame(1.20))
        p.tick(at: 2)
        XCTAssertEqual(capture.frames.map { $0.points.count }, [1,2,0])
        XCTAssertEqual(out.events.count, events)
        XCTAssertEqual(out.record.warps, expected)
        XCTAssertNil(out.arbiter.owner)
        XCTAssertTrue(capture.failures.isEmpty)
    }

    func testRealCoverStillReceivesAnOrdinaryDoubleClick() {
        let (p, router, out, capture) = setupRoute()
        router.revoke(.stopped)
        capture.failures.removeAll()
        let source = DirectSource(touchscreen: UUID(), display: p.driving.displayID)
        router.register(p.id, source: source, check: { _ in .covered },
                        send: { _ in XCTFail(); return false },
                        end: { capture.failures.append($0) }, interrupt: { _ in XCTFail(); return false })
        p.handle(glassFrame(1, (1,0.3,0.3)))
        p.handle(glassFrame(1.05))
        p.handle(glassFrame(1.13, (2,0.3,0.3)))
        p.handle(glassFrame(1.18))
        p.tick(at: 2)
        XCTAssertEqual(out.events.filter { $0.kind == .down }.map(\.clickState), [1,2])
        XCTAssertEqual(out.events.filter { $0.kind == .up }.map(\.clickState), [1,2])
        XCTAssertTrue(capture.failures.isEmpty)
    }

    func testCoverCancelsOnlyTheDragAndUncoverNeedsNoNewRegistration() {
        let (p, route, out, c) = setupRoute()
        route.revoke(.stopped)
        c.failures.removeAll()
        var interruptions = [DirectEnd]()
        let source = DirectSource(touchscreen: UUID(), display: p.driving.displayID)
        route.register(p.id, source: source, check: { _ in c.blocked },
                       send: { c.frames.append($0); return true }, end: { c.failures.append($0) },
                       interrupt: { interruptions.append($0); return true })
        p.handle(glassFrame(1, (1,0.2,0.4)))
        c.blocked = .covered
        route.checkWindow()
        p.handle(glassFrame(1.02))
        XCTAssertEqual(interruptions, [.covered])
        XCTAssertTrue(out.events.isEmpty)
        p.handle(glassFrame(1.1, (2,0.3,0.4)))
        p.handle(glassFrame(1.15))
        XCTAssertEqual(out.count(.down), 1)
        XCTAssertEqual(out.count(.up), 1)
        p.tick(at: 1.8)
        c.blocked = nil
        p.handle(glassFrame(2, (3,0.2,0.3)))
        p.handle(glassFrame(2.05))
        XCTAssertTrue(c.failures.isEmpty)
        XCTAssertEqual(c.frames.map(\.number), [1,2,3])
        XCTAssertEqual(c.frames.compactMap { $0.points.first?.id }, [1,2])
        XCTAssertEqual(out.count(.down), 1)
    }

    func testLostLiftOnlyEndsTheWindowWithAnActiveCapture() {
        let (p, router, _, _) = setupRoute()
        router.revoke(.stopped)
        let windows = [Capture(), Capture()]
        var front = -1
        for index in windows.indices {
            let source = DirectSource(touchscreen: UUID(), display: p.driving.displayID)
            router.register(p.id, source: source, check: { _ in front == index ? nil : .focus },
                            send: { windows[index].frames.append($0); return true },
                            end: { windows[index].failures.append($0) },
                            interrupt: { _ in true })
        }
        p.handle(glassFrame(1, (1,0.2,0.3)))
        p.tick(at: 3)
        p.handle(glassFrame(3.1))
        XCTAssertTrue(windows.allSatisfy { $0.failures.isEmpty })
        front = 0
        p.handle(glassFrame(4, (2,0.4,0.3)))
        p.tick(at: 6)
        p.handle(glassFrame(6.1))
        XCTAssertEqual(windows[0].failures, [.timeout])
        front = 1
        p.handle(glassFrame(7, (3,0.2,0.3)))
        p.handle(glassFrame(7.1))
        XCTAssertTrue(windows[1].failures.isEmpty)
        XCTAssertEqual(windows[1].frames.count, 2)
    }

    func testTouchStopUsesExactlyOneOrdinaryClickAndRemainsOff() {
        let (p, route, out, c) = setupRoute()
        route.revoke(.stopped)
        c.failures.removeAll()
        let source = DirectSource(touchscreen: UUID(), display: p.driving.displayID)
        route.register(p.id, source: source, check: { _ in .outside },
                       send: { _ in XCTFail(); return false }, end: { c.failures.append($0) },
                       interrupt: { _ in XCTFail(); return false })
        p.handle(glassFrame(1, (1,0.5,0.05)))
        p.handle(glassFrame(1.05))
        XCTAssertTrue(c.failures.isEmpty)
        XCTAssertEqual(out.count(.down), 1)
        XCTAssertEqual(out.count(.up), 1)
        route.unregister(source.session, .stopped)
        route.setAvailable(source.session, true)
        XCTAssertFalse(route.handles(p.id))
        XCTAssertEqual(c.failures, [.stopped])
    }

    func testFiftyCrossingsAndAlternatingLifts() throws {
        let (p, _, out, c) = setupRoute()
        var bank = SliderBank(count: 2)
        var receiver: DirectReceiver?
        var time: TimeInterval = 10
        func apply(_ frame: ContactFrame) throws {
            let before = c.frames.count
            p.handle(frame)
            XCTAssertEqual(c.frames.count, before + 1)
            let message = try XCTUnwrap(c.frames.last)
            if receiver == nil { receiver = DirectReceiver(source: message.source) }
            let changes = try XCTUnwrap(receiver?.receive(message, now: frame.time))
            bank.apply(changes) { $0.position }
            time += 0.01
        }
        for i in 0..<50 {
            try apply(glassFrame(time, (4,0.25,0.4), (7,0.75,0.5)))
            let owners = bank.owners
            XCTAssertEqual(owners.count, 2)
            try apply(glassFrame(time, (7,0.25,0.75), (4,0.75,0.25)))
            XCTAssertEqual(bank.owners, owners)
            XCTAssertEqual(bank.levels, [0.75, 0.25])
            let first = i.isMultiple(of: 2)
            try apply(glassFrame(time, (first ? 4 : 7,0.5,0.5)))
            XCTAssertEqual(bank.owners.count, 1)
            XCTAssertEqual(bank.levels, first ? [0.5,0.25] : [0.75,0.5])
            try apply(glassFrame(time))
            XCTAssertTrue(bank.owners.isEmpty)
        }
        XCTAssertEqual(c.frames.count, 200)
        XCTAssertTrue(c.failures.isEmpty)
        XCTAssertTrue(out.events.isEmpty)
        XCTAssertTrue(out.record.warps.isEmpty)
        XCTAssertNil(out.arbiter.owner)
    }

    func testAdditionalFingersAndContestedTrack() throws {
        let (p, _, out, c) = setupRoute()
        p.handle(glassFrame(1, (0,0.125,0.5), (1,0.375,0.5), (2,0.625,0.5),
                            (3,0.875,0.5), (4,0.125,0.25)))
        p.handle(glassFrame(1.01, (4,0.625,0.75)))
        let message = try XCTUnwrap(c.frames.first)
        var receiver = DirectReceiver(source: message.source)
        var bank = SliderBank(count: 4)
        bank.apply(try receiver.receive(message, now: 1)) { $0.position }
        XCTAssertEqual(bank.owners.count, 4)
        bank.apply(try receiver.receive(XCTUnwrap(c.frames.last), now: 1.01)) { $0.position }
        XCTAssertTrue(bank.owners.isEmpty)
        XCTAssertEqual(bank.levels, Array(repeating: 0.5, count: 4))
        XCTAssertTrue(out.events.isEmpty)
    }

    func testRestingPalmBeforeFirstFingerDoesNotStartDesktopInput() {
        let (p, _, out, c) = setupRoute(rejection: RejectionRules(palm: true))
        let palm = Contact(id: 1, position: CGPoint(x: 0.1, y: 0.2), isConfident: false)
        let finger = Contact(id: 2, position: CGPoint(x: 0.6, y: 0.4), isConfident: true)
        p.handle(ContactFrame(time: 1, contacts: [palm]))
        p.handle(ContactFrame(time: 1.01, contacts: [palm, finger]))
        p.handle(ContactFrame(time: 1.02, contacts: [palm]))
        p.handle(glassFrame(1.03))
        XCTAssertEqual(c.frames.flatMap(\.points).map(\.id), [1])
        XCTAssertEqual(c.frames.first?.time, 1.01)
        XCTAssertTrue(c.failures.isEmpty)
        XCTAssertTrue(out.events.isEmpty)
        XCTAssertTrue(out.record.warps.isEmpty)
        XCTAssertNil(out.arbiter.owner)
    }

    func testPalmAndBackpressureCancelWithoutSyntheticLift() {
        for palm in [true,false] {
            let (p, _, out, c) = setupRoute(rejection: RejectionRules(palm: true))
            p.handle(glassFrame(1, (1,0.3,0.6)))
            c.accepts = palm
            p.handle(ContactFrame(time: 1.02, contacts: [
                Contact(id: 1, position: CGPoint(x: 0.2, y: 0.3), isConfident: !palm)]))
            p.handle(glassFrame(1.03, (2,0.6,0.6)))
            p.handle(glassFrame(1.05))
            XCTAssertEqual(c.failures, [palm ? .rejected : .transport])
            XCTAssertFalse(c.frames.contains { $0.points.isEmpty })
            XCTAssertTrue(out.events.isEmpty)
        }
    }

    func testCoveredMidDragAndSilentDevice() {
        for reason in [DirectEnd.covered, .timeout] {
            let (p, _, out, c) = setupRoute()
            p.handle(glassFrame(1, (1,0.3,0.6)))
            if reason == .covered { c.blocked = .covered }
            p.tick(at: reason == .covered ? 1.01 : 3)
            p.handle(glassFrame(5, (2,0.6,0.6)))
            p.handle(glassFrame(5.05))
            XCTAssertEqual(c.failures, [reason])
            XCTAssertTrue(out.events.isEmpty)
        }
    }

    func testFreshTapOnAnotherWindowPassesThroughButOwnedDragNeverDoes() {
        let screen = CGRect(x: -1000, y: -50, width: 1000, height: 800)
        let bounds = screen.insetBy(dx: 200, dy: 120)
        let surface = DirectSurface(window: 7, display: DeskFixture.hdmi.displayID,
                                    screen: screen, bounds: bounds,
                                    region: bounds.insetBy(dx: 50, dy: 40), scale: 2)
        let window: [String: Any] = [kCGWindowNumber as String: 7, kCGWindowOwnerPID as String: 42,
                                     kCGWindowBounds as String: bounds.dictionaryRepresentation,
                                     kCGWindowLayer as String: 0]
        for alreadyDown in [false, true] {
            let (p, route, out, capture) = setupRoute { points in
                WindowEligibility.evaluate(surface, pid: 42, points: points, windows: [window])
            }
            if alreadyDown { p.handle(glassFrame(1, (1,0.5,0.5))) }
            p.handle(glassFrame(1.01, (1,0.05,0.5)))
            p.handle(glassFrame(1.06))
            XCTAssertEqual(capture.failures, [.focus])
            XCTAssertEqual(capture.frames.count, alreadyDown ? 1 : 0)
            XCTAssertEqual(out.count(.down), alreadyDown ? 0 : 1)
            XCTAssertEqual(out.count(.up), alreadyDown ? 0 : 1)
            XCTAssertFalse(route.suppressesLogging(p.id))
        }
    }

    func testTemporaryCoverLeavesTheWindowEnabledUntilStopOrRevocation() {
        _ = NSApplication.shared
        let panel = SliderPanel()
        defer { panel.toggle.window?.close() }
        _ = panel.prepareSliderLayout()
        panel.handle(.connecting)
        panel.handle(.ready(DirectSource(touchscreen: UUID(), display: 7)))
        panel.handle(.ended(.covered))
        XCTAssertTrue(panel.setupButton.isHidden)
        XCTAssertEqual(panel.toggle.title, "Stop")
        XCTAssertFalse(panel.statusText.contains("Reconnect"))
        panel.toggle.performClick(nil)
        panel.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        XCTAssertNil(panel.scheduledReturn)
        XCTAssertEqual(panel.statusText, SliderPanel.endHint(.stopped))
    }

    func testOutsideTouchEndsDirectSessionWithoutClickingTheReplacedButton() {
        let screen = CGRect(x: -1000, y: -50, width: 1000, height: 800)
        let surface = DirectSurface(window: 7, display: DeskFixture.hdmi.displayID,
                                    screen: screen, bounds: screen,
                                    region: screen.insetBy(dx: 100, dy: 80), scale: 1)
        let window: [String: Any] = [kCGWindowNumber as String: 7, kCGWindowOwnerPID as String: 42,
                                     kCGWindowBounds as String: screen.dictionaryRepresentation,
                                     kCGWindowLayer as String: 0]
        for addFinger in [false, true] {
            let (p, route, out, capture) = setupRoute { points in
                WindowEligibility.evaluate(surface, pid: 42, points: points, windows: [window])
            }
            // Stop is outside the registered tracks. Its title can become Connect before lift.
            p.handle(glassFrame(1, (1,0.5,0.05)))
            XCTAssertNil(route.target)
            XCTAssertEqual(capture.failures, [.outside])
            XCTAssertTrue(route.suppressesLogging(p.id))
            if addFinger {
                p.handle(glassFrame(1.01, (1,0.5,0.05), (2,0.3,0.5)))
                p.handle(glassFrame(1.02, (2,0.6,0.5)))
            }
            p.handle(glassFrame(1.05))
            XCTAssertFalse(route.suppressesLogging(p.id))
            XCTAssertTrue(capture.frames.isEmpty)
            XCTAssertTrue(out.events.isEmpty)
            XCTAssertTrue(out.record.warps.isEmpty)
            XCTAssertNil(out.arbiter.owner)
            p.handle(glassFrame(2, (1,0.5,0.5)))
            p.handle(glassFrame(2.05))
            XCTAssertEqual(out.count(.down), 1)
            XCTAssertEqual(out.count(.up), 1)
        }
    }

    func testLeavingControlMidDragCancelsAndDrainsBeforeNewInput() {
        let (p, route, out, capture) = setupRoute { points in
            points.contains { $0.y < 0.1 } ? .outside : nil
        }
        p.handle(glassFrame(1, (1,0.5,0.5)))
        p.handle(glassFrame(1.01, (1,0.5,0.05)))
        XCTAssertEqual(capture.failures, [.leftControls])
        XCTAssertEqual(capture.frames.count, 1)
        XCTAssertTrue(route.suppressesLogging(p.id))
        p.handle(glassFrame(1.02, (2,0.5,0.5)))
        p.handle(glassFrame(1.03))
        XCTAssertFalse(route.suppressesLogging(p.id))
        XCTAssertTrue(out.events.isEmpty)
    }

    func testIneligibleWindowKeepsOrdinaryTapAndDoesNotLeakContacts() {
        let (p, _, out, c) = setupRoute()
        c.blocked = .focus
        p.handle(glassFrame(1, (1,0.2,0.2)))
        c.blocked = nil
        p.handle(glassFrame(1.05))
        XCTAssertEqual(out.count(.down), 1)
        XCTAssertEqual(c.failures, [.focus])
        XCTAssertTrue(c.frames.isEmpty)
    }

    func testCompetingReceiverIsRefused() {
        let (p, route, _, c) = setupRoute()
        var refused: DirectEnd?
        route.register(p.id, source: DirectSource(touchscreen: UUID(), display: p.driving.displayID),
                       check: { _ in nil }, send: { _ in XCTFail(); return false }, end: { refused = $0 })
        p.handle(glassFrame(1, (1,0.2,0.2)))
        XCTAssertEqual(refused, .busy)
        XCTAssertEqual(c.frames.count, 1)
    }

    func testCancellationDrainsThroughAnActualLift() {
        let (p, route, out, c) = setupRoute()
        p.handle(glassFrame(1, (1,0.1,0.1)))
        route.revoke(.focus)
        p.handle(glassFrame(1.1, (1,0.2,0.2)))
        p.tick(at: 3)
        p.handle(glassFrame(6, (2,0.3,0.3)))
        p.handle(glassFrame(6.1))
        XCTAssertEqual(c.failures, [.focus])
        XCTAssertTrue(out.events.isEmpty)
        p.handle(glassFrame(7, (2,0.4,0.4)))
        p.handle(glassFrame(7.1))
        XCTAssertEqual(out.count(.down), 1)
    }
}
