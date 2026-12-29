import Foundation

/// The timestamp belongs to the input report, independent of delivery delay.
public struct CircleMotion: Sendable {
    public let time: TimeInterval
    public let milliseconds: Int

    public init(time: TimeInterval, milliseconds: Int) {
        self.time = time
        self.milliseconds = milliseconds
    }
}

/// Per-contact motion, in display points and HID seconds. Only the returned
/// position is projected. Neither the fit nor gesture actions consume that result.
struct CirclePrediction {
    private struct Sample {
        let point: CGPoint
        let time: TimeInterval
    }

    private struct Track {
        var samples: [Sample] = []
        var shift = CGVector.zero
        var still = 0

        /// Slope of a least-squares line through the recent points. Centre times
        /// about the latest sample so an uptime of many days doesn't matter.
        func velocity() -> CGVector {
            guard let last = samples.last else { return .zero }
            let mean = samples.reduce(0.0) { $0 + ($1.time - last.time) } / Double(samples.count)
            var xx = 0.0, x = 0.0, y = 0.0
            for sample in samples {
                let t = (sample.time - last.time) - mean
                xx += t * t
                x += t * (sample.point.x - last.point.x)
                y += t * (sample.point.y - last.point.y)
            }
            return xx > 0 ? CGVector(dx: x / xx, dy: y / xx) : .zero
        }

        mutating func reset(to sample: Sample) {
            samples = [sample]
            shift = .zero
            still = 0
        }

        mutating func update(_ now: Sample, leadMS: Int) {
            guard let last = samples.last, (0.001...0.035).contains(now.time - last.time) else {
                reset(to: now)
                return
            }
            let dx = now.point.x - last.point.x
            let dy = now.point.y - last.point.y
            let step = hypot(dx, dy)
            let previous = hypot(shift.dx, shift.dy)
            // Do not carry a projection across a turn, a settled stop or a new stroke.
            if step < 1 {
                guard previous > 0, still < 2 else { reset(to: now); return }
                let fraction = CGFloat(2 - still) / CGFloat(3 - still)
                shift = CGVector(dx: shift.dx * fraction, dy: shift.dy * fraction)
                still += 1
                samples.append(now)
                return
            }
            if still >= 2 || (previous > 0 && step >= 2
                && dx * shift.dx + dy * shift.dy < 0.5 * step * previous) {
                reset(to: now)
                return
            }
            still = 0
            samples.append(now)
            samples.removeAll { now.time - $0.time > 0.095 }
            guard samples.count >= 3 else { shift = .zero; return }
            let velocity = velocity()
            let speed = hypot(velocity.dx, velocity.dy)
            guard speed > 240 else { shift = .zero; return }
            let horizon = CGFloat(leadMS) / 1000
            let cap = min(180, 96 + CGFloat(max(0, leadMS - 50)) * 1.2)
            let near = samples[max(0, samples.count - 4)]
            let recent = hypot(now.point.x - near.point.x, now.point.y - near.point.y) / (now.time - near.time)
            let ratio = recent / speed
            // A three-interval average detects braking without letting one short
            // step cut the entire projection. Taper away the lead at fine speeds.
            let braking = min(1, max(0, (ratio - 0.35) / 0.5))
            let slow = min(1, (speed - 240) / 180)
            var distance = min(cap, speed * horizon) * braking * slow
            // Ramp in over four reports, including at the shortest setting.
            distance *= min(1, CGFloat(samples.count - 2) / 4)
            let desired = CGVector(dx: velocity.dx * distance / speed, dy: velocity.dy * distance / speed)
            let change = CGVector(dx: desired.dx - shift.dx, dy: desired.dy - shift.dy)
            let magnitude = hypot(change.dx, change.dy)
            // Bound vector changes on a steady stroke, including sideways noise.
            // A confirmed slowdown must still be able to unwind a large projection.
            let acquiring = samples.count <= 6
            let limit = ratio < 0.78 ? max(8, previous * 0.55) : 8
            let gain = acquiring ? 1 : min(0.55, limit / max(0.001, magnitude))
            shift.dx += change.dx * gain
            shift.dy += change.dy * gain
        }
    }

    private var tracks: [Int: Track] = [:]

    mutating func remove(_ id: Int) -> CGPoint? {
        tracks.removeValue(forKey: id)?.samples.last?.point
    }

    mutating func position(_ point: CGPoint, for id: Int, at time: TimeInterval,
                           leadMS: Int, size: CGSize) -> CGPoint {
        var track = tracks[id] ?? Track()
        track.update(Sample(point: point, time: time), leadMS: leadMS)
        tracks[id] = track
        return CGPoint(x: min(size.width, max(0, point.x + track.shift.dx)),
                       y: min(size.height, max(0, point.y + track.shift.dy)))
    }
}
