import AppKit
import SwiftUI

struct TimelineView: View {
    let editor: Editor
    @State private var scale: Double?

    var body: some View {
        let lanes = Lane.visible(in: editor)
        let height = 40 + CGFloat(lanes.count) * 31 + 22
        ScrollView(.vertical) {
            TrackSurface(editor: editor, lanes: lanes, peaks: editor.peaks)
                .frame(height: height)
                .overlay(alignment: .topLeading) {
                    HStack(spacing: 1) {
                        IconButton("Waveform", "waveform", selected: editor.waveform) { editor.perform(.waveform) }
                            .disabled(editor.peaks == nil)
                        IconButton("Zoom Out Timeline", "minus.magnifyingglass", shortcut: "⌘−") { editor.perform(.zoomOut) }
                        IconButton("Zoom In Timeline", "plus.magnifyingglass", shortcut: "⌘=") { editor.perform(.zoomIn) }
                    }
                    .scaleEffect(0.87)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 5)
                }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: min(220, height + 4))
        .background(Color.panel)
        .simultaneousGesture(MagnifyGesture().onChanged { value in
            let maximum = max(2, editor.timeline.duration.seconds * 2)
            let origin = scale ?? editor.magnification
            scale = origin
            editor.magnification = min(maximum, max(1, origin * value.magnification))
        }.onEnded { _ in scale = nil })
        .task(id: editor.document.url, priority: .utility) {
            guard editor.peaks == nil, let peaks = try? await Waveform.read(editor.document), !Task.isCancelled else { return }
            editor.peaks = peaks
        }
    }
}

private enum Lane: String, CaseIterable {
    case clips = "Clips", zoom = "Zoom", masks = "Masks", layout = "Layout", captions = "Captions"

    static func visible(in editor: Editor) -> [Lane] {
        var lanes: [Lane] = [.clips, .zoom, .masks]
        if editor.source.has(.camera) { lanes.append(.layout) }
        if editor.edit.effects.contains(where: { $0.kind == .caption }) { lanes.append(.captions) }
        return lanes
    }

    var symbol: String {
        switch self {
        case .clips: "film"
        case .zoom: "plus.magnifyingglass"
        case .masks: "rectangle.dashed"
        case .layout: "rectangle.inset.filled"
        case .captions: "captions.bubble"
        }
    }

    var color: NSColor {
        let dark = NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return switch self {
        case .clips: dark ? NSColor(srgbRed: 0.55, green: 0.75, blue: 1, alpha: 1) : NSColor(srgbRed: 0.08, green: 0.30, blue: 0.58, alpha: 1)
        case .zoom: dark ? NSColor(srgbRed: 0.76, green: 0.69, blue: 1, alpha: 1) : NSColor(srgbRed: 0.37, green: 0.24, blue: 0.62, alpha: 1)
        case .masks: dark ? NSColor(srgbRed: 0.52, green: 0.84, blue: 0.79, alpha: 1) : NSColor(srgbRed: 0.04, green: 0.39, blue: 0.35, alpha: 1)
        case .layout: .systemOrange
        case .captions: .systemPink
        }
    }

    static func of(_ effect: Effect) -> Lane {
        if effect.kind.isZoom { return .zoom }
        if effect.kind.isMask { return .masks }
        return effect.kind == .layout ? .layout : .captions
    }
}

private struct TrackSurface: NSViewRepresentable {
    let editor: Editor
    let lanes: [Lane]
    let peaks: Waveform?

    func makeNSView(context: Context) -> TrackView { TrackView(editor: editor) }

    func updateNSView(_ view: TrackView, context: Context) {
        view.lanes = lanes
        view.passage = editor.passage.flatMap { editor.timeline.visible($0.source) }
        view.peaks = editor.waveform ? peaks : nil
        view.refresh(revision: editor.timelineRevision, selection: editor.selection, scissors: editor.scissors,
                     position: editor.playback.position, zoom: editor.magnification)
    }
}

private final class TrackView: NSView {
    private enum Item {
        case clip(Clip), effect(Effect), gap(Int), flag(Tick)
    }
    private struct Block {
        let rect: CGRect
        let item: Item
    }
    private enum Drag {
        case scrub, trim(Clip, Bool), move(Effect, Int), draw(Effect)
    }

