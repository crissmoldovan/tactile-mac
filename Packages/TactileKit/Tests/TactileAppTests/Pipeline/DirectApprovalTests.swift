import XCTest
import AppKit
import TactileDirect
import TactileScreens
@testable import TactileApp

final class DirectApprovalTests: XCTestCase {
    func testApprovalFollowsRequestingWindowOnAnotherScreen() {
        let panel = CGSize(width: 500, height: 300)
        for screen in [CGRect(x: -2000, y: -300, width: 2000, height: 1200),
                       CGRect(x: 0, y: -1200, width: 2000, height: 1200),
                       CGRect(x: 1800, y: 200, width: 2000, height: 1200)] {
            let frame = CGRect(x: screen.minX, y: 1000 - screen.maxY, width: 2000, height: 1200)
            let window = CGRect(x: screen.minX + 700, y: screen.minY + 100, width: 800, height: 400)
            let app = DirectSurface(window: 12, display: 7, screen: screen, bounds: window,
                                    region: window.insetBy(dx: 20, dy: 20), scale: 2)
            XCTAssertEqual(ApprovalPlacement.origin(for: app, displayID: 7, frame: frame,
                                                     visible: frame, size: panel),
                           CGPoint(x: frame.minX + 850, y: frame.minY + 750))
            XCTAssertNil(ApprovalPlacement.origin(for: app, displayID: 8, frame: frame,
                                                  visible: frame, size: panel))
        }
    }

    func testApprovalStaysClearOfMenuAndDockOrRefusesIfTooSmall() {
        let frame = CGRect(x: 0, y: 0, width: 1200, height: 800)
        let visible = CGRect(x: 60, y: 0, width: 1140, height: 770)
        let small = CGRect(x: 60, y: 30, width: 200, height: 120)
        let app = DirectSurface(window: 11, display: 1, screen: frame, bounds: small, region: small, scale: 1)
        XCTAssertEqual(ApprovalPlacement.origin(for: app, displayID: 1, frame: frame,
                                                 visible: visible, size: CGSize(width: 500, height: 300)),
                       CGPoint(x: 60, y: 470))
        XCTAssertNil(ApprovalPlacement.origin(for: app, displayID: 1, frame: frame,
                                              visible: visible, size: CGSize(width: 500, height: 780)))
    }

    @MainActor func testUnreadableApprovalsRequireExplicitResetAndRecheck() {
        let panel = DeskFixture.ilitekID
        let fixture = MemoryApprovals()
        let requests = DirectRequests(store: fixture)
        fixture.unreadable = true
        XCTAssertFalse(requests.forgetPanel(panel))
        XCTAssertEqual(requests.resetOfferedFor, panel)
        XCTAssertEqual(fixture.writes, 0)
        requests.resetUnreadableApprovals(for: TouchscreenID(rawValue: "other"))
        XCTAssertEqual(fixture.writes, 0)
        // Never erase a readable record that appeared while confirmation was open.
        fixture.unreadable = false
        fixture.value.apply(.remember, to: scope())
        requests.resetUnreadableApprovals(for: panel)
        XCTAssertEqual(fixture.writes, 0)
        XCTAssertEqual(requests.approvals.items, [scope()])
        XCTAssertNil(requests.resetOfferedFor)
        XCTAssertEqual(requests.problemPanel, panel)
        XCTAssertTrue(requests.problem.contains("readable again"))
        XCTAssertFalse(requests.automaticSetupAvailable)
        fixture.unreadable = true
        XCTAssertFalse(requests.forgetPanel(panel))
        fixture.fail = true
        requests.resetUnreadableApprovals(for: panel)
        XCTAssertEqual(requests.resetOfferedFor, panel)
        fixture.fail = false
        requests.resetUnreadableApprovals(for: panel)
        XCTAssertNil(requests.resetOfferedFor)
        XCTAssertTrue(fixture.value.items.isEmpty)
        XCTAssertEqual(requests.problemPanel, panel)
        XCTAssertTrue(requests.problem.contains("were reset"))
        XCTAssertTrue(requests.forgetPanel(panel))
        XCTAssertNil(requests.problemPanel)
        XCTAssertTrue(requests.problem.isEmpty)
        XCTAssertFalse(requests.automaticSetupAvailable)
    }

    func testApprovalNamespaceMatchesStoredGroupAndServiceAcrossUpdates() throws {
        let bundle = "org.example.Tactile"
        let appID = "ABCDE12345." + bundle
        // Freeze the original v1 location independently of the current lookup.
        let existing = ApprovalStore.Namespace(group: "ABCDE12345.org.example.Tactile",
                                               service: "org.example.Tactile.direct-approvals")
        let updated = try XCTUnwrap(ApprovalStore.namespace(identifier: appID, bundle: bundle))
        XCTAssertEqual(existing, updated)
        let anotherTeam = try XCTUnwrap(ApprovalStore.namespace(identifier: "ABCDE99999." + bundle, bundle: bundle))
        XCTAssertNotEqual(existing, anotherTeam)
        XCTAssertNil(ApprovalStore.namespace(identifier: appID, bundle: "org.example.Other"))
    }

