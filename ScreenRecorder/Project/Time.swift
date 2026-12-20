import CoreMedia
import Foundation

typealias Tick = Int64

nonisolated extension Tick {
    static let second: Tick = 1_008_000_000
    static let frame = second / 60

    init(time: CMTime) {
        self = time.convertScale(CMTimeScale(Self.second), method: .roundHalfAwayFromZero).value
    }

    static func seconds(_ value: Double) -> Tick {
        Tick((value * Double(second)).rounded())
    }

    var time: CMTime { CMTime(value: self, timescale: CMTimeScale(Self.second)) }
    var seconds: Double { Double(self) / Double(Self.second) }

    var label: String {
        let units = (Swift.max(0, self) + Self.second / 200) / (Self.second / 100)
        return String(format: "%02lld:%02lld.%02lld", units / 6000, units / 100 % 60, units % 100)
    }

    var clock: String {
        let seconds = Swift.max(0, self / Self.second)
        return String(format: "%02lld:%02lld", seconds / 60, seconds % 60)
    }

    func lastFrame(at fps: Int = 60) -> Tick {
        let step = Self.second / Tick(fps)
        return Swift.max(0, (self - 1) / step * step)
    }
}

nonisolated enum Speed: Int, Codable, CaseIterable, Sendable {
    case half = 50, threeQuarters = 75, normal = 100
    case oneTwo = 120, oneFour = 140, oneSix = 160, oneEight = 180
    case twice = 200, triple = 300, four = 400, eight = 800, sixteen = 1600, twentyFour = 2400

    var value: Double { Double(rawValue) / 100 }
    var name: String { value.formatted(.number.precision(.fractionLength(0...2))) + "×" }

    func source(_ output: Tick) -> Tick { output * Tick(rawValue) / 100 }
    func output(_ source: Tick) -> Tick { source * 100 / Tick(rawValue) }
}

nonisolated struct Clip: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var start: Tick
    var end: Tick
    var speed = Speed.normal
    var microphone = 1.0
    var system = 1.0
    var hideCursor = false
    var rawCursor = false

    var duration: Tick { speed.output(end - start) }
}

nonisolated struct Span: Identifiable, Sendable {
    let clip: Clip
    let start: Tick
    var id: UUID { clip.id }
    var end: Tick { start + clip.duration }

    func source(at output: Tick) -> Tick {
        min(clip.end - 1, clip.start + clip.speed.source(max(0, output - start)))
    }

    func output(at source: Tick) -> Tick {
        start + clip.speed.output(source - clip.start)
    }

    func visible(_ range: Range<Tick>) -> Range<Tick>? {
        let low = max(range.lowerBound, clip.start)
        let high = min(range.upperBound, clip.end)
        guard high > low else { return nil }
        return output(at: low)..<output(at: high)
    }
}

nonisolated struct Timeline: Sendable {
    let spans: [Span]
    let duration: Tick

    init(_ clips: [Clip]) {
        var time: Tick = 0
        spans = clips.map { clip in
            defer { time += clip.duration }
            return Span(clip: clip, start: time)
        }
        duration = time
    }

    func index(at time: Tick) -> Int {
        min(spans.firstIndexAfter { $0.end > time }, spans.count - 1)
    }

    func span(at time: Tick) -> Span { spans[index(at: time)] }
    func source(at time: Tick) -> Tick { span(at: time).source(at: time) }

    func output(at source: Tick) -> Tick? {
        let i = spans.firstIndexAfter { $0.clip.end > source }
        guard i < spans.count, spans[i].clip.start <= source else { return nil }
        return spans[i].output(at: source)
    }

    func clips(from time: Tick) -> [Clip] {
        var clips = spans[index(at: time)...].map(\.clip)
        clips[0].start = source(at: time)
        return clips
    }

    struct Segment {
        let media: Range<Tick>
        let output: Range<Tick>
    }

    func segments(in edit: Timeline, length: Tick) -> [Segment] {
        var result: [Segment] = []
        var first = 0
        for target in edit.spans {
            while first < spans.count && spans[first].clip.end <= target.clip.start { first += 1 }
            for recorded in spans[first...] {
                guard recorded.clip.start < target.clip.end, recorded.start < length else { break }
                let low = max(recorded.clip.start, target.clip.start)
                let end = recorded.end <= length ? recorded.clip.end : recorded.source(at: length)
                let high = min(end, target.clip.end)
                guard low < high, let media = recorded.visible(low..<high), let output = target.visible(low..<high),
                      !media.isEmpty, !output.isEmpty else { continue }
                result.append(Segment(media: media, output: output))
            }
        }
        return result
    }

    func visible(_ range: Range<Tick>) -> Range<Tick>? {
        let start = spans.firstIndexAfter { $0.clip.end > range.lowerBound }
        let end = spans.firstIndexAfter { $0.clip.start >= range.upperBound }
        guard start < end, let first = spans[start].visible(range), let last = spans[end - 1].visible(range),
              first.lowerBound < last.upperBound else { return nil }
        return first.lowerBound..<last.upperBound
    }

    func removing(_ sourceRange: Range<Tick>) -> [Clip] {
        spans.flatMap { span -> [Clip] in
            let clip = span.clip
            guard clip.start < sourceRange.upperBound, clip.end > sourceRange.lowerBound else { return [clip] }
            var result: [Clip] = []
            if clip.start < sourceRange.lowerBound {
                var left = clip
                left.end = sourceRange.lowerBound
                if left.duration > 0 { result.append(left) }
            }
            if clip.end > sourceRange.upperBound {
                var right = clip
                if !result.isEmpty { right.id = UUID() }
                right.start = sourceRange.upperBound
                if right.duration > 0 { result.append(right) }
            }
            return result
        }
    }
}

nonisolated extension Array {
    func firstIndexAfter(_ condition: (Element) -> Bool) -> Int {
        var low = 0
        var high = count
        while low < high {
            let mid = (high + low) / 2
            if condition(self[mid]) { high = mid } else { low = mid + 1 }
        }
        return low
    }
}