    private let editor: Editor
    var lanes: [Lane] = []
    var peaks: Waveform? {
        didSet { if peaks?.id != oldValue?.id { needsDisplay = true } }
    }
    var passage: Range<Tick>? {
        didSet { if passage != oldValue { needsDisplay = true } }
    }
    private let head = PlayheadView()
    private var revision = -1
    private var selected: UUID?
    private var cutting = false
    private var blocks: [Block] = []
    private var drag: Drag?
    private var startX = 0.0
    private var dragScale = 1.0
    private var offset = 0.0
    private var zoom = 1.0
    private var playhead: Tick = 0
    private let left = 108.0
    private var width: Double { max(1, bounds.width - left - 18) }
    private var pixels: Double { width * zoom / Double(editor.timeline.duration) }
    private var headX: Double { x(playhead).rounded() }
    private var maximum: Double { width * (zoom - 1) }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override var acceptsFirstResponder: Bool { true }

    init(editor: Editor) {
        self.editor = editor
        super.init(frame: .zero)
        wantsLayer = true
        head.wantsLayer = true
        addSubview(head)
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        setAccessibilityLabel("Timeline")
        setAccessibilityHelp("Use the arrow keys to move by frame and Shift with an arrow to move by second.")
    }

    required init?(coder: NSCoder) { nil }

    override func accessibilityValue() -> Any? { playhead.label }
    override func accessibilityPerformIncrement() -> Bool { editor.perform(.next); return true }
    override func accessibilityPerformDecrement() -> Bool { editor.perform(.previous); return true }

    func refresh(revision: Int, selection: UUID?, scissors: Bool, position: Tick, zoom: Double) {
        let changed = revision != self.revision || selection != selected || scissors != cutting || self.zoom != zoom
        self.revision = revision
        selected = selection
        cutting = scissors
        let previousOffset = offset
        if self.zoom != zoom {
            let anchor = min(width, max(0, x(position) - left))
            self.zoom = zoom
            offset = min(maximum, max(0, Double(position) * pixels - anchor))
        }
        if position != playhead, drag == nil, zoom > 1 {
            let current = x(position) - left
            if current < 0 || current > width {
                offset = min(maximum, max(0, Double(position) * pixels - width * 0.2))
            }
        }
        playhead = position
        placeHead()
        if changed || offset != previousOffset { needsDisplay = true }
    }

    override func layout() {
        super.layout()
        placeHead()
    }

    private func placeHead() {
        let x = headX
        let hidden = x < left || x > left + width
        if head.isHidden != hidden { head.isHidden = hidden }
        let frame = CGRect(x: x - 5, y: 21, width: 10, height: max(0, bounds.height - 29))
        if head.frame != frame { head.frame = frame }
    }

    private func x(_ tick: Tick) -> Double { left + Double(tick) * pixels - offset }

    private func time(_ point: Double) -> Tick {
        let raw = max(0, (point - left + offset) / pixels)
        let frame = Tick((raw / Double(Tick.frame)).rounded()) * Tick.frame
        return min(editor.timeline.duration.lastFrame(), frame)
    }

    private func laneRect(_ index: Int) -> CGRect {
        let y = index == 0 ? 33 : 86 + (index - 1) * 31
        return CGRect(x: left, y: Double(y), width: width, height: index == 0 ? 47 : 26)
    }

    private func text(_ label: String, in rect: CGRect, size: Double = 11, color: NSColor = .secondaryLabelColor,
                      weight: NSFont.Weight = .medium, center: Bool = false) {
        guard rect.width > 3 else { return }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        style.alignment = center ? .center : .left
        let font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
        let y = (rect.midY - (font.ascender - font.descender) / 2).rounded()
        (label as NSString).draw(in: CGRect(x: rect.minX, y: y, width: rect.width, height: rect.height), withAttributes: [
            .font: font, .foregroundColor: color, .paragraphStyle: style,
        ])
    }

    private func fill(_ rect: CGRect, color: NSColor, radius: Double = 0) {
        color.setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
    }

