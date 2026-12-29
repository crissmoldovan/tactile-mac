import Foundation
@testable import TactileApp
import TactileScreens
import XCTest

final class CircleLeadBehaviourTests: XCTestCase {
    func testFiveMillisecondStepsAndRememberedAmount() throws {
        let stops = Array(stride(from: 30, through: 120, by: 5))
        XCTAssertEqual(CircleLead.Amount.allCases.map(\.rawValue), stops)
        XCTAssertEqual(CircleLeadSlider.amount(at: 15)?.rawValue, 105)
        XCTAssertEqual(CircleLeadSlider.labels.map(\.rawValue), [30, 45, 60, 75, 90, 105, 120])
        XCTAssertEqual(CircleLead().milliseconds, 0)
        XCTAssertEqual(CircleLead(isEnabled: true).milliseconds, 60)
        let id = DeskFixture.ilitekID
        var inputs = DeskFixture.inputs
        for (index, ms) in stops.enumerated() {
            let choice = try XCTUnwrap(CircleLeadSlider.amount(at: Double(index)))
            XCTAssertEqual(choice.rawValue, ms)
            XCTAssertEqual(CircleLeadSlider.index(of: choice), Double(index))
            var lead = CircleLead(isEnabled: true, choice: choice)
            inputs.settings = Resolver.apply(.setCircleLead(id, lead), to: inputs)
            let active = Resolver.resolve(inputs)
            XCTAssertEqual(active.touchscreens.first { $0.id == id }?.driving?.circleLead.milliseconds, ms)
            inputs.settings = Resolver.apply(.setShowsCircles(id, false), to: inputs)
            XCTAssertEqual(inputs.settings.touchscreens[id]?.circleLead, lead)
            lead.isEnabled = false
            inputs.settings = Resolver.apply(.setCircleLead(id, lead), to: inputs)
            XCTAssertEqual(inputs.settings.touchscreens[id]?.circleLead.milliseconds, 0)
            XCTAssertEqual(inputs.settings.touchscreens[id]?.circleLead.choice, choice)
            inputs.settings = Resolver.apply(.setShowsCircles(id, true), to: inputs)
            XCTAssertEqual(inputs.settings.touchscreens[DeskFixture.stripID]?.circleLead, CircleLead())
        }
        XCTAssertNil(CircleLeadSlider.amount(at: .nan))
        XCTAssertNil(CircleLeadSlider.amount(at: -1))
        XCTAssertNil(CircleLeadSlider.amount(at: Double(stops.count)))
    }

    func testSavedChoiceAffectsOnlyTheSelectedScreenAndItsDrawing() throws {
        var inputs = DeskFixture.inputs
        let first = DeskFixture.ilitekID
        let other = DeskFixture.stripID
        let before = Resolver.resolve(inputs)
        let settings = try XCTUnwrap(inputs.settings.touchscreens[first])
        let data = try JSONEncoder().encode(settings)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json["circleLeadEnabled"] = true
        json["circleLeadMS"] = 90
        inputs.settings.touchscreens[first] = try JSONDecoder().decode(
            TouchscreenSettings.self, from: JSONSerialization.data(withJSONObject: json))

        let after = Resolver.resolve(inputs)
        XCTAssertEqual(before.touchscreens.first { $0.id == other }, after.touchscreens.first { $0.id == other })
        XCTAssertEqual(before.snapshot.touchscreens.first { $0.id == other },
                       after.snapshot.touchscreens.first { $0.id == other })
        XCTAssertNotEqual(before.snapshot.touchscreens.first { $0.id == first }?.behaviour,
                          after.snapshot.touchscreens.first { $0.id == first }?.behaviour)
        let old = try XCTUnwrap(before.touchscreens.first { $0.id == first }?.driving)
        let new = try XCTUnwrap(after.touchscreens.first { $0.id == first }?.driving)
        XCTAssertNotEqual(old, new)
        XCTAssertEqual(old.mapping, new.mapping)
        XCTAssertEqual(old.options, new.options)
        XCTAssertEqual(old.oneFinger, new.oneFinger)
        XCTAssertEqual(old.pointerReturn, new.pointerReturn)
    }
}
