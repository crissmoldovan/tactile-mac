import TactileApp
import TactileDevices
import TactileScreens
import XCTest

/// The real model with fake outputs. Preparation must never show a circle or send an event.
@MainActor
final class CirclePreparationTests: XCTestCase {
    private typealias Desk = DeskFixture

    private func start(circles: Bool = true) throws -> ModelHarness {
        var settings = Desk.settings
        settings.touchscreens[Desk.ilitekID]?.showsCircles = circles
        let harness = try ModelHarness(settings: settings)
        addTeardownBlock { @MainActor in harness.cleanUp() }
        harness.source.plugIn(Desk.ilitek())
        harness.model.start()
        return harness
    }

    func testPreparesBeforeFirstTouchAndReusesAfterIdle() throws {
        let harness = try start()
        let record = harness.outputs.record
        XCTAssertEqual(record.preparedDisplays, [Desk.hdmi.displayID])
        XCTAssertTrue(record.circles.isEmpty)
        XCTAssertTrue(record.events.isEmpty)
        harness.tick(after: 3600)
        let time = harness.clock
        harness.send([glassFrame(time, (1, 0.3, 0.5)), glassFrame(time + 0.05)], from: Desk.ilitekHandle)
        XCTAssertEqual(record.preparedDisplays, [Desk.hdmi.displayID])
        XCTAssertEqual(harness.outputs.count(.down), 1)
        XCTAssertEqual(record.circles.count, 2)
    }

    func testPreparesAgainOnWakeAndDisplayReturn() throws {
        let harness = try start()
        let record = harness.outputs.record
        record.preparedDisplays.removeAll()
        harness.conditions.sleep()
        XCTAssertTrue(record.preparedDisplays.isEmpty)
        harness.conditions.wake()
        XCTAssertEqual(record.preparedDisplays, [Desk.hdmi.displayID])
        record.preparedDisplays.removeAll()
        harness.displays.set([])
        XCTAssertTrue(record.preparedDisplays.isEmpty)
        harness.displays.set(Desk.displays)
        XCTAssertEqual(record.preparedDisplays, [Desk.hdmi.displayID])
        XCTAssertTrue(record.circles.isEmpty)
        XCTAssertTrue(record.events.isEmpty)
    }

    func testDisabledCirclesWaitUntilEnabled() throws {
        let harness = try start(circles: false)
        let record = harness.outputs.record
        XCTAssertTrue(record.preparedDisplays.isEmpty)
        harness.model.perform(.setShowsCircles(Desk.ilitekID, true))
        XCTAssertEqual(record.preparedDisplays, [Desk.hdmi.displayID])
        harness.model.perform(.setShowsCircles(Desk.ilitekID, false))
        XCTAssertEqual(record.preparedDisplays, [Desk.hdmi.displayID])
        XCTAssertTrue(record.circles.isEmpty)
    }
}