    override func draw(_ dirtyRect: NSRect) {
        blocks.removeAll(keepingCapacity: true)
        offset = min(maximum, offset)
        for (i, lane) in lanes.enumerated() {
            let rect = laneRect(i)
            let config = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium).applying(.init(hierarchicalColor: .secondaryLabelColor))
            let symbol = NSImage(systemSymbolName: lane.symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config)
            symbol?.draw(in: CGRect(x: 18, y: rect.midY - 7, width: 15, height: 14))
            text(lane.rawValue, in: CGRect(x: 41, y: rect.minY, width: left - 45, height: rect.height))
            fill(rect, color: .labelColor.withAlphaComponent(0.036), radius: 6)
        }
        NSGraphicsContext.saveGraphicsState()
        CGRect(x: left - 7, y: 0, width: width + 14, height: bounds.height).clip()
        ruler()
        clips()
        for effect in editor.edit.effects where effect.id != editor.selection { block(effect) }
        if let selected = editor.selectedEffect { block(selected) }
        if let passage {
            let start = x(passage.lowerBound)
            let frame = CGRect(x: start, y: 26, width: max(1, x(passage.upperBound) - start), height: bounds.height - 36)
            fill(frame, color: .systemPink.withAlphaComponent(0.20))
            fill(CGRect(x: start, y: 26, width: frame.width, height: 3), color: .systemPink)
        }
        markers()
        placeHead()
        if zoom > 1 {
            fill(CGRect(x: left + offset / zoom, y: bounds.height - 5, width: max(10, width / zoom), height: 3),
                 color: .labelColor.withAlphaComponent(0.3), radius: 1.5)
        }
        NSGraphicsContext.restoreGraphicsState()
        window?.invalidateCursorRects(for: self)
    }

    private func ruler() {
        let options = [1.0 / 60, 1.0 / 12, 0.25, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600, 7200, 21600, 86400]
        let seconds = options.first { $0 * Double(Tick.second) * pixels >= 84 } ?? 172_800
        let step = Tick.seconds(seconds)
        let first = Tick(offset / pixels) / step
        let last = min(first + Tick(ceil(width / (Double(step) * pixels))) + 1, editor.timeline.duration / step)
        guard first <= last else { return }
        var nextLabel = left
        for index in first...last {
            let tick = index * step
            let label = seconds < 1 ? tick.label : tick.clock
            let origin = x(tick).rounded()
            let labelWidth = Double(label.count) * 6.5 + 3
            let labelX = min(max(left, origin - labelWidth / 2), left + width - labelWidth)
            if origin >= left - 1, origin <= left + width, labelX >= nextLabel {
                text(label, in: CGRect(x: labelX, y: 1, width: labelWidth, height: 20),
                     size: 10, color: .secondaryLabelColor, center: true)
                nextLabel = labelX + labelWidth + 8
            }
            for i in 0..<5 {
                let pos = x(tick + step * Tick(i) / 5).rounded()
                guard pos <= left + width else { break }
                fill(CGRect(x: pos, y: i == 0 ? 23 : 26, width: 1, height: i == 0 ? 6 : 3), color: .labelColor.withAlphaComponent(0.2))
            }
        }
    }

    private func clips() {
        let lane = laneRect(0)
        for span in editor.timeline.spans {
            let frame = CGRect(x: x(span.start), y: lane.minY, width: max(2, x(span.end) - x(span.start) - 2), height: lane.height)
            guard frame.intersects(lane) else { continue }
            let clip = span.clip
            let showPeaks = peaks != nil
            let position = frame.intersection(lane)
            let label = position.width > 132 ? "\(clip.duration.label)    \(clip.speed.name)" : clip.speed.name
            drawBlock(label, rect: frame, lane: .clips, selected: editor.selection == clip.id, wave: showPeaks)
            blocks.append(Block(rect: frame, item: .clip(clip)))
            if let peaks, position.width > 12 {
                let path = NSBezierPath()
                path.lineWidth = 1.4
                path.lineCapStyle = .round
                let baseline = position.maxY - 13
                for pixel in stride(from: position.minX + 5, to: position.maxX - 5, by: 2.5) {
                    let start = clip.start + clip.speed.source(Tick((pixel - frame.minX) / pixels))
                    let end = min(clip.end, start + clip.speed.source(Tick(2.5 / pixels)))
                    let value = max(0.45, 9 * sqrt(peaks.peak(from: start, to: end)))
                    path.move(to: CGPoint(x: pixel, y: baseline - value))
                    path.line(to: CGPoint(x: pixel, y: baseline + value))
                }
                Lane.clips.color.withAlphaComponent(0.76).setStroke()
                path.stroke()
            }
        }
    }

    private func block(_ effect: Effect) {
        let lane = Lane.of(effect)
        guard let index = lanes.firstIndex(of: lane), let range = editor.timeline.visible(effect.range) else { return }
        let row = laneRect(index)
        let frame = CGRect(x: x(range.lowerBound), y: row.minY, width: max(3, x(range.upperBound) - x(range.lowerBound) - 2), height: row.height)
        guard frame.intersects(row) else { return }
        let label: String
        if effect.kind == .caption {
            guard let caption = effect.visibleCaption(in: editor.timeline) else { return }
            label = caption.text
        } else { label = effect.name }
        drawBlock(label, rect: frame, lane: lane, selected: editor.selection == effect.id, enabled: effect.enabled)
        blocks.append(Block(rect: frame, item: .effect(effect)))
    }

    private func drawBlock(_ name: String, rect: CGRect, lane: Lane, selected: Bool, enabled: Bool = true, wave: Bool = false) {
        let color = lane.color
        let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.8, dy: 0.8), xRadius: 6, yRadius: 6)
        NSColor.windowBackgroundColor.setFill()
        path.fill()
        color.withAlphaComponent(enabled ? (selected ? 0.29 : 0.15) : 0.06).setFill()
        path.fill()
        path.lineWidth = selected ? 1.6 : 0.9
        color.withAlphaComponent(selected ? 1 : enabled ? 0.23 : 0.1).setStroke()
        path.stroke()
        var label = rect.intersection(CGRect(x: left, y: rect.minY, width: width, height: rect.height))
        if wave { label.size.height = 23 }
        if label.width > 22 {
            text(name, in: label.insetBy(dx: 7, dy: 0), size: 11, color: color.withAlphaComponent(enabled ? 1 : 0.55),
                 weight: .semibold, center: true)
        }
        if selected && rect.width > 15 {
            for x in [rect.minX + 4, rect.maxX - 6] {
                fill(CGRect(x: x, y: rect.midY - 6, width: 2, height: 12), color: color, radius: 1)
            }
        }
    }

    private func markers() {
        let timeline = editor.timeline
        for flag in editor.document.events.flags {
            guard let position = timeline.output(at: flag) else { continue }
            let area = CGRect(x: x(position) - 2, y: 7, width: 13, height: 14)
            let symbol = NSImage(systemSymbolName: "flag.fill", accessibilityDescription: "Flag")?
                .withSymbolConfiguration(.init(hierarchicalColor: .systemOrange))
            symbol?.draw(in: area)
            blocks.append(Block(rect: area.insetBy(dx: -2, dy: -3), item: .flag(position)))
        }
        var last: Tick = 0
        for i in 0...timeline.spans.count {
            let span = i < timeline.spans.count ? timeline.spans[i] : nil
            let gap = (span?.clip.start ?? editor.source.duration) - last
            last = span?.clip.end ?? last
            guard gap > 0 else { continue }
            let pos = x(span?.start ?? timeline.duration)
            guard pos >= left, pos <= left + width else { continue }
            let area = CGRect(x: min(left + width - 45, max(left, pos - 22)), y: 22, width: 45, height: 16)
            fill(area, color: NSColor(white: 0.28, alpha: 1), radius: 5)
            text("+\(gap.seconds.formatted(.number.precision(.fractionLength(0...1))))s", in: area, size: 10, color: .white, center: true)
            blocks.append(Block(rect: area, item: .gap(i)))
        }
    }

}

