import AppKit
import XCTest
@testable import DirectSliderDemo
@testable import TactileApp
@testable import TactileDirect
import TactileScreens

/// Simulate AppKit and workspace observations on a virtual clock. No live
/// windows, signed peers, hardware or Keychain entries are involved.
@MainActor
final class DirectReturnTests: XCTestCase {
    func testRealPendingClientCancelsOnceAcrossFiftyWindowReturns() async throws {
        _ = NSApplication.shared
        let panel = SliderPanel()
        let view = panel.prepareSliderLayout()
        let window = try XCTUnwrap(view.window)
        defer { window.close() }
        var statuses: [DirectStatus] = []
        let client = DirectClient(onBatch: { _ in XCTFail("No input before registration") },
                                  onStatus: { statuses.append($0) })
        for cycle in 0..<50 {
            statuses.removeAll()
            XCTAssertFalse(window.isVisible)
            try client.resumeIfAllowed(in: view)
            XCTAssertThrowsError(try client.resumeIfAllowed(in: view)) {
                XCTAssertEqual($0 as? DirectEnd, .busy)
            }
            if cycle.isMultiple(of: 2) {
                client.stop()
            } else {
                NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
            }
            client.stop()
            await Task.yield()
            XCTAssertEqual(statuses, [.connecting, .ended(cycle.isMultiple(of: 2) ? .stopped : .focus)])
        }
    }

    func testTitleBarDragDefersResumeUntilPointerReleaseAndStableWindow() {
        var activation = DirectActivation()
        for time in [0.0, 0.1, 0.3, 0.6, 0.8] {
            XCTAssertEqual(activation.check(elapsed: time, active: true, key: true, visible: true,
                                             frontmost: true, pointerDown: time < 0.8), .wait)
        }
        XCTAssertEqual(activation.check(elapsed: 0.86, active: true, key: true, visible: true, frontmost: true), .connect)
    }

    func testLongDragNeedsNoExtraWindowMoveAfterMouseUp() {
        var activation = DirectActivation()
        for ms in stride(from: 0, through: 4100, by: 25) {
            XCTAssertEqual(activation.check(elapsed: Double(ms) / 1000, active: true, key: true,
                                             visible: true, frontmost: true, pointerDown: ms < 4100), .wait)
        }
        XCTAssertEqual(activation.check(elapsed: 4.14, active: true, key: true, visible: true, frontmost: true), .wait)
        XCTAssertEqual(activation.check(elapsed: 4.16, active: true, key: true, visible: true, frontmost: true), .connect)
        XCTAssertEqual(activation.check(elapsed: 4.2, active: true, key: true, visible: true, frontmost: true), .cancel)
    }

    func testHeldPointerNeverOutlivesFocusOrOverallDeadline() {
        for loss in 0..<4 {
            var activation = DirectActivation()
            XCTAssertEqual(activation.check(elapsed: 0, active: true, key: true, visible: true,
                                             frontmost: true, pointerDown: true), .wait)
            XCTAssertEqual(activation.check(elapsed: loss == 3 ? 30 : 2, active: loss != 0, key: loss != 1,
                                             visible: true, frontmost: loss != 2, pointerDown: true), .cancel)
            XCTAssertEqual(activation.check(elapsed: 30.1, active: true, key: true,
                                             visible: true, frontmost: true), .cancel)
        }
    }

    func testOnlyInitialActivationCanBeLate() {
        var activation = DirectActivation()
        XCTAssertEqual(activation.check(elapsed: 0, active: false, key: true, visible: true, frontmost: false), .wait)
        XCTAssertEqual(activation.check(elapsed: 0.06, active: true, key: true, visible: true, frontmost: true), .wait)
        var resigned = activation
        XCTAssertEqual(resigned.check(elapsed: 0.08, active: false, key: true, visible: true, frontmost: true), .cancel)
        XCTAssertEqual(activation.check(elapsed: 0.12, active: true, key: true, visible: true, frontmost: true), .connect)
        var inactive = DirectActivation()
        XCTAssertEqual(inactive.check(elapsed: 0.1, active: false, key: true, visible: true, frontmost: true), .cancel)
    }

    func testUnknownEndAfterConnectionOffersNeutralRecovery() {
        var state = SliderRecovery()
        state.connected()
        XCTAssertTrue(SliderPanel.endHint(.invalid, wasConnected: state.wasConnected).contains("Reconnect"))
        state.ended(.invalid, silent: false)
        XCTAssertEqual(state.button, "Reconnect")
        XCTAssertFalse(state.wasConnected)
        state.ended(.invalid, silent: true)
        XCTAssertEqual(state.button, "Set Up Multi-Touch")
        XCTAssertTrue(SliderPanel.endHint(.invalid).contains("verify"))
    }

