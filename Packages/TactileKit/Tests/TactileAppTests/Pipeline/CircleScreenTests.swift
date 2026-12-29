@testable import TactileApp
import XCTest

/// Exercise the live overlay's display lookup without creating a window or an event sender.
@MainActor
final class CircleScreenTests: XCTestCase {
    func testFirstCheckWithoutAPreparedDisplayAndSubsequentDrag() {
        var screens: [UInt32: String] = [:]
        var reads = 0
        for _ in 0..<3 {
            let screen = LivePipelineOutputs.circleScreen(7, in: &screens) {
                reads += 1
                return [7: "target", 8: "other"]
            }
            XCTAssertEqual(screen, "target")
        }
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(screens[8], "other")
    }

    func testMissingTargetNeverUsesAnotherScreenAndCanAppearOnTheNextReport() {
        var screens: [UInt32: String] = [8: "other"]
        XCTAssertNil(LivePipelineOutputs.circleScreen(7, in: &screens) { [8: "other"] })
        let screen = LivePipelineOutputs.circleScreen(7, in: &screens) { [7: "returned"] }
        XCTAssertEqual(screen, "returned")
        XCTAssertNil(screens[8])
    }

    func testPreparedDisplayDoesNotReadScreensAgain() {
        var screens: [UInt32: String] = [7: "prepared"]
        let screen = LivePipelineOutputs.circleScreen(7, in: &screens) {
            XCTFail("Enumerated screens during an ordinary drag")
            return [:]
        }
        XCTAssertEqual(screen, "prepared")
    }
}