    @MainActor func testForgetPanelRevokesEveryReceiverOrKeepsThePanelOnWriteFailure() throws {
        let h = try ModelHarness(settings: DeskFixture.settings)
        defer { h.cleanUp() }
        let id = DeskFixture.ilitekID
        let other = scope(panel: "other")
        let fixture = MemoryApprovals()
        fixture.value.apply(.remember, to: scope(panel: id.rawValue))
        fixture.value.apply(.remember, to: scope("org.example.Other", panel: id.rawValue))
        fixture.value.apply(.remember, to: other)
        let service = DirectRequests(store: fixture)
        h.model.forgetDirectApprovals = { service.forgetPanel($0) }
        h.source.plugIn(DeskFixture.ilitek())
        h.model.start()
        h.model.perform(.forget(id))
        XCTAssertEqual(fixture.writes, 0)
        h.source.unplug(DeskFixture.ilitekHandle)
        fixture.fail = true
        h.model.perform(.forget(id))
        XCTAssertNil(service.resetOfferedFor)
        XCTAssertEqual(service.problemPanel, id)
        XCTAssertTrue(h.model.snapshot.touchscreens.contains { $0.id == id })
        XCTAssertEqual(fixture.value.items.count, 3)
        fixture.fail = false
        h.model.perform(.forget(id))
        XCTAssertFalse(h.model.snapshot.touchscreens.contains { $0.id == id })
        XCTAssertEqual(fixture.value.items, [other])
    }

    func testAbandoningPromptCoolsDownOnlyAfterPresentation() {
        var gate = ApprovalPromptGate()
        for reason in [DirectEnd.focus, .timeout] {
            gate.ended(scope(), reason: reason, presented: false, at: 20)
            XCTAssertTrue(gate.mayAsk(scope(), at: 21))
            gate.ended(scope(), reason: reason, presented: true, at: 20)
            XCTAssertFalse(gate.mayAsk(scope(), at: 21))
            XCTAssertTrue(gate.mayAsk(scope(), at: 80))
            gate = ApprovalPromptGate()
        }
    }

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

    func testApprovalNamesSurviveStorageButNeverGrantAccess() throws {
        var saved = scope()
        let label = try XCTUnwrap(DirectAppLabel(name: "Sliders",
            commonName: "Developer ID Application: Example Studio (ABCDE12345)", team: saved.team))
        saved.label = label
        XCTAssertEqual(saved.displayName, "Sliders by Example Studio")
        var grants = DirectApprovals()
        grants.apply(.remember, to: saved)
        grants = try JSONDecoder().decode(DirectApprovals.self, from: JSONEncoder().encode(grants))
        XCTAssertEqual(grants.items.first?.displayName, saved.displayName)
        let original = try JSONDecoder().decode(DirectApproval.self, from: JSONEncoder().encode(scope()))
        XCTAssertNil(original.label)
        XCTAssertEqual(original.displayName, "Previously approved app")
        XCTAssertEqual(Set([original, saved]).count, 1)
        XCTAssertEqual(grants.decision(for: original, interactive: false), .allow)
        for var other in [scope("org.example.Other"), scope(team: "ABCDE22345"), scope(signature: 2),
                          scope(panel: "other"), scope(display: "other")] {
            other.label = label
            XCTAssertEqual(grants.decision(for: other, interactive: false), .refuse)
        }
        var gate = ApprovalPromptGate()
        gate.denied(saved, at: 1)
        XCTAssertFalse(gate.mayAsk(original, at: 2))
        grants.forget(original)
        XCTAssertTrue(grants.items.isEmpty)
    }

    func testApprovalLabelRequiresAReadableAppAndMatchingPublisher() {
        let leaf = "Developer ID Application: Example Studio (ABCDE12345)"
        for name in ["", "  ", "App\nPublished by someone else", "App\u{202e}"] {
            XCTAssertNil(DirectAppLabel(name: name, commonName: leaf, team: "ABCDE12345"))
        }
        XCTAssertNil(DirectAppLabel(name: "App", commonName: nil, team: "ABCDE12345"))
        XCTAssertNil(DirectAppLabel(name: "App", commonName: leaf, team: "ABCDE22345"))
        XCTAssertNil(DirectAppLabel(name: "App", commonName: "Example Studio", team: "ABCDE12345"))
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

private final class MemoryApprovals: ApprovalStorage {
    var value = DirectApprovals()
    var fail = false
    var unreadable = false
    var writes = 0
    func read() throws -> DirectApprovals {
        if unreadable { throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Fixture")) }
        return value
    }
    func write(_ value: DirectApprovals) throws {
        writes += 1
        if fail { throw ApprovalStore.Failure.unavailable }
        unreadable = false
        self.value = value
    }
}
