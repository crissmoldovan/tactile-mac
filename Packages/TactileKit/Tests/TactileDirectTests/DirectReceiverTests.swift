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
