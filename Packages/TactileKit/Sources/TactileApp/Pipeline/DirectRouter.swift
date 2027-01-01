import CoreGraphics
import Foundation
import TactileDirect
import TactileGestures
import TactileScreens
import os

/// A window registration can outlive many foreground turns. A contact group
/// has exactly one route, chosen on its first accepted report, until lift.
@MainActor
final class DirectRouter {
    private final class Registration {
        let id: TouchscreenID
        let source: DirectSource
        let check: ([CGPoint]) -> DirectEnd?
        let send: (DirectFrame) -> Bool
        let end: (DirectEnd) -> Void
        let interrupt: ((DirectEnd) -> Bool)?
        var enabled = true
        var last: [CGPoint] = []
        var lifetimes: [Int: UInt64] = [:]
        var nextID: UInt64 = 0
        var number: UInt64 = 0
        var lastTime: TimeInterval = 0

        init(_ id: TouchscreenID, source: DirectSource,
             check: @escaping ([CGPoint]) -> DirectEnd?, send: @escaping (DirectFrame) -> Bool,
             end: @escaping (DirectEnd) -> Void, interrupt: ((DirectEnd) -> Bool)?) {
            self.id = id
            self.source = source
            self.check = check
            self.send = send
            self.end = end
            self.interrupt = interrupt
        }
    }

    private var windows: [UUID: Registration] = [:]
    private var owners: [TouchscreenID: Registration] = [:]
    private var draining = Set<TouchscreenID>()

    var target: TouchscreenID? { windows.values.first?.id }
    func handles(_ id: TouchscreenID) -> Bool { windows.values.contains { $0.id == id } }
    func suppressesLogging(_ id: TouchscreenID) -> Bool { handles(id) || draining.contains(id) }

    func register(_ id: TouchscreenID, source: DirectSource,
                  check: @escaping ([CGPoint]) -> DirectEnd?,
                  send: @escaping (DirectFrame) -> Bool,
                  end: @escaping (DirectEnd) -> Void,
                  interrupt: ((DirectEnd) -> Bool)? = nil) {
        guard windows[source.session] == nil, !draining.contains(id),
              !windows.values.contains(where: { $0.id == id && (interrupt == nil || $0.interrupt == nil) })
        else { end(.busy); return }
        windows[source.session] = Registration(id, source: source, check: check, send: send,
                                               end: end, interrupt: interrupt)
    }

    func revoke(_ reason: DirectEnd) {
        for key in Array(windows.keys) { unregister(key, reason) }
    }

    func revoke(_ id: TouchscreenID, _ reason: DirectEnd) {
        for window in Array(windows.values) where window.id == id {
            unregister(window.source.session, reason)
        }
    }

    func unregister(_ key: UUID, _ reason: DirectEnd) {
        guard let session = windows.removeValue(forKey: key) else { return }
        if owners[session.id] === session {
            owners.removeValue(forKey: session.id)
            draining.insert(session.id)
        }
        session.end(reason)
    }

    /// The client may veto delivery. Its positive signal never replaces
    /// the independent foreground, mapping, permission and window checks.
    func setAvailable(_ key: UUID, _ available: Bool) {
        guard let session = windows[key] else { return }
        session.enabled = available
        if !available { interrupt(session, .focus) }
    }

    private func interrupt(_ session: Registration, _ reason: DirectEnd) {
        guard let notify = session.interrupt else {
            unregister(session.source.session, reason)
            return
        }
        guard owners[session.id] === session else { return }
        owners.removeValue(forKey: session.id)
        draining.insert(session.id)
        session.lifetimes.removeAll()
        session.last.removeAll()
        if !notify(reason) { unregister(session.source.session, .transport) }
    }

    func lostLift(on id: TouchscreenID) {
        guard let owner = owners[id] else { return }
        unregister(owner.source.session, .timeout)
    }

    func checkWindow(on panel: TouchscreenID? = nil, registration: UUID? = nil) {
        for session in Array(windows.values) where session.interrupt == nil || owners[session.id] === session {
            if let panel, panel != session.id { continue }
            if let registration, registration != session.source.session { continue }
            if let reason = session.check(session.last) {
                if reason == .focus || reason == .covered { interrupt(session, reason) }
                else { unregister(session.source.session, reason) }
            }
        }
    }

    /// Only call with a real report. The empty report itself is consumed.
    func drain(_ id: TouchscreenID, clear: Bool) -> Bool {
        guard draining.contains(id) else { return false }
        if clear { draining.remove(id) }
        return true
    }

    func consume(_ id: TouchscreenID, display: UInt32, time: TimeInterval, fingers: [Finger],
                 clear: Bool, first: Bool, idle: Bool, rejected: Bool,
                 beforeCapture: () -> Void) -> Bool {
        if drain(id, clear: clear) { return true }
        let points = fingers.map(\.location)
        let session: Registration
        if let owner = owners[id] {
            session = owner
            if let reason = owner.check(points.isEmpty ? owner.last : points) {
                switch reason {
                case .outside: interrupt(owner, .leftControls)
                case .focus, .covered: interrupt(owner, reason)
                default: unregister(owner.source.session, reason)
                }
                if clear { draining.remove(id) }
                return true
            }
        } else {
            guard first, !clear, !fingers.isEmpty, idle, !rejected else { return false }
            var winner: Registration?
            for candidate in Array(windows.values) where candidate.id == id && candidate.enabled {
                if let reason = candidate.check(points) {
                    if candidate.interrupt != nil && (reason == .focus || reason == .covered || reason == .outside) {
                        // No button changes on these paths. Ordinary clicks
                        // (including Stop) and gestures stay with macOS.
                        continue
                    }
                    if reason == .geometry || reason == .outside { owners[id] = candidate }
                    unregister(candidate.source.session, reason)
                    if draining.contains(id) { return true }
                    continue
                }
                // Refuse ambiguous ownership, even if the foreground changes
                // between checks of two windows.
                guard winner == nil else {
                    directLog.notice("Multiple eligible windows. Ignoring this group until lift.")
                    draining.insert(id)
                    return true
                }
                winner = candidate
            }
            guard let winner else { return false }
            beforeCapture()
            session = winner
            owners[id] = session
        }
        guard session.source.display == display, !rejected, idle,
              time >= session.lastTime, time.isFinite else {
            unregister(session.source.session, rejected ? .rejected : .invalid)
            if clear { draining.remove(id) }
            return true
        }
        let present = Set(fingers.map(\.id))
        session.lifetimes = session.lifetimes.filter { present.contains($0.key) }
        let samples = fingers.compactMap { finger -> DirectPoint? in
            if session.lifetimes[finger.id] == nil {
                session.nextID += 1
                session.lifetimes[finger.id] = session.nextID
            }
            return session.lifetimes[finger.id].map { DirectPoint(id: $0, position: finger.location) }
        }
        session.number += 1
        session.lastTime = time
        session.last = points
        let frame = DirectFrame(source: session.source, number: session.number, time: time, points: samples)
        if !session.send(frame) { unregister(session.source.session, .transport) }
        if clear { owners.removeValue(forKey: id); draining.remove(id) }
        return true
    }
}
