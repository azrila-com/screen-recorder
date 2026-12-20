import CoreGraphics
import Foundation

nonisolated struct Plan: Sendable {
    let edit: Edit
    let source: Source
    let events: Events
    let hasCursor: Bool
    let timeline: Timeline
    let focus: [UUID: FocusPath]
    let effects: [Effect]
    let captions: [Effect]

    init(_ document: Document, reusing previous: Plan? = nil) {
        edit = document.edit
        source = document.source
        events = document.events
        hasCursor = previous?.hasCursor ?? document.events.hasCursor
        if let previous, previous.edit.clips == edit.clips, previous.edit.effects == edit.effects {
            timeline = previous.timeline
            effects = previous.effects
            captions = previous.captions
            focus = previous.focus
            return
        }
        let timeline = document.timeline
        self.timeline = timeline
        var layers: [Effect] = []
        for effect in document.edit.effects where effect.enabled && effect.kind != .caption {
            if let last = layers.last, last.kind == .zoom, effect.kind == .zoom, last.end == effect.start,
               last.level == effect.level, last.point == effect.point, last.automatic == effect.automatic,
               last.instant == effect.instant {
                layers[layers.count - 1].end = effect.end
            } else {
                layers.append(effect)
            }
        }
        effects = layers
        captions = document.edit.effects.compactMap { $0.enabled ? $0.visibleCaption(in: timeline) : nil }
            .sorted { $0.start < $1.start }
        let clicks = effects.contains(where: \.automatic) ? events.pointers.filter { $0.kind == .down } : []
        var paths: [UUID: FocusPath] = [:]
        for effect in effects where effect.automatic {
            paths[effect.id] = FocusPath(block: effect, clicks: clicks, timeline: timeline)
        }
        focus = paths
    }

    func stage(at time: Tick, size: CGSize) -> Stage {
        Stage(plan: self, time: time, size: size)
    }
}

nonisolated struct Stage {
    let size: CGSize
    let screen: CGRect
    let camera: CGRect?
    let layout: CameraLayout
    let visible: CGRect
    let span: Span
    let sourceTime: Tick
    let effects: [Effect]
    let loupe: Effect?
    let caption: String?
    let shortcut: String?

    init(plan: Plan, time: Tick, size: CGSize) {
        self.size = size
        let edit = plan.edit
        let look = edit.look
        let span = plan.timeline.span(at: time)
        self.span = span
        let now = span.source(at: time)
        sourceTime = now
        let active = plan.effects.filter { $0.range.contains(now) }
        effects = active
        loupe = active.last { $0.kind == .loupe }
        let content = plan.events.window(at: now).intersection(edit.crop)
        let crop = content.isEmpty ? edit.crop : content
        var region = crop
        var magnification = 1.0

        if let zoom = active.last(where: { $0.kind == .zoom }) {
            let path = plan.focus[zoom.id]
            let target = path?.target(at: now, in: span, crop: crop, level: zoom.level)
            if let point = zoom.automatic ? target : zoom.point {
                let distance = min(now - zoom.start, zoom.end - now)
                let progress = zoom.instant || look.transition == 0 ? 1 : Motion.progress(distance.seconds / look.transition)
                magnification += (zoom.level - 1) * progress
                let width = crop.width / magnification
                let height = crop.height / magnification
                region = CGRect(x: point.x - width * 0.5, y: point.y - height * 0.5,
                                width: width, height: height).within(crop)
            }
        }
        visible = region

        let cameraMode = active.last { $0.kind == .layout }?.layout ?? look.cameraLayout
        let layout: CameraLayout = plan.source.has(.camera) ? cameraMode : .hidden
        self.layout = layout
        let bounds = CGRect(origin: .zero, size: size)
        let short = min(size.width, size.height)
        let padding = 1 + 2 * look.padding
        var area = bounds.centered(CGSize(width: size.width / padding, height: size.height / padding))

        switch layout {
        case .hidden:
            camera = nil
        case .full:
            camera = bounds
        case .split:
            let gap = short * 0.025
            if size.width >= size.height {
                let width = area.width * 0.32
                camera = CGRect(x: area.maxX - width, y: area.minY, width: width, height: area.height)
                area.size.width -= width + gap
            } else {
                let height = area.height * 0.32
                camera = CGRect(x: area.minX, y: area.maxY - height, width: area.width, height: height)
                area.size.height -= height + gap
            }
        case .overlay:
            let edge = short * 0.045
            let side = short * look.cameraSize * (1 + (look.cameraZoomScale - 1) * min(1, magnification - 1))
            let corner = look.cameraCorner
            let left = corner == .bottomLeft || corner == .topLeft
            let top = corner == .topLeft || corner == .topRight
            camera = CGRect(x: left ? edge : bounds.maxX - edge - side,
                            y: top ? edge : bounds.maxY - edge - side, width: side, height: side)
        }

        let ratio = plan.source.size.width * crop.width / (plan.source.size.height * crop.height)
        screen = area.fitted(ratio: ratio)
        let index = plan.captions.firstIndexAfter { $0.start > now }
        if look.captionsVisible, index > 0, plan.captions[index - 1].end > now {
            caption = plan.captions[index - 1].text
        } else {
            caption = nil
        }
        let keys = plan.events.keys
        let k = keys.firstIndexAfter { $0.time > now }
        if look.shortcutsVisible, k > 0, keys[k - 1].time >= max(span.clip.start, now - .seconds(1.3)),
           !edit.hiddenKeys.contains(keys[k - 1].time) {
            shortcut = keys[k - 1].keys
        } else {
            shortcut = nil
        }
    }

    func sourcePoint(_ point: CGPoint) -> CGPoint {
        let x = min(1, max(0, (point.x - screen.minX) / screen.width))
        let y = min(1, max(0, (point.y - screen.minY) / screen.height))
        return CGPoint(x: visible.minX + x * visible.width, y: visible.minY + y * visible.height)
    }

    func outputPoint(_ point: CGPoint) -> CGPoint {
        CGPoint(x: screen.minX + (point.x - visible.minX) / visible.width * screen.width,
                y: screen.minY + (point.y - visible.minY) / visible.height * screen.height)
    }

    func outputRect(_ rect: CGRect) -> CGRect {
        CGRect(origin: outputPoint(rect.origin), size: CGSize(width: rect.width / visible.width * screen.width,
                                                             height: rect.height / visible.height * screen.height))
    }
}

nonisolated extension CGRect {
    func centered(_ size: CGSize) -> CGRect {
        CGRect(x: midX - size.width / 2, y: midY - size.height / 2, width: size.width, height: size.height)
    }

    func fitted(ratio: CGFloat) -> CGRect {
        let w = min(width, height * ratio)
        return centered(CGSize(width: w, height: w / ratio))
    }

    func scaled(to size: CGSize) -> CGRect {
        CGRect(x: minX * size.width, y: minY * size.height, width: width * size.width, height: height * size.height)
    }

    func normalized(to size: CGSize) -> CGRect {
        scaled(to: CGSize(width: 1 / size.width, height: 1 / size.height))
    }

    func flipped(in height: Double) -> CGRect {
        CGRect(x: minX, y: height - maxY, width: width, height: self.height)
    }
}
