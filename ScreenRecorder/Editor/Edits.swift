import AppBase
import CoreGraphics
import Foundation

extension Editor {
    func split() {
        playback.pause()
        let time = playback.position
        let index = timeline.index(at: time)
        let span = timeline.spans[index]
        let cut = span.source(at: time)
        guard cut > span.clip.start, cut < span.clip.end,
              span.clip.speed.output(cut - span.clip.start) > 0,
              span.clip.speed.output(span.clip.end - cut) > 0 else { return }
        var right = span.clip
        right.id = UUID()
        right.start = cut
        change { edit in
            edit.clips[index].end = cut
            edit.clips.insert(right, at: index + 1)
        }
        select(right.id)
    }

    func removePrevious() {
        let index = timeline.index(at: playback.position)
        guard index > 0 else { return }
        let current = edit.clips[index]
        change { $0.clips.remove(at: index - 1) }
        select(current.id)
    }

    func removeSelection() {
        guard let id = selection else { return }
        if selectedClip != nil && edit.clips.count == 1 {
            return Toast.show("Keep at least one clip in the project.")
        }
        change { edit in
            edit.clips.removeAll { $0.id == id }
            edit.effects.removeAll { $0.id == id }
        }
    }

    func restoreGap(at index: Int) {
        let start: Tick = index == 0 ? 0 : edit.clips[index - 1].end
        let end = index == edit.clips.count ? source.duration : edit.clips[index].start
        guard end > start else { return }
        let restored = Clip(start: start, end: end)
        change { $0.clips.insert(restored, at: index) }
        select(restored.id)
    }

    func trim(_ clip: Clip, left: Bool, by delta: Tick) {
        guard let i = edit.clips.firstIndex(where: { $0.id == clip.id }) else { return }
        let from = i > 0 ? edit.clips[i - 1].end : 0
        let to = i + 1 < edit.clips.count ? edit.clips[i + 1].start : source.duration
        let minimum = min(clip.end - clip.start, clip.speed.source(.frame))
        change {
            if left { $0.clips[i].start = min(clip.end - minimum, max(from, clip.start + clip.speed.source(delta))) }
            else { $0.clips[i].end = max(clip.start + minimum, min(to, clip.end + clip.speed.source(delta))) }
        }
    }

    func add(_ kind: Effect.Kind, point: CGPoint? = nil, rect: CGRect? = nil, text: String = "") {
        playback.pause()
        let start = sourceTime
        var end = min(source.duration, start + .seconds(3))
        if kind.isZoom {
            for other in edit.effects where other.kind.isZoom {
                if other.range.contains(start) {
                    select(other.id)
                    return Toast.show("A zoom already covers this frame. Adjust it or choose a different time.")
                }
                if other.start > start { end = min(end, other.start) }
            }
        }
        guard let range = timeline.visible(start..<end), !kind.isMask || range.upperBound - range.lowerBound >= .frame else {
            return Toast.show("Move the playhead back to leave room for this effect.")
        }
        var effect = Effect(kind: kind, start: start, end: end)
        if let point { effect.point = point }
        if let rect { effect.rect = rect.within(.unit) }
        effect.text = text
        change { $0.effects.append(effect) }
        select(effect.id)
        if kind.isMask || kind.isZoom {
            playback.seek((range.lowerBound + range.upperBound) / 2)
        }
    }

    func update(_ id: UUID, _ body: (inout Effect) -> Void) {
        change { edit in
            guard let index = edit.effects.firstIndex(where: { $0.id == id }) else { return }
            let original = edit.effects[index]
            var effect = original
            body(&effect)
            if effect.kind.isZoom, effect.range != original.range {
                let length = effect.end - effect.start
                let moving = length == original.end - original.start
                for other in edit.effects where other.kind.isZoom && other.id != id {
                    if other.end <= original.start, effect.start < other.end {
                        effect.start = other.end
                        if moving { effect.end = effect.start + length }
                    }
                    if other.start >= original.end, effect.end > other.start {
                        effect.end = other.start
                        if moving { effect.start = effect.end - length }
                    }
                }
            }
            if effect.kind == .loupe { effect.automatic = false }
            edit.effects[index] = effect
        }
    }

    func splitEffect(_ effect: Effect) {
        let time = sourceTime
        guard effect.start < time, time < effect.end,
              let index = edit.effects.firstIndex(where: { $0.id == effect.id }) else { return }
        var second = effect
        second.id = UUID()
        second.start = time
        change { edit in
            edit.effects[index].end = time
            edit.effects.insert(second, at: index + 1)
        }
        select(second.id)
    }

    func restoreZooms() {
        change { edit in
            edit.effects.removeAll { $0.automatic && $0.kind == .zoom }
            let defaults = document.events.zooms(duration: source.duration, keeping: edit.effects)
            edit.effects.append(contentsOf: defaults)
        }
    }

    func removeFootage(_ range: Range<Tick>) {
        let kept = timeline.removing(range)
        guard !kept.isEmpty else { return Toast.show("Keep at least one clip in the project.") }
        change { $0.clips = kept }
    }
}
