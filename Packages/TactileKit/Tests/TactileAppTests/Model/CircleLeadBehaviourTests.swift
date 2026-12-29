import Foundation
import TactileApp
import TactileScreens
import XCTest

final class CircleLeadBehaviourTests: XCTestCase {
    func testSavedChoiceAffectsOnlyTheSelectedScreenAndItsDrawing() throws {
        var inputs = DeskFixture.inputs
        let first = DeskFixture.ilitekID
        let other = DeskFixture.stripID
        let before = Resolver.resolve(inputs)
        let settings = try XCTUnwrap(inputs.settings.touchscreens[first])
        let data = try JSONEncoder().encode(settings)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json["circleLeadEnabled"] = true
        json["circleLeadAmount"] = "more"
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
