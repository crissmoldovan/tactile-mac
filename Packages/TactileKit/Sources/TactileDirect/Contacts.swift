import CoreGraphics
import Foundation

/// A measured point in the paired display, in top-left unit coordinates.
public struct DirectPoint: Equatable, Codable, Sendable {
    public let id: UInt64
    public let position: CGPoint

    package init(id: UInt64, position: CGPoint) {
        self.id = id
        self.position = position
    }
}

public enum DirectEnd: String, Codable, Sendable, Error {
    case stopped, focus, covered, geometry, device, rejected, timeout, transport, invalid, busy
    case firstTouch, outside, leftControls
    /// Ends a waiting stream only. The client must authenticate again.
    case panelReady

    public init(from decoder: Decoder) throws {
        // A newer peer can give a more specific reason for ending a session.
        // Unknown strings still end it. Malformed payloads remain errors.
        let value = try decoder.singleValueContainer().decode(String.self)
        self = DirectEnd(rawValue: value) ?? .invalid
    }
}

public enum DirectPhase: Equatable, Sendable {
    case down, move, lift, cancel(DirectEnd)
}

public struct DirectEvent: Equatable, Sendable {
    public let point: DirectPoint
    public let phase: DirectPhase
}

/// One connection is one immutable mapping. Neither identifier contains hardware details.
public struct DirectSource: Codable, Equatable, Sendable {
    public let session: UUID
    public let touchscreen: UUID
    public let display: UInt32

    package init(session: UUID = UUID(), touchscreen: UUID, display: UInt32) {
        self.session = session
        self.touchscreen = touchscreen
        self.display = display
    }
}

/// One atomic change. Times are seconds on systemUptime's clock.
public struct DirectBatch: Sendable {
    public let source: DirectSource
    public let time: TimeInterval
    public let events: [DirectEvent]
}

package struct DirectFrame: Codable, Equatable, Sendable {
    package let source: DirectSource
    package let number: UInt64
    package let time: TimeInterval
    package let points: [DirectPoint]

    package init(source: DirectSource, number: UInt64, time: TimeInterval, points: [DirectPoint]) {
        self.source = source
        self.number = number
        self.time = time
        self.points = points
    }
}

/// New IDs increase within a session. A high-water mark detects reuse without
/// accumulating an unbounded history of retired contacts.
package struct DirectReceiver {
    package let source: DirectSource
    private var active: [DirectPoint] = []
    private var highWater: UInt64 = 0
    private var lastTime: TimeInterval = 0
    private var sequence: UInt64 = 0
    private var ended = false

    package init(source: DirectSource) { self.source = source }

    package mutating func receive(_ frame: DirectFrame, now: TimeInterval, deliver: Bool = true) throws -> DirectBatch {
        guard !ended, frame.source == source, sequence < .max, frame.number == sequence + 1,
              frame.time.isFinite, frame.time >= lastTime, frame.time <= now else { throw DirectEnd.invalid }
        guard now - frame.time <= 0.1 else { throw DirectEnd.timeout }
        let ids = Set(frame.points.map(\.id))
        guard ids.count == frame.points.count else { throw DirectEnd.invalid }
        // Between a local resignation and the service acknowledgment we
        // can still read several moves for the just-cancelled lifetime.
        // Consume their sequence numbers without recreating any capture.
        if !deliver {
            guard active.isEmpty else { throw DirectEnd.invalid }
            highWater = max(highWater, ids.max() ?? 0)
            lastTime = frame.time
            sequence = frame.number
            return DirectBatch(source: source, time: frame.time, events: [])
        }
        let previous = Set(active.map(\.id))
        var changes = active.filter { !ids.contains($0.id) }.map { DirectEvent(point: $0, phase: .lift) }
        var maximum = highWater
        for point in frame.points {
            let isNew = !previous.contains(point.id)
            guard !isNew || point.id > highWater,
                  (0...1).contains(point.position.x), (0...1).contains(point.position.y) else {
                throw DirectEnd.invalid
            }
            maximum = max(maximum, point.id)
            changes.append(DirectEvent(point: point, phase: isNew ? .down : .move))
        }
        active = frame.points
        sequence = frame.number
        lastTime = frame.time
        highWater = maximum
        return DirectBatch(source: source, time: frame.time, events: changes)
    }

    package mutating func cancel(_ reason: DirectEnd, now: TimeInterval) -> DirectBatch {
        ended = true
        return interrupt(reason, now: now)
    }

    /// Keep sequence and identity high-water marks across foreground turns.
    package mutating func interrupt(_ reason: DirectEnd, now: TimeInterval) -> DirectBatch {
        defer { active.removeAll() }
        return DirectBatch(source: source, time: now,
                           events: active.map { DirectEvent(point: $0, phase: .cancel(reason)) })
    }
}


/// Acknowledgments share the frame stream. Up to the last echo, old frames
/// may still be in flight. They must advance the sequence but never reach UI.
struct DirectAvailability {
    private(set) var available = true
    private var confirmed = true
    private var outstanding = 0

    var canDeliver: Bool { available && outstanding == 0 }

    mutating func change(to value: Bool) -> Bool {
        guard available != value else { return false }
        available = value
        outstanding += 1
        return true
    }

    mutating func confirm(_ value: Bool) -> Bool {
        guard outstanding > 0, value != confirmed else { return false }
        confirmed = value
        outstanding -= 1
        return true
    }
}
