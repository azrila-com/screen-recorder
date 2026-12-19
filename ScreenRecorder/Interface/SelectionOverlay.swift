import AppBase
import AppKit
import CoreGraphics

final class SelectionOverlay {
    private unowned let capture: Capture
    private var panels: [NSPanel] = []

    init(_ capture: Capture) { self.capture = capture }

    func show(highlight: Bool = false) {
        hide()
        guard let target = capture.target, target.kind == .area || target.kind == .display else { return }
        for screen in NSScreen.screens where !highlight || screen.displayID == target.display {
            let panel = NSPanel.overlay(level: .floating)
            panel.ignoresMouseEvents = highlight
            panel.acceptsMouseMovedEvents = !highlight
            panel.setFrame(screen.frame, display: false)
            panel.contentView = SelectionView(capture, screen: screen, highlight: highlight)
            panel.orderFrontRegardless()
            panels.append(panel)
        }
        if !highlight { capture.panel.bringForward() }
    }

    func hide() {
        panels.forEach { $0.orderOut(nil) }
        panels.removeAll()
    }

    func refresh() { panels.forEach { $0.contentView?.needsDisplay = true } }
}

private final class SelectionView: NSView {
    private unowned let capture: Capture
    private let display: NSScreen
    private let highlight: Bool
    private var drag: (region: Region, action: Region.Drag, start: CGPoint)?

    override var isFlipped: Bool { true }

    init(_ capture: Capture, screen: NSScreen, highlight: Bool) {
        self.capture = capture
        self.display = screen
        self.highlight = highlight
        super.init(frame: CGRect(origin: .zero, size: screen.frame.size))
        if !highlight {
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseMoved, .cursorUpdate],
                                           owner: self, userInfo: nil))
        }
    }

    required init?(coder: NSCoder) { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let target = capture.target else { return }
        let selected = target.display == display.displayID
        let rect: CGRect
        if selected && target.kind == .area {
            rect = target.area.frame
        } else if selected && target.kind == .display {
            rect = bounds
        } else {
            rect = .zero
        }

        NSColor.black.withAlphaComponent(highlight ? 0.42 : 0.52).setFill()
        bounds.fill()
        guard !rect.isEmpty else { return }
        NSColor.clear.setFill()
        rect.fill(using: .copy)
        if highlight { return }

        NSColor.white.withAlphaComponent(0.95).setStroke()
        let outline = NSBezierPath(rect: rect.insetBy(dx: 0.75, dy: 0.75))
        outline.lineWidth = 1.5
        outline.stroke()
        guard selected && target.kind == .area else { return }
        for handle in target.area.handles {
            let point = handle.point(in: rect)
            let circle = NSBezierPath(ovalIn: CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8))
            NSColor.white.setFill()
            circle.fill()
            NSColor.black.withAlphaComponent(0.22).setStroke()
            circle.stroke()
        }

        let label = "\(rect.size.dimensions) pt   ·   \(rect.pixels(scale: target.scale).size.dimensions) px" as NSString
        let style: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.white,
        ]
        let size = label.size(withAttributes: style)
        let badge = CGRect(x: rect.midX - size.width / 2 - 10, y: rect.minY - 34, width: size.width + 20, height: 23)
            .within(bounds.insetBy(dx: 8, dy: 8))
        NSColor.black.withAlphaComponent(0.8).setFill()
        NSBezierPath(roundedRect: badge, xRadius: 7, yRadius: 7).fill()
        label.draw(at: CGPoint(x: badge.minX + 10, y: badge.midY - size.height / 2), withAttributes: style)
    }

    override func cursorUpdate(with event: NSEvent) { hover() }
    override func mouseMoved(with event: NSEvent) { hover() }

    func hover() {
        guard let target = capture.target, capture.phase == .choosing else { return }
        let point = NSEvent.mouseLocation
        switch target.kind {
        case .area:
            let local = CGPoint(x: point.x - display.frame.minX, y: display.frame.maxY - point.y)
            guard display.displayID == target.display else { return NSCursor.crosshair.set() }
            switch target.area.action(at: local, tolerance: 10) {
            case .create: NSCursor.crosshair.set()
            case .move: NSCursor.openHand.set()
            case .resize(let handle):
                if handle.horizontal == 0 { NSCursor.rowResize.set() }
                else if handle.vertical == 0 { NSCursor.columnResize.set() }
                else { NSCursor.crosshair.set() }
            }
        default: NSCursor.arrow.set()
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard var target = capture.target, capture.phase == .choosing else { return }
        let point = convert(event.locationInWindow, from: nil)
        let switched = target.display != display.displayID
        target.display = display.displayID

        switch target.kind {
        case .area:
            if switched {
                target.area = Region(size: display.frame.size, frame: target.area.frame, ratio: target.area.ratio)
            }
            drag = (target.area, switched ? .create : target.area.action(at: point, tolerance: 10), point)
        case .display:
            target.area = Region(size: display.frame.size)
        default: break
        }

        capture.target = target
        capture.overlay.refresh()
        if switched { capture.panel.showBar() }
        if event.clickCount == 2 && target.kind != .area { capture.start() }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let drag else { return }
        var area = drag.region
        area.frame = area.dragging(drag.action, from: drag.start, to: convert(event.locationInWindow, from: nil))
        capture.updateArea(area)
    }

    override func mouseUp(with event: NSEvent) {
        drag = nil
        capture.panel.bringForward()
        hover()
    }
}
