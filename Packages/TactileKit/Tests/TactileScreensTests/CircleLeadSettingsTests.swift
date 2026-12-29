import Foundation
import TactileScreens
import XCTest

final class CircleLeadSettingsTests: XCTestCase {
    private func read(_ json: String) throws -> TouchscreenSettings {
        try JSONDecoder().decode(TouchscreenSettings.self, from: Data(json.utf8))
    }

    private func fields(_ screen: TouchscreenSettings) throws -> [String: Any] {
        let data = try JSONEncoder().encode(screen)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testOlderSettingsStayOffAndKeepTheirFileFormat() throws {
        for json in ["{}", #"{"circleLeadEnabled":null,"circleLeadMS":null}"#] {
            let screen = try read(json)
            XCTAssertEqual(screen, TouchscreenSettings())
            let saved = try fields(screen)
            XCTAssertNil(saved["circleLeadEnabled"])
            XCTAssertNil(saved["circleLeadMS"])
        }
    }

    func testChoiceSurvivesSavingWhenCirclesOrLeadAreOff() throws {
        let enabled = try read(#"{"circleLeadEnabled":true}"#)
        XCTAssertEqual(try fields(enabled)["circleLeadEnabled"] as? Bool, true)
        for choice in stride(from: 30, through: 120, by: 5) {
            let disabled = try read(#"{"showsCircles":false,"circleLeadMS":\#(choice)}"#)
            XCTAssertEqual(try fields(disabled)["circleLeadMS"] as? Int, choice)
            let saved = try JSONEncoder().encode(disabled)
            XCTAssertEqual(try JSONDecoder().decode(TouchscreenSettings.self, from: saved), disabled)
        }
    }

    func testCopyAndResetOnlyChangeTheDestination() throws {
        let source = try read(#"{"circleLeadEnabled":true,"circleLeadMS":110}"#)
        var destination = TouchscreenSettings()
        XCTAssertNotEqual(source, destination)
        destination.copyBehaviour(from: source)
        XCTAssertEqual(destination, source)
        destination.resetBehaviour()
        XCTAssertEqual(destination, TouchscreenSettings())
        XCTAssertNotEqual(destination, source)
    }

    func testUnknownChoicesAndWrongTypesAreRejected() {
        XCTAssertThrowsError(try read(#"{"circleLeadMS":"unknown"}"#))
        for value in [25, 104, 106, 125] {
            XCTAssertThrowsError(try read(#"{"circleLeadMS":\#(value)}"#))
        }
        XCTAssertThrowsError(try read(#"{"circleLeadEnabled":42}"#))
    }
}