private final class PlayheadView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.setFill()
        CGRect(x: 4.25, y: 3, width: 1.5, height: bounds.height - 3).fill()
        let triangle = NSBezierPath()
        triangle.move(to: CGPoint(x: 0, y: 0))
        triangle.line(to: CGPoint(x: 10, y: 0))
        triangle.line(to: CGPoint(x: 5, y: 8))
        triangle.close()
        triangle.fill()
    }
}

extension TrackView {
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        editor.passage = nil
        editor.playback.pause()
        let point = convert(event.locationInWindow, from: nil)
        guard point.x >= left - 6 else { return }
        let at = time(point.x)
        startX = point.x
        dragScale = pixels
        if editor.scissors || event.modifierFlags.contains(.option) {
            editor.playback.seek(at)
            editor.split()
            return
        }
        guard let hit = blocks.last(where: { $0.rect.contains(point) }) else {
            if point.y > 30 { editor.select(nil) }
            editor.playback.seek(at)
            if laneRect(1).contains(point) {
                let count = editor.edit.effects.count
                editor.group(true)
                editor.add(.zoom)
                if editor.edit.effects.count > count, let effect = editor.selectedEffect {
                    drag = .draw(effect)
                } else {
                    editor.group(false)
                }
            } else {
                drag = .scrub
            }
            return
        }

