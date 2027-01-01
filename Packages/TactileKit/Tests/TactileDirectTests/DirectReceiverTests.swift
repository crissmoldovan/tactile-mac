import CoreGraphics
import XCTest
@testable import TactileDirect

final class DirectReceiverTests: XCTestCase {
    let source = DirectSource(touchscreen: UUID(), display: 17)
    func frame(_ number: UInt64, _ ids: [UInt64]) -> DirectFrame {
        DirectFrame(source: source, number: number, time: 1,
                    points: ids.map { DirectPoint(id: $0, position: CGPoint(x: 0.1, y: 0.2)) })
    }

    func testOneTerminalPerLifetime() throws {
        var receiver = DirectReceiver(source: source)
        XCTAssertEqual(try receiver.receive(frame(1, [1,2]), now: 1).events.map(\.phase), [.down,.down])
        XCTAssertEqual(try receiver.receive(frame(2, [2]), now: 1).events.map(\.phase), [.lift,.move])
        XCTAssertEqual(receiver.cancel(.focus, now: 1).events.map(\.phase), [.cancel(.focus)])
        XCTAssertTrue(receiver.cancel(.stopped, now: 1).events.isEmpty)
        XCTAssertThrowsError(try receiver.receive(frame(3, [3]), now: 1))
    }

    func testFastSwitchDiscardsQueuedMovesUntilTheLastWindowEcho() throws {
        var gate = DirectAvailability()
        var receiver = DirectReceiver(source: source)
        XCTAssertTrue(gate.canDeliver)
        XCTAssertEqual(try receiver.receive(frame(1, [1]), now: 1).events.map(\.phase), [.down])
        XCTAssertTrue(gate.change(to: false))
        XCTAssertFalse(gate.change(to: false))
        XCTAssertEqual(receiver.interrupt(.focus, now: 1).events.map(\.phase), [.cancel(.focus)])
        XCTAssertTrue(receiver.interrupt(.focus, now: 1).events.isEmpty)
        XCTAssertTrue(gate.change(to: true))
        XCTAssertTrue(gate.change(to: false))
        XCTAssertTrue(gate.change(to: true))
        XCTAssertFalse(gate.confirm(true))
        for (index, echo) in [false, true, false, true].enumerated() {
            XCTAssertFalse(gate.canDeliver)
            let stale = try receiver.receive(frame(UInt64(index + 2), [1]), now: 1, deliver: gate.canDeliver)
            XCTAssertTrue(stale.events.isEmpty)
            XCTAssertTrue(gate.confirm(echo))
        }
        XCTAssertTrue(gate.canDeliver)
        XCTAssertFalse(gate.confirm(false))
        XCTAssertThrowsError(try receiver.receive(frame(6, [1]), now: 1))
        XCTAssertEqual(try receiver.receive(frame(6, [2]), now: 1).events.map(\.phase), [.down])
    }

    func testAvailabilityAndGroupCancellationRoundTripOnTheSameWire() throws {
        var wire = Wire()
        let packets = try wire.append(Wire.encode(.availability(false, sent: 1)) +
            Wire.encode(.interrupted(.covered)) + Wire.encode(.availability(true, sent: 2)))
        guard packets.count == 3, case .availability(false, 1) = packets[0],
              case .interrupted(.covered) = packets[1], case .availability(true, 2) = packets[2]
        else { return XCTFail("Missing or reordered delivery boundary") }
    }

    func testRejectsGapStaleDuplicateAndRetiredContacts() throws {
        var receiver = DirectReceiver(source: source)
        _ = try receiver.receive(frame(1, [1,2]), now: 1)
        _ = try receiver.receive(frame(2, []), now: 1)
        for bad in [frame(2, []), frame(4, [3]), frame(3, [1]), frame(3, [3,3])] {
            var copy = receiver
            XCTAssertThrowsError(try copy.receive(bad, now: 1))
        }
        XCTAssertThrowsError(try receiver.receive(frame(3, [3]), now: 1.5))
    }
}
