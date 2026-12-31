import XCTest
import AppKit
import TactileDirect
import TactileScreens
@testable import TactileApp

final class DirectApprovalTests: XCTestCase {
    @MainActor func testSetupUsesTheSameExclusivePipelineAsManualSelection() throws {
        let h = try ModelHarness(settings: DeskFixture.settings)
        defer { h.cleanUp() }
        h.source.plugIn(DeskFixture.ilitek())
        h.model.start()
        let pipeline = try XCTUnwrap(h.model.directPipeline(for: DeskFixture.ilitekID))
        XCTAssertTrue(h.model.directPipeline(on: pipeline.driving.displayID) === pipeline)
        XCTAssertNil(h.model.directPipeline(on: 0))
        h.model.shutDown()
        XCTAssertNil(h.model.directPipeline(on: pipeline.driving.displayID))
    }

    @MainActor func testDetachedControlsCannotPromptOrResume() {
        _ = NSApplication.shared
        let client = DirectClient(onBatch: { _ in XCTFail("No input expected") },
                                  onStatus: { _ in XCTFail("Should fail before connecting") })
        let view = NSView()
        XCTAssertThrowsError(try client.requestAccess(in: view)) {
            XCTAssertEqual($0 as? DirectEnd, .focus)
        }
        XCTAssertThrowsError(try client.resumeIfAllowed(in: view)) {
            XCTAssertEqual($0 as? DirectEnd, .focus)
        }
    }

    private func scope(_ identifier: String = "org.example.Sliders", team: String = "ABCDE12345",
                       signature: UInt8 = 1, panel: String = "a", display: String = "HDMI") -> DirectApproval {
        DirectApproval(identifier: identifier, team: team, signature: Data(repeating: signature, count: 20),
                       panel: TouchscreenID(rawValue: panel), display: display)
    }

    func testAllowOnceNeverResumesAndRememberIsScoped() throws {
        var grants = DirectApprovals()
        let key = scope()
        XCTAssertEqual(grants.decision(for: key, interactive: false), .refuse)
        XCTAssertEqual(grants.decision(for: key, interactive: true), .ask)
        grants.apply(.once, to: key)
        XCTAssertEqual(grants.decision(for: key, interactive: false), .refuse)
        grants.apply(.remember, to: key)
        grants = try JSONDecoder().decode(DirectApprovals.self, from: JSONEncoder().encode(grants))
        XCTAssertEqual(grants.decision(for: key, interactive: false), .allow)
        for different in [scope("org.example.Other"), scope(team: "ABCDE22345"), scope(signature: 2),
                          scope(panel: "b"), scope(display: "other")] {
            XCTAssertEqual(grants.decision(for: different, interactive: false), .refuse)
        }
        grants.forget(key)
        XCTAssertEqual(grants.decision(for: key, interactive: false), .refuse)
    }

    func testReplacingSignatureDropsOldApprovalAndDenialGrantsNothing() {
        var grants = DirectApprovals()
        let key = scope()
        grants.apply(.deny, to: key)
        XCTAssertTrue(grants.items.isEmpty)
        grants.apply(.remember, to: key)
        grants.apply(.remember, to: scope(signature: 2))
        XCTAssertEqual(grants.items, [scope(signature: 2)])
        XCTAssertEqual(grants.decision(for: key, interactive: false), .refuse)
    }

    func testPromptArmsAfterPresentationAndDecliningCoolsDownOnlyThatApp() {
        var gate = ApprovalPromptGate()
        XCTAssertFalse(gate.canApprove(at: 100))
        gate.shown(at: 100)
        XCTAssertFalse(gate.canApprove(at: 100.69))
        XCTAssertTrue(gate.canApprove(at: 100.71))
        gate.denied(scope(), at: 101)
        XCTAssertFalse(gate.mayAsk(scope(panel: "another"), at: 102))
        XCTAssertFalse(gate.mayAsk(scope(signature: 8), at: 160.99))
        XCTAssertTrue(gate.mayAsk(scope("org.example.Other"), at: 102))
        XCTAssertTrue(gate.mayAsk(scope(team: "ABCDE22345"), at: 102))
        XCTAssertTrue(gate.mayAsk(scope(), at: 161))
        gate.shown(at: 162)
        XCTAssertFalse(gate.canApprove(at: 162))
    }

    func testForgettingDisconnectedPanelDoesNotRemoveAnotherPanel() {
        var grants = DirectApprovals()
        grants.apply(.remember, to: scope())
        grants.apply(.remember, to: scope(panel: "b"))
        grants.forget(scope())
        XCTAssertEqual(grants.items, [scope(panel: "b")])
    }
}