        let tolerance = min(8, hit.rect.width * 0.25)
        let edge = point.x - hit.rect.minX < tolerance ? -1 : hit.rect.maxX - point.x < tolerance ? 1 : 0
        switch hit.item {
        case .flag(let tick): editor.playback.seek(tick)
        case .gap(let index): editor.restoreGap(at: index)
        case .clip(let clip):
            if edge != 0, clip.id == editor.selection {
                drag = .trim(clip, edge < 0)
                editor.group(true)
            } else {
                editor.select(clip.id)
                editor.playback.seek(at)
                drag = .scrub
            }
        case .effect(let effect):
            editor.select(effect.id)
            editor.playback.seek(at)
            drag = .move(effect, edge)
            editor.group(true)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let drag else { return }
        let point = convert(event.locationInWindow, from: nil)
        let delta = Tick(((point.x - startX) / dragScale / Double(Tick.frame)).rounded()) * Tick.frame
        switch drag {
        case .scrub: editor.playback.seek(time(point.x))
        case .trim(let clip, let left): editor.trim(clip, left: left, by: delta)
        case .draw(let effect):
            let end = editor.timeline.source(at: time(point.x))
            guard end != effect.start else { return }
            editor.update(effect.id) {
                $0.start = min(effect.start, end)
                $0.end = max(effect.start, end)
            }
            if let range = editor.selectedEffect.flatMap({ editor.timeline.visible($0.range) }) {
                editor.playback.seek((range.lowerBound + range.upperBound) / 2)
            }
        case .move(let effect, let direction):
            guard let range = editor.timeline.visible(effect.range) else { return }
            let timeline = editor.timeline
            let duration = editor.source.duration
            let minimum = min(effect.end - effect.start, Tick.frame)
            if direction == 0 {
                let start = timeline.source(at: max(0, range.lowerBound + delta))
                let change = max(-effect.start, min(duration - effect.end, start - effect.start))
                editor.update(effect.id) {
                    $0.start = effect.start + change
                    $0.end = effect.end + change
                }
            } else if direction < 0 {
                let start = timeline.source(at: max(0, range.lowerBound + delta))
                editor.update(effect.id) { $0.start = min(effect.end - minimum, start) }
            } else {
                let end = timeline.source(at: max(0, range.upperBound + delta - 1)) + 1
                editor.update(effect.id) { $0.end = max(effect.start + minimum, end) }
            }
        }
    }

    override func mouseUp(with event: NSEvent) {
        if drag != nil { editor.group(false) }
        drag = nil
    }

    override func scrollWheel(with event: NSEvent) {
        let factor = event.hasPreciseScrollingDeltas ? 1.0 : 18.0
        let dx = event.scrollingDeltaX
        let dy = event.scrollingDeltaY
        if abs(dy) > abs(dx) && bounds.height > 219 && event.hasPreciseScrollingDeltas {
            super.scrollWheel(with: event)
        } else if zoom > 1 {
            offset = min(maximum, max(0, offset - (abs(dx) > abs(dy) ? dx : dy) * factor))
            needsDisplay = true
        } else {
            let delta = abs(dx) > abs(dy) ? dx : dy
            editor.playback.move(-Tick(delta * factor / pixels))
        }
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if editor.scissors {
            addCursorRect(bounds, cursor: .crosshair)
            return
        }
        for block in blocks {
            switch block.item {
            case .gap, .flag: addCursorRect(block.rect, cursor: .pointingHand)
            case .clip(let clip) where clip.id != editor.selection: break
            default:
                let w = min(8, block.rect.width / 4)
                for x in [block.rect.minX, block.rect.maxX - w] {
                    addCursorRect(CGRect(x: x, y: block.rect.minY, width: w, height: block.rect.height), cursor: .resizeLeftRight)
                }
            }
        }
    }
}
