import CoreGraphics
import Foundation
import TactileDirect

/// One capture per track. Only down can acquire a track, even after its owner lifts.
public struct SliderBank {
    public private(set) var levels: [CGFloat]
    public private(set) var owners: [UInt64: Int] = [:]
    private var source: DirectSource?

    public init(count: Int) {
        levels = Array(repeating: 0.5, count: max(1, count))
    }

    public mutating func reset() {
        owners.removeAll()
        source = nil
    }

    public mutating func apply(_ batch: DirectBatch, local: (DirectPoint) -> CGPoint?) {
        guard source == nil || source == batch.source else { return }
        source = batch.source
        for event in batch.events {
            let id = event.point.id
            switch event.phase {
            case .lift, .cancel:
                owners[id] = nil
                continue
            case .down, .move:
                guard let p = local(event.point), p.x.isFinite, p.y.isFinite else { continue }
                if event.phase == .down {
                    let x = p.x * CGFloat(levels.count)
                    guard x >= 0, x < CGFloat(levels.count), abs(x - floor(x) - 0.5) <= 0.36,
                          (0...1).contains(p.y), !owners.values.contains(Int(x)) else { continue }
                    owners[id] = Int(x)
                }
                if let index = owners[id] { levels[index] = min(1, max(0, 1 - p.y)) }
            }
        }
    }
}
