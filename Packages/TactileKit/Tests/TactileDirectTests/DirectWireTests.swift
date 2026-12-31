import CoreGraphics
import XCTest
@testable import TactileDirect

final class DirectWireTests: XCTestCase {
    func testUnknownEndReasonTerminatesWithoutLosingPrecedingPacket() throws {
        let envelope = Data(#"{"version":1,"message":{"end":{"_0":"futureReason"}}}"#.utf8)
        var wire = Wire()
        var data = try Wire.encode(.heartbeat(7))
        data.append(contentsOf: [0, 0, 0, UInt8(envelope.count)])
        data.append(envelope)
        let messages = try wire.append(data)
        guard messages.count == 2, case .heartbeat(7) = messages[0],
              case .end(.invalid) = messages[1] else { return XCTFail("Unknown end reason") }
        XCTAssertThrowsError(try JSONDecoder().decode(DirectEnd.self, from: Data("7".utf8)))
    }

    func testApprovalStallAllowanceEndsBeforeContacts() {
        var beat = DirectHeartbeat(setup: true, now: 1)
        XCTAssertTrue(beat.receive(1.1, at: 1.85))
        XCTAssertFalse(beat.receive(2.1, at: 2))
        XCTAssertFalse(beat.current(at: 3.9))
        beat.registering()
        XCTAssertTrue(beat.current(at: 2))
        XCTAssertFalse(beat.receive(1.5, at: 2))
        XCTAssertFalse(beat.current(at: 2.16))
        XCTAssertFalse(DirectHeartbeat(setup: false, now: 1).current(at: 1.31))
    }

    func testLocalTestProcessCannotImpersonateTheService() throws {
        var sockets: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0 else { return XCTFail("socketpair") }
        defer {
            close(sockets[0])
            close(sockets[1])
        }
        let expected = try AppIdentity.tactile()
        XCTAssertThrowsError(try expected.authenticate(sockets[0]))
    }

    func testSplitAndJoinedMessages() throws {
        let first = try Wire.encode(.heartbeat(2))
        let second = try Wire.encode(.end(.focus))
        for cut in 0..<first.count {
            var parser = Wire()
            XCTAssertTrue(try parser.append(first.prefix(cut)).isEmpty)
            let messages = try parser.append(first.dropFirst(cut) + second)
            guard messages.count == 2, case .heartbeat(2) = messages[0],
                  case .end(.focus) = messages[1] else { return XCTFail("Framing lost") }
        }
    }

    func testMalformedSizeVersionAndContents() throws {
        let payload = try JSONEncoder().encode(Wire.Envelope(version: 2, message: .heartbeat(0)))
        for bytes in [Data([0,0,0,0]), Data([0,1,0,1]), Data([0,0,0,1,0]),
                      Data([0,0,0,UInt8(payload.count)]) + payload] {
            var parser = Wire()
            XCTAssertThrowsError(try parser.append(bytes))
        }
    }

    func testSessionAndLocationChecks() throws {
        let a = DirectSource(touchscreen: UUID(), display: 1)
        let b = DirectSource(touchscreen: a.touchscreen, display: 1)
        var r = DirectReceiver(source: a)
        for (source, x) in [(a, -0.5), (a, 1.1), (a, Double.nan), (b, 0.1)] {
            let frame = DirectFrame(source: source, number: 1, time: 1,
                                    points: [DirectPoint(id: 1, position: CGPoint(x: x, y: 0))])
            XCTAssertThrowsError(try r.receive(frame, now: 1))
        }
    }
}
