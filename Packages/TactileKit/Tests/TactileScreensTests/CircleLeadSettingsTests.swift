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
        for json in ["{}", #"{"circleLeadEnabled":null,"circleLeadAmount":null}"#] {
            let screen = try read(json)
            XCTAssertEqual(screen, TouchscreenSettings())
            let saved = try fields(screen)
            XCTAssertNil(saved["circleLeadEnabled"])
            XCTAssertNil(saved["circleLeadAmount"])
        }
    }

    func testChoiceSurvivesSavingWhenCirclesOrLeadAreOff() throws {
        let enabled = try read(#"{"circleLeadEnabled":true}"#)
        XCTAssertEqual(try fields(enabled)["circleLeadEnabled"] as? Bool, true)
        for choice in ["more", "full"] {
            let disabled = try read(#"{"showsCircles":false,"circleLeadAmount":"\#(choice)"}"#)
            XCTAssertEqual(try fields(disabled)["circleLeadAmount"] as? String, choice)
            let saved = try JSONEncoder().encode(disabled)
            XCTAssertEqual(try JSONDecoder().decode(TouchscreenSettings.self, from: saved), disabled)
        }
    }

    func testCopyAndResetOnlyChangeTheDestination() throws {
        let source = try read(#"{"circleLeadEnabled":true,"circleLeadAmount":"full"}"#)
        var destination = TouchscreenSettings()
        XCTAssertNotEqual(source, destination)
        destination.copyBehaviour(from: source)
        XCTAssertEqual(destination, source)
        destination.resetBehaviour()
        XCTAssertEqual(destination, TouchscreenSettings())
        XCTAssertNotEqual(destination, source)
    }

    func testUnknownChoicesAndWrongTypesAreRejected() {
        XCTAssertThrowsError(try read(#"{"circleLeadAmount":"unknown"}"#))
        XCTAssertThrowsError(try read(#"{"circleLeadEnabled":42}"#))
    }
}
