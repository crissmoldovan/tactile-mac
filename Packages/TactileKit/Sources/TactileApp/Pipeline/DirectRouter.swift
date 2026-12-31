import CoreGraphics
import Foundation
import TactileDirect
import TactileGestures
import TactileScreens

/// Shared across replacement pipelines. Once a group belongs to an app, even
/// losing the connection must never turn a remaining finger into a desktop tap.
@MainActor
final class DirectRouter {
    private struct Registration {
        let id: TouchscreenID
        let source: DirectSource
        let check: ([CGPoint]) -> DirectEnd?
        let send: (DirectFrame) -> Bool
        let end: (DirectEnd) -> Void
    }

    private var registration: Registration?
    private var draining = Set<TouchscreenID>()
    private var ownsGroup = false
    private var last: [CGPoint] = []
    private var lifetimes: [Int: UInt64] = [:]
    private var nextID: UInt64 = 0
    private var number: UInt64 = 0
    private var lastTime: TimeInterval = 0

    var target: TouchscreenID? { registration?.id }
    func suppressesLogging(_ id: TouchscreenID) -> Bool { target == id || draining.contains(id) }

    func register(_ id: TouchscreenID, source: DirectSource,
                  check: @escaping ([CGPoint]) -> DirectEnd?,
                  send: @escaping (DirectFrame) -> Bool,
                  end: @escaping (DirectEnd) -> Void) {
        guard registration == nil, !draining.contains(id) else { end(.busy); return }
        registration = Registration(id: id, source: source, check: check, send: send, end: end)
        nextID = 0
        number = 0
        lastTime = 0
    }

    func revoke(_ reason: DirectEnd) {
        guard let old = registration else { return }
        if ownsGroup { draining.insert(old.id) }
        registration = nil
        ownsGroup = false
        lifetimes.removeAll()
        last.removeAll()
        old.end(reason)
    }

    func revoke(_ id: TouchscreenID, _ reason: DirectEnd) {
        if target == id { revoke(reason) }
    }

    func checkWindow() {
        if let reason = registration?.check(last) { revoke(reason) }
    }

    /// Only call with a real report. The empty report itself is consumed.
    func drain(_ id: TouchscreenID, clear: Bool) -> Bool {
        guard draining.contains(id) else { return false }
        if clear { draining.remove(id) }
        return true
    }

    func consume(_ id: TouchscreenID, display: UInt32, time: TimeInterval, fingers: [Finger],
                 clear: Bool, first: Bool, idle: Bool, rejected: Bool) -> Bool {
        guard let session = registration, session.id == id else { return false }
        if !ownsGroup {
            // Never take over a desktop gesture that is already in progress.
            guard first, !clear, !fingers.isEmpty, idle, !rejected else { return false }
        }
        let points = fingers.map(\.location)
        if session.source.display != display || rejected || !idle || time < lastTime || !time.isFinite {
            let consumed = ownsGroup
            revoke(rejected ? .rejected : .invalid)
            if clear { draining.remove(id) }
            return consumed
        }
        if let problem = session.check(points.isEmpty ? last : points) {
            // A touch outside the active surface can replace a control under
            // the finger (Stop becomes Connect). Claim it before revoking so
            // the whole group drains without a click. A first touch after
            // focus has already moved still belongs to the desktop.
            let leaving = ownsGroup && problem == .outside
            if problem == .geometry || problem == .outside { ownsGroup = true }
            let consumed = ownsGroup
            revoke(leaving ? .leftControls : problem)
            if clear { draining.remove(id) }
            return consumed
        }

        ownsGroup = true
        let present = Set(fingers.map(\.id))
        lifetimes = lifetimes.filter { present.contains($0.key) }
        var samples = [DirectPoint]()
        for finger in fingers {
            if lifetimes[finger.id] == nil {
                nextID += 1
                lifetimes[finger.id] = nextID
            }
            if let lifetime = lifetimes[finger.id] {
                samples.append(DirectPoint(id: lifetime, position: finger.location))
            }
        }
        number += 1
        lastTime = time
        last = points
        let frame = DirectFrame(source: session.source, number: number, time: time, points: samples)
        if !session.send(frame) { revoke(.transport) }
        if clear { ownsGroup = false; draining.remove(id) }
        return true
    }
}
