import CoreGraphics
import Foundation

nonisolated struct Pointer: Sendable, Codable, Equatable {
    enum Kind: String, Codable, Sendable { case move, down, up, drag, exit }
    enum Shape: String, Codable, Sendable { case arrow, hand, text, grab, horizontal, vertical, cross }

    var time: Tick
    var point: CGPoint
    var kind: Kind = .move
    var shape: Shape = .arrow
    var button = 0
}

nonisolated struct KeyPress: Sendable, Codable, Equatable {
    let time: Tick
    let keys: String
}

nonisolated struct WindowFrame: Sendable, Codable {
    let time: Tick
    let content: CGRect
}

nonisolated struct Events: Sendable, Codable {
    var pointers: [Pointer] = []
    var keys: [KeyPress] = []
    var flags: [Tick] = []
    var windows: [WindowFrame]?

    var hasCursor: Bool {
        pointers.contains { $0.kind == .move || $0.kind == .drag || $0.kind == .exit }
    }

    func validEvents(until end: Tick) throws -> Events {
        var result = self
        result.pointers.removeAll { $0.time >= end }
        result.flags.removeAll { $0 >= end }
        result.keys.removeAll { $0.time >= end }
        result.windows?.removeAll { $0.time >= end }
        guard result.pointers.allSatisfy({ $0.time >= 0 && (0...1).contains($0.point.x) && (0...1).contains($0.point.y) }),
              result.flags.allSatisfy({ $0 >= 0 }), result.keys.allSatisfy({ $0.time >= 0 }),
              (result.windows ?? []).allSatisfy({ $0.time >= 0 && $0.content.isNormalized }),
              zip(result.pointers, result.pointers.dropFirst()).allSatisfy({ $0.time <= $1.time }),
              zip(result.keys, result.keys.dropFirst()).allSatisfy({ $0.time <= $1.time }) else {
            throw Issue("The project contains an invalid pointer position or event time.")
        }
        return result
    }

    func window(at time: Tick) -> CGRect {
        guard let windows else { return .unit }
        let i = windows.firstIndexAfter { $0.time > time }
        return i > 0 ? windows[i - 1].content : .unit
    }

    func zooms(duration: Tick, keeping manual: [Effect] = []) -> [Effect] {
        let occupied = manual.filter { $0.kind.isZoom }.sorted { $0.start < $1.start }
        var blocks: [Effect] = []
        var last: Pointer?

        for click in pointers where click.kind == .down && click.time < duration {
            let next = occupied.firstIndexAfter { $0.end > click.time }
            let left = next == 0 ? 0 : occupied[next - 1].end
            let right = next == occupied.count ? duration : occupied[next].start
            guard click.time < right else { continue }
            if let last, click.time - last.time < .seconds(0.35), last.point.distance(to: click.point) < 0.006 {
                continue
            }
            last = click
            let start = max(left, click.time - .seconds(0.3))
            let end = min(right, click.time + .seconds(2.7))

            if let previous = blocks.last, start <= previous.end {
                blocks[blocks.count - 1].end = end
            } else {
                blocks.append(Effect(kind: .zoom, start: start, end: end, automatic: true, point: click.point))
            }
        }
        return blocks
    }

    func pointer(at time: Tick, clip: Clip, motion: Look.Motion) -> Pointer? {
        let i = pointers.firstIndexAfter { $0.time > time } - 1
        guard i >= 0 else { return nil }
        var pointer = pointers[i]
        guard pointer.kind != .exit else { return nil }
        guard pointer.time >= clip.start || clip.start - pointer.time < .seconds(0.1) else { return pointer }

        let window: Tick = switch clip.rawCursor ? .none : motion {
        case .none: 0
        case .rapid: .seconds(0.04)
        case .medium: .seconds(0.075)
        case .smooth: .seconds(0.12)
        }
        guard window > 0, pointer.kind == .move else { return pointer }

        var point = CGPoint.zero
        var weight = 0.0
        var left = i
        while left > 0 && pointers[left - 1].kind == .move && pointers[left - 1].time >= max(clip.start, time - window) {
            left -= 1
        }
        for sample in pointers[left...] {
            guard sample.time <= time + window, sample.time < clip.end, sample.kind != .exit else { break }
            if sample.kind != .move && sample.time - time < .seconds(0.024) {
                pointer.point = sample.point
                return pointer
            }
            let fraction = 1 - min(1, Double(abs(sample.time - time)) / Double(window))
            let value = fraction * fraction
            point.x += sample.point.x * value
            point.y += sample.point.y * value
            weight += value
            if sample.kind != .move { break }
        }
        if weight > 0 {
            pointer.point = CGPoint(x: point.x / weight, y: point.y / weight)
        }
        return pointer
    }

    func lastClick(at time: Tick, clip: Clip) -> Pointer? {
        let i = pointers.firstIndexAfter { $0.time > time }
        for pointer in pointers[..<i].reversed() {
            if pointer.time < max(clip.start, time - .seconds(0.45)) { break }
            if pointer.kind == .down { return pointer }
        }
        return nil
    }
}

nonisolated struct FocusPath: Sendable {
    private let points: [Pointer]

    init(block: Effect, clicks: [Pointer], timeline: Timeline) {
        let low = clicks.firstIndexAfter { $0.time >= block.start }
        let high = clicks.firstIndexAfter { $0.time >= block.end }
        points = clicks[low..<high].filter { timeline.output(at: $0.time) != nil }
    }

    func target(at time: Tick, in span: Span, crop: CGRect, level: Double) -> CGPoint? {
        let first = points.firstIndexAfter { $0.time >= span.clip.start }
        let end = points.firstIndexAfter { $0.time >= span.clip.end }
        guard first < end else { return nil }

        var target = points[first].point
        for next in points[(first + 1)..<end] {
            let lead = Tick.seconds(0.32)
            guard next.time - lead < time else { break }
            guard abs(target.x - next.point.x) > crop.width * 0.36 / level ||
                    abs(target.y - next.point.y) > crop.height * 0.36 / level else { continue }
            let amount = Motion.progress(Double(time - next.time + lead) / Double(lead))
            target = target.toward(next.point, by: amount)
        }
        return target
    }
}

nonisolated enum Motion {
    private static let curve: [Double] = {
        var values = [0.0]
        var x = 0.0
        var velocity = 0.0
        while x < 1 {
            let acceleration = (125 * (1 - x) - 12 * velocity) / 1.5
            velocity += acceleration / 120
            x += velocity / 120
            values.append(min(1, x))
        }
        return values
    }()

    static func progress(_ fraction: Double) -> Double {
        let value = min(1, max(0, fraction)) * Double(curve.count - 1)
        let i = Int(value)
        let j = min(i + 1, curve.count - 1)
        return curve[i] + (curve[j] - curve[i]) * (value - Double(i))
    }
}

nonisolated extension CGPoint {
    func distance(to point: CGPoint) -> Double { hypot(x - point.x, y - point.y) }
    func toward(_ point: CGPoint, by amount: Double) -> CGPoint {
        CGPoint(x: x + amount * (point.x - x), y: y + amount * (point.y - y))
    }
}
