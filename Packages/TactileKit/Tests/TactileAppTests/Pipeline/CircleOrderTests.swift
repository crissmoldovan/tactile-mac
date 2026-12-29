import CoreGraphics
import TactileApp
import TactileScreens
import XCTest

/// Captures all outgoing events. No windows, device input or pointer changes.
@MainActor
final class CircleOrderTests: XCTestCase {
    private func replay(circles: Bool, checkOrder: Bool = false, lead: CircleLead = CircleLead()) -> RecordingOutputs {
        let outputs = RecordingOutputs()
        var driving = DeskFixture.driving(on: DeskFixture.hdmi, diagonal: 23.8, showsCircles: circles)
        driving.circleLead = lead
        let pipeline = TouchPipeline(id: DeskFixture.ilitekID, driving: driving,
                                     outputs: outputs, cancelOther: { _, _ in XCTFail() })
        var expected: CGPoint?
        outputs.appAnswer = { [weak outputs] _ in
            if checkOrder {
                guard case let .show(_, fingers, _, _) = outputs?.record.circles.last else {
                    XCTFail("No circle before automatic drag lookup")
                    return nil
                }
                XCTAssertEqual(fingers[0], expected, "The current report must be drawn before lookup")
            }
            return nil
        }
        for i in 0..<12 {
            let location = CGPoint(x: 0.25 + 0.01 * CGFloat(i), y: 0.5)
            expected = driving.mapping.displayPoint(forGlass: location)
            pipeline.handle(glassFrame(1 + Double(i) * 0.010, (0, location.x, location.y)))
        }
        pipeline.handle(glassFrame(1.13))
        return outputs
    }

    func testDrawsCurrentReportBeforeLookupAndPointerMove() throws {
        let outputs = replay(circles: true, checkOrder: true)
        XCTAssertEqual(outputs.record.appQuestions.count, 1)
        let log = outputs.record.log
        XCTAssertLessThan(try XCTUnwrap(log.first("circles show")), try XCTUnwrap(log.first("event move")))
        XCTAssertEqual(outputs.record.circles.count, 13)
    }

    func testSliderChangesOnlyDrawingAndUsesReportTime() {
        let baseline = replay(circles: true)
        for amount in CircleLead.Amount.allCases {
            let outputs = replay(circles: true, lead: CircleLead(isEnabled: true, choice: amount))
            XCTAssertEqual(outputs.events, baseline.events)
            XCTAssertEqual(outputs.record.warps, baseline.record.warps)
            XCTAssertEqual(outputs.record.circles, baseline.record.circles)
            XCTAssertEqual(outputs.circleMotions.map(\.milliseconds), Array(repeating: amount.rawValue, count: 12))
            XCTAssertEqual(outputs.circleMotions.map(\.time), (0..<12).map { 1 + Double($0) * 0.010 })
        }
    }

    func testDrawingPreservesAllDragEventsAndTheirLocations() {
        let withCircles = replay(circles: true)
        let without = replay(circles: false)
        XCTAssertTrue(without.record.circles.isEmpty)
        XCTAssertEqual(withCircles.events, without.events)
        XCTAssertEqual(withCircles.count(.down), 1)
        XCTAssertGreaterThan(withCircles.count(.drag), 0)
        XCTAssertEqual(withCircles.count(.up), 1)
        XCTAssertEqual(withCircles.record.warps, without.record.warps)
    }
}