    func testFiftyReturnsWithOneRememberedApprovalAndFreshCaptures() throws {
        let scope = DirectApproval(identifier: "org.example.Sliders", team: "ABCDE12345",
                                   signature: Data(repeating: 1, count: 20),
                                   panel: TouchscreenID(rawValue: "test"), display: "test-display")
        var approvals = DirectApprovals()
        approvals.apply(.remember, to: scope)
        let screen = CGRect(x: 0, y: 0, width: 800, height: 600)
        let surface = DirectSurface(window: 8, display: 3, screen: screen, bounds: screen,
                                    region: screen, scale: 1)
        let panel = UUID()
        var sliders = SliderBank(count: 4)
        for cycle in 0..<50 {
            let time = try XCTUnwrap(readyTime(cycle), "Return \(cycle)")
            var input = Wire()
            let bytes = try Wire.encode(.setup(surface, interactive: false))
            let messages = try input.append(bytes)
            guard messages.count == 1, case .setup(let target, let interactive) = messages[0],
                  target == surface, !interactive,
                  approvals.decision(for: scope, interactive: interactive) == .allow else {
                return XCTFail("Expected one silent approval at return \(cycle)")
            }

            let source = DirectSource(touchscreen: panel, display: target.display)
            var receiver = DirectReceiver(source: source)
            let now = Double(cycle + 1) + time
            let points = [DirectPoint(id: 1, position: CGPoint(x: 0.125, y: 0.75)),
                          DirectPoint(id: 2, position: CGPoint(x: 0.875, y: 0.25))]
            let frame = DirectFrame(source: source, number: 1, time: now, points: points)
            sliders.apply(try receiver.receive(frame, now: now)) { target.relative($0.position) }
            XCTAssertEqual(sliders.owners, [1: 0, 2: 3], "Return \(cycle)")
            let cancelled = receiver.cancel(.focus, now: now + 0.02)
            XCTAssertEqual(cancelled.events.map(\.phase), [.cancel(.focus), .cancel(.focus)])
            sliders.apply(cancelled) { _ in nil }
            XCTAssertTrue(sliders.owners.isEmpty)
            sliders.reset()
        }
        approvals.forget(scope)
        XCTAssertEqual(approvals.decision(for: scope, interactive: false), .refuse)
    }

    private func readyTime(_ cycle: Int) -> TimeInterval? {
        // Alternate the two early symptoms: key but invisible at 2 ms,
        // or key before the workspace catches up at 3 ms. Vary subsequent
        // observation order and briefly lose readiness on every third return.
        let early = 2 + cycle % 2
        let lag = 10 + 6 * cycle
        let keyAt = cycle % 5 == 4 ? lag : 0
        let visibleAt = cycle.isMultiple(of: 2) ? lag : 0
        let frontAt = cycle.isMultiple(of: 2) ? 0 : lag
        let step = 25 + cycle % 7
        let first = early + ((lag - early + step - 1) / step) * step
        let interruption = cycle.isMultiple(of: 3) ? first + step : nil
        let stable = interruption.map { $0 + step } ?? first
        var activation = DirectActivation()
        var result: TimeInterval?
        for ms in stride(from: early, through: 520, by: step) {
            let time = Double(ms) / 1000
            let decision = activation.check(elapsed: time, active: true, key: ms >= keyAt,
                                            visible: ms >= visibleAt && ms != interruption,
                                            frontmost: ms >= frontAt)
            let context = "Return \(cycle) at \(ms) ms"
            if result != nil {
                XCTAssertEqual(decision, .cancel, context)
            } else if ms < stable + 50 {
                XCTAssertEqual(decision, .wait, context)
            } else if decision == .connect {
                XCTAssertLessThan(ms, 500, context)
                result = time
            } else {
                // At exactly 50 ms a floating point difference may round down.
                XCTAssertEqual(ms, stable + 50, context)
                XCTAssertEqual(decision, .wait, context)
            }
        }
        return result
    }

    func testInterruptedReturnsNeverConnectOnLaterSamples() {
        for cycle in 0..<50 {
            var activation = DirectActivation()
            let step = 25 + cycle / 15
            let lostFocusAt = step * (1 + cycle % 15)
            for ms in stride(from: 0, through: 550, by: step) {
                let active = ms != lostFocusAt
                let decision = activation.check(elapsed: Double(ms) / 1000, active: active,
                                                key: true, visible: true,
                                                frontmost: ms >= lostFocusAt - step)
                XCTAssertEqual(decision, ms < lostFocusAt ? .wait : .cancel,
                               "Interrupted return \(cycle) at \(ms) ms")
            }
        }
    }

    func testSilentReturnExplainsWhatPreventedConnection() {
        XCTAssertTrue(SliderPanel.resumeHint(.covered).contains("Move Settings"))
        XCTAssertTrue(SliderPanel.resumeHint(.geometry).contains("paired display"))
        XCTAssertTrue(SliderPanel.resumeHint(.device).contains("touch settings"))
        XCTAssertTrue(SliderPanel.resumeHint(.rejected).contains("Set Up Multi-Touch"))
        XCTAssertTrue(SliderPanel.resumeHint(.transport).contains("Reconnect"))
        XCTAssertTrue(SliderPanel.endHint(.geometry).contains("paired display"))
        XCTAssertTrue(DirectAccess.endHint(.geometry).contains("paired display"))
        XCTAssertTrue(SliderPanel.endHint(.outside).contains("outside"))
        XCTAssertTrue(SliderPanel.setupHint(.firstTouch).contains("Tap"))
    }

    func testRecoveryIsBoundedAndNeverRestartsAfterAnExplicitStop() {
        var state = SliderRecovery()
        for reason in [DirectEnd.leftControls, .busy] {
            state.connected()
            state.ended(reason, silent: reason == .busy)
            XCTAssertEqual(state.button, "Reconnect")
            XCTAssertTrue(state.consumeRetry())
            state.ended(.busy, silent: true)
            XCTAssertFalse(state.consumeRetry())
        }
        for reason in [DirectEnd.stopped, .rejected, .outside, .device, .invalid] {
            state.connected()
            state.ended(reason, silent: true)
            XCTAssertFalse(state.consumeRetry())
            if reason == .stopped { XCTAssertFalse(state.canReturn) }
            if reason == .rejected { XCTAssertEqual(state.button, "Set Up Multi-Touch") }
        }
    }
}
