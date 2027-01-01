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
    func testColdReceiverFirstObservesBackgroundLaunchWithoutActivation() throws {
        _ = NSApplication.shared
        let panel = SliderPanel()
        let window = try XCTUnwrap(panel.prepareSliderLayout().window)
        defer { window.close() }
        let center = NotificationCenter()
        var matches = false
        panel.observeWorkspace(center, isTactile: { _ in matches })
        let launched = Notification(name: NSWorkspace.didLaunchApplicationNotification, object: nil,
            userInfo: [NSWorkspace.applicationUserInfoKey: NSRunningApplication.current])
        center.post(launched)
        XCTAssertNil(panel.scheduledReturn)
        matches = true
        center.post(launched)
        let attempt = try XCTUnwrap(panel.scheduledReturn, "Background launch missed the waiting window")
        panel.observeService(.current, launched: true)
        XCTAssertTrue(panel.scheduledReturn === attempt, "One launch can produce both kinds of notification")
        panel.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
        XCTAssertTrue(attempt.isCancelled)
        XCTAssertNil(panel.scheduledReturn)
        panel.handle(.ended(.stopped))
        panel.observeService(nil)
        center.post(launched)
        XCTAssertNil(panel.scheduledReturn)
    }

    func testRegisteredWindowChecksOnceOnDeviceLossAndStopCancelsReturn() throws {
        _ = NSApplication.shared
        let panel = SliderPanel()
        let window = try XCTUnwrap(panel.prepareSliderLayout().window)
        defer { window.close() }
        panel.handle(.connecting)
        panel.handle(.ready(DirectSource(touchscreen: UUID(), display: 7)))
        panel.handle(.ended(.device))
        let first = try XCTUnwrap(panel.scheduledReturn)
        panel.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
        XCTAssertTrue(first.isCancelled)
        panel.handle(.connecting)
        panel.handle(.waitingForPanel)
        XCTAssertTrue(panel.setupButton.isHidden)
        XCTAssertEqual(panel.toggle.title, "Stop")
        XCTAssertFalse(panel.statusText.contains("Reconnect"))
        panel.handle(.ended(.device))
        XCTAssertNil(panel.scheduledReturn, "An unsuccessful probe must not loop")
        panel.handle(.ended(.stopped))
        panel.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        XCTAssertNil(panel.scheduledReturn)
    }

    func testDemoLaunchUsesLastVerifiedDisplayEvenAfterDesktopRearrangement() {
        let size = CGSize(width: 760, height: 508)
        let paired = CGRect(x: -2560, y: -770, width: 2560, height: 1440)
        let other = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let screens = [("other", other), ("paired", paired)]
        XCTAssertEqual(SliderPanel.launchOrigin(saved: "paired", screens: screens, size: size),
                       CGPoint(x: -1660, y: -304))
        let moved = [("paired", other), ("other", paired)]
        XCTAssertEqual(SliderPanel.launchOrigin(saved: "paired", screens: moved, size: size),
                       CGPoint(x: 580, y: 286))
        for id in [nil, "", "disconnected"] {
            XCTAssertNil(SliderPanel.launchOrigin(saved: id, screens: screens, size: size))
        }
        XCTAssertNil(SliderPanel.launchOrigin(saved: "paired", screens: screens + [("paired", other)], size: size))
        XCTAssertNil(SliderPanel.launchOrigin(saved: "paired", screens: [("paired", .zero)], size: size))
        for hint in [SliderPanel.resumeHint(.device), SliderPanel.setupHint(.device),
                     SliderPanel.connectionHint(.device)] {
            XCTAssertTrue(hint.contains("paired display"))
            XCTAssertTrue(hint.contains("Tactile"))
        }
    }

    func testEnabledWindowReturnsWhenWorkspaceCatchesUpWithoutAnotherFocusEvent() async {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        var samples = 0
        let follow = DirectWindowReturn { _ in
            samples += 1
            return samples < 3 ? .settling : .ready
        }
        let returned = expectation(description: "One silent return without another key notification")
        returned.assertForOverFulfill = true
        follow.arm(in: window) {
            XCTAssertGreaterThanOrEqual(samples, 3)
            returned.fulfill()
        }
        await fulfillment(of: [returned], timeout: 3)
        XCTAssertFalse(window.isVisible)
        follow.cancel()
    }

    func testForegroundObserverIgnoresBackgroundAndCancelsQueuedReturnOnStop() async {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        var active = false
        let follow = DirectWindowReturn { _ in active ? .ready : .inactive }
        let unexpected = expectation(description: "No request after Stop")
        unexpected.isInverted = true
        follow.arm(in: window) { unexpected.fulfill() }
        active = true
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        follow.cancel()
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        await fulfillment(of: [unexpected], timeout: 0.3)
    }

    func testColdProbeKeepsFirstTouchRefusalDistinctFromConnectionLoss() {
        var state = SliderRecovery()
        for reason in [DirectEnd.firstTouch, .rejected] {
            state.ended(reason, silent: true)
            XCTAssertEqual(state.button, "Set Up Multi-Touch")
            XCTAssertFalse(state.consumeRetry())
        }
        XCTAssertTrue(SliderPanel.resumeHint(.firstTouch).contains("Tap"))
        XCTAssertTrue(SliderPanel.resumeHint(.rejected).contains("Set Up Multi-Touch"))
        state.ended(.transport, silent: true)
        XCTAssertEqual(state.button, "Reconnect")
        XCTAssertFalse(SliderPanel.resumeHint(.transport).contains("Tap"))
        XCTAssertFalse(state.consumeRetry())
        state.connected()
        state.ended(.focus, silent: false)
        XCTAssertTrue(state.awaitingFocus)
        state.ended(.transport, silent: true)
        XCTAssertFalse(state.awaitingFocus)
        XCTAssertEqual(state.button, "Reconnect")
    }

    func testSilentReturnWaitsForLateWorkspaceEvenAfterWindowBecomesKey() {
        var activation = DirectActivation(automatic: true)
        for t in [0.0, 0.1, 1.49, 1.62, 2.0, 3.8] {
            XCTAssertEqual(activation.check(elapsed: t, active: true, key: true,
                visible: true, frontmost: false), .wait)
        }
        var neverFront = activation
        var switched = activation
        XCTAssertEqual(neverFront.check(elapsed: 5, active: true, key: true,
            visible: true, frontmost: false), .cancel)
        XCTAssertEqual(switched.check(elapsed: 3.81, active: false, key: true,
            visible: true, frontmost: false), .cancel)
        XCTAssertEqual(switched.check(elapsed: 3.9, active: true, key: true,
            visible: true, frontmost: true), .cancel)
        for t in [3.81, 3.85] {
            XCTAssertEqual(activation.check(elapsed: t, active: true, key: true,
                visible: true, frontmost: true), .wait)
        }
        XCTAssertEqual(activation.check(elapsed: 3.87, active: true, key: true,
            visible: true, frontmost: true), .connect)
    }

    func testInteractiveSetupAndNonKeyWindowsKeepShortDeadline() {
        for automatic in [false, true] {
            var activation = DirectActivation(automatic: automatic)
            XCTAssertEqual(activation.check(elapsed: 0, active: true, key: !automatic,
                visible: true, frontmost: false), .wait)
            XCTAssertEqual(activation.check(elapsed: 1.51, active: true, key: !automatic,
                visible: true, frontmost: false), .cancel)
        }
    }

    func testVisibleInactiveApprovalGetsOneForegroundHandoffBeforeArming() throws {
        var wire = Wire()
        let packets = try wire.append(Wire.encode(.presentingApproval))
        guard packets.count == 1, case .presentingApproval = packets.first else {
            return XCTFail("Missing presentation message")
        }
        var gate = ApprovalPromptGate()
        gate.shown(at: 2)
        var request = ApprovalActivation(interactive: true)
        XCTAssertTrue(try request.shouldActivate(callerInFront: true, serviceInFront: false))
        XCTAssertFalse(gate.canApprove(at: 2.69))
        XCTAssertTrue(gate.canApprove(at: 3))
        XCTAssertThrowsError(try request.shouldActivate(callerInFront: true, serviceInFront: false))
        var active = ApprovalActivation(interactive: true)
        XCTAssertFalse(try active.shouldActivate(callerInFront: false, serviceInFront: true))
        var silent = ApprovalActivation(interactive: false)
        XCTAssertThrowsError(try silent.shouldActivate(callerInFront: true, serviceInFront: false))
        var switched = ApprovalActivation(interactive: true)
        XCTAssertThrowsError(try switched.shouldActivate(callerInFront: false, serviceInFront: false)) {
            XCTAssertEqual($0 as? DirectEnd, .focus)
        }
    }

    func testTimeoutBackoffStopsOnSwitchAndResetsOnlyAfterStableInput() {
        var state = SliderRecovery()
        state.ended(.timeout, silent: false)
        XCTAssertFalse(state.consumeRetry(), "Never retry a prompt")
        for (index, delay) in [0.25, 0.5, 1.0].enumerated() {
            let start = Double(index) * 10
            state.connected(at: start)
            state.ended(.timeout, silent: false, at: start + 3)
            XCTAssertEqual(state.retryDelay, delay)
            XCTAssertTrue(state.consumeRetry())
        }
        state.connected(at: 30)
        state.ended(.timeout, silent: false, at: 60)
        XCTAssertTrue(state.consumeRetry())
        XCTAssertEqual(state.retryDelay, 0.25)
        state.ended(.focus, silent: true)
        XCTAssertFalse(state.consumeRetry())
        state.ended(.timeout, silent: true)
        XCTAssertTrue(state.consumeRetry(), "A silent foreground return can recover without another button press")
        XCTAssertEqual(state.retryDelay, 0.5)
        state.ended(.stopped, silent: false)
        state.ended(.timeout, silent: true)
        XCTAssertFalse(state.canReturn)
        XCTAssertFalse(state.consumeRetry())
    }

    /// Exercise the model, filter, window list, wire, router and slider captures
    /// together. Use fake hardware, in-memory approvals and a synthetic clock.
    func testTenInterruptedFourTrackSessions() throws {
        for cycle in 0..<10 {
            try exerciseTrial(cycle)
        }
    }

    func testTenFourTrackTrialsWithLongStallsOnEitherSide() throws {
        for cycle in 0..<10 {
            for delay in [3.0, 6.0, 9.0] {
                try exerciseTrial(cycle, driverDelay: delay)
                try exerciseTrial(cycle, receiverDelay: delay)
            }
        }
    }

    private func exerciseTrial(_ cycle: Int, driverDelay: TimeInterval = 0,
                               receiverDelay: TimeInterval = 0) throws {
        let h = try ModelHarness(settings: DeskFixture.settings)
        defer { h.cleanUp() }
        let device = DeskFixture.ilitekHandle
        h.source.plugIn(DeskFixture.ilitek())
        h.model.start()
        let pipeline = try XCTUnwrap(h.model.directPipeline(for: DeskFixture.ilitekID))
        let route = h.model.direct
        let scope = DirectApproval(identifier: "org.example.Sliders", team: "ABCDE12345",
                                   signature: Data([1]), panel: pipeline.id, display: "paired")
        let frame = pipeline.driving.displayFrame
        let surface = DirectSurface(window: 7, display: pipeline.driving.displayID, screen: frame,
                                    bounds: frame, region: frame, scale: 1)
        let windows: [[String: Any]] = [[kCGWindowNumber as String: 7, kCGWindowOwnerPID as String: 42,
                                        kCGWindowLayer as String: 0, kCGWindowBounds as String: frame.dictionaryRepresentation]]
        var approvals = DirectApprovals()
        var recovery = SliderRecovery()
        var bank = SliderBank(count: 4)
        var wire = Wire()
        let panelID = UUID()
        var sessions = Set<UUID>()
        var ended: [DirectEnd] = []
        let start = h.clock
        h.send([glassFrame(start, (1,0.2,0.2)), glassFrame(start + 0.06)], from: device)
        h.tick(after: 0.65)
        let taps = h.outputs.events.count
        let warps = h.outputs.record.warps.count
        for reason in [DirectEnd.timeout, .focus, .stopped] {
            let first = sessions.isEmpty
            let hello = try wire.append(Wire.encode(.setup(surface, interactive: first)))
            guard case .setup(let target, let interactive) = hello.first else { return XCTFail("Setup") }
            if first {
                XCTAssertEqual(approvals.decision(for: scope, interactive: interactive), .ask)
                var gate = ApprovalPromptGate()
                gate.shown(at: h.clock)
                h.tick(after: 1.1)
                XCTAssertTrue(gate.canApprove(at: h.clock))
                approvals.apply(.remember, to: scope)
            } else {
                XCTAssertFalse(interactive)
                XCTAssertNotNil(readyTime(cycle))
            }
            XCTAssertEqual(approvals.decision(for: scope, interactive: false), .allow)
            let check: ([CGPoint]) -> DirectEnd? = { points in
                WindowEligibility.evaluate(target, pid: 42, points: points, windows: windows)
            }
            XCTAssertEqual(DirectHandoff.evaluate(idle: pipeline.canStartDirect, elapsed: 0.65,
                                                   automatic: true) { check([]) }, .ready)
            let source = DirectSource(touchscreen: panelID, display: target.display)
            XCTAssertTrue(sessions.insert(source.session).inserted)
            var receiver = DirectReceiver(source: source)
            var clientEndTime: TimeInterval?
            route.register(pipeline.id, source: source, check: check, send: { frame in
                do {
                    let messages = try wire.append(Wire.encode(.frame(frame)))
                    guard case .frame(let decoded) = messages.first else { return false }
                    let batch = try receiver.receive(decoded, now: decoded.time + 0.005)
                    bank.apply(batch) { target.relative($0.position) }
                    return true
                } catch {
                    XCTFail("Frame rejected: \(error)")
                    return false
                }
            }, end: { cause in
                ended.append(cause)
                let now = clientEndTime ?? h.clock
                bank.apply(receiver.cancel(cause, now: now)) { _ in nil }
                XCTAssertTrue(bank.owners.isEmpty)
                bank.reset()
                recovery.ended(cause, silent: false, at: now)
            })
            recovery.connected(at: h.clock)
            let t = h.clock + 0.01
            h.send([glassFrame(t, (1,0.125,0.5), (2,0.375,0.5), (3,0.625,0.5), (4,0.875,0.5))], from: device)
            let owners = bank.owners
            XCTAssertEqual(owners.count, 4)
            h.send([glassFrame(t + 0.01, (1,0.875,0.25), (2,0.625,0.75), (3,0.375,0.5), (4,0.125,0.25))], from: device)
            XCTAssertEqual(bank.owners, owners)
            XCTAssertEqual(bank.levels, [0.75, 0.25, 0.5, 0.75])
            h.send([glassFrame(t + 0.02, (2,0.625,0.6))], from: device)
            XCTAssertEqual(bank.owners.count, 1)
            // Advance each endpoint's clock independently. The responsive
            // side checks at 100 ms intervals. No wall-clock sleeps, live
            // sockets or synthetic load on the Mac.
            let last = h.clock
            var nextAttempt = last
            if reason == .timeout && (driverDelay > 0 || receiverDelay > 0) {
                let service = DirectHeartbeat(setup: false, now: last)
                let client = DirectHeartbeat(setup: false, now: last)
                let serviceCheck = last + max(0.4, driverDelay)
                let clientCheck = last + max(0.4, receiverDelay)
                XCTAssertFalse(service.current(at: serviceCheck))
                XCTAssertFalse(client.current(at: clientCheck))
                nextAttempt = clientCheck
                clientEndTime = clientCheck
                h.clock = max(serviceCheck, clientCheck)
            }
            route.revoke(reason)
            XCTAssertEqual(ended.last, reason)
            if reason == .timeout {
                // A suspended driver cannot answer silent attempts. Charge
                // each failed attempt the actual setup heartbeat allowance.
                var attempts = 0
                repeat {
                    guard recovery.consumeRetry() else {
                        XCTFail("No automatic return after driver delay \(driverDelay), receiver delay \(receiverDelay)")
                        return
                    }
                    attempts += 1
                    guard attempts <= 3 else { return XCTFail("Unbounded retry") }
                    nextAttempt += recovery.retryDelay + 0.05
                    let setup = DirectHeartbeat(setup: true, now: nextAttempt)
                    let reply = max(nextAttempt, last + driverDelay) + 0.01
                    if setup.current(at: reply) {
                        nextAttempt = reply
                        break
                    }
                    while setup.current(at: nextAttempt) { nextAttempt += 0.1 }
                    recovery.ended(.timeout, silent: true, at: nextAttempt)
                } while true
            } else {
                XCTAssertFalse(recovery.consumeRetry())
            }
            XCTAssertFalse(pipeline.canStartDirect)
            h.send([glassFrame(h.clock + 0.08, (2,0.625,0.4)), glassFrame(h.clock + 0.18)], from: device)
            h.clock = max(nextAttempt, h.clock)
            XCTAssertTrue(pipeline.canStartDirect)
            XCTAssertEqual(h.outputs.events.count, taps)
            XCTAssertEqual(h.outputs.record.warps.count, warps)
        }
        XCTAssertFalse(recovery.canReturn)
        XCTAssertEqual(ended, [.timeout, .focus, .stopped])
        approvals.forget(scope)
        XCTAssertEqual(approvals.decision(for: scope, interactive: false), .refuse)
        let before = h.outputs.count(.down)
        h.send([glassFrame(h.clock + 1, (6,0.5,0.5)), glassFrame(h.clock + 1.05)], from: device)
        XCTAssertEqual(h.outputs.count(.down), before + 1)
        XCTAssertEqual(h.outputs.count(.up), before + 1)
    }

    func testInterruptedReadySessionRecoversAfterOneTwoOrThreeTimeouts() {
        for count in 1...3 {
            var recovery = SliderRecovery()
            recovery.connected()
            for attempt in 1...count {
                recovery.ended(.timeout, silent: attempt > 1)
                XCTAssertTrue(recovery.consumeRetry(), "Missed recovery after timeout \(attempt)")
                XCTAssertFalse(recovery.consumeRetry(), "No duplicate attempts")
            }
            recovery.connected()
            XCTAssertTrue(recovery.wasConnected)
        }
    }

    func testSlowMacCancelsOldCapturesBeforeSilentRecovery() throws {
        let source = DirectSource(touchscreen: UUID(), display: 1)
        let points = [DirectPoint(id: 1, position: CGPoint(x: 0.125, y: 0.4)),
                      DirectPoint(id: 2, position: CGPoint(x: 0.875, y: 0.8))]
        for delay in [0.105, 0.35, 0.8] {
            var receiver = DirectReceiver(source: source)
            var recovery = SliderRecovery()
            var bank = SliderBank(count: 4)
            recovery.connected()
            let first = DirectFrame(source: source, number: 1, time: 1, points: points)
            bank.apply(try receiver.receive(first, now: 1)) { $0.position }
            XCTAssertEqual(bank.owners.count, 2)
            var beat = DirectHeartbeat(setup: false, now: 1)
            let next = DirectFrame(source: source, number: 2, time: 1.01, points: points)
            do {
                guard beat.receive(1.01, at: 1.01 + delay) else { throw DirectEnd.timeout }
                _ = try receiver.receive(next, now: 1.01 + delay)
                XCTFail("Stale movement reached the sliders")
            } catch let reason as DirectEnd {
                XCTAssertEqual(reason, .timeout)
                bank.apply(receiver.cancel(reason, now: 1.01 + delay)) { _ in nil }
                XCTAssertTrue(bank.owners.isEmpty)
                recovery.ended(reason, silent: false)
                XCTAssertTrue(recovery.consumeRetry())
            }
        }
    }

    func testRepeatedShortSessionsHaveABoundedTimeoutBudget() {
        var recovery = SliderRecovery()
        for index in 1...4 {
            recovery.connected()
            recovery.ended(.timeout, silent: false)
            XCTAssertEqual(recovery.consumeRetry(), index <= 3)
        }
        recovery.userStarted()
        recovery.connected()
        recovery.ended(.timeout, silent: false)
        XCTAssertTrue(recovery.consumeRetry())
        recovery.ended(.focus, silent: true)
        XCTAssertFalse(recovery.consumeRetry())
        recovery.ended(.stopped, silent: true)
        XCTAssertFalse(recovery.canReturn)
        XCTAssertFalse(recovery.consumeRetry())
    }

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
