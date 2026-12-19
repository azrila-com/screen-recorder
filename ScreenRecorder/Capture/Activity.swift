import AppBase
import AppKit
import ApplicationServices
import Carbon.HIToolbox

final class Activity {
    private var mouse: Any?
    private var keyboard: Any?
    private var timer: Timer?
    private var clock: CaptureClock?
    private var events = Events()
    private var pending = Events()
    private var frame = CGRect.zero
    private var visible = CGRect.unit
    private var drawsCursor = false
    private var observesClicks = false
    private var ignored = Set<Hotkey>()
    private var lastPoint: CGPoint?
    private var lastShape = Pointer.Shape.arrow
    private var lastRead: Tick = 0
    private let journal = DispatchQueue(label: "com.azrila.screenrecorder.events", qos: .utility)
    private var file: URL?

    func start(target: Target, options: Options, clock: CaptureClock, folder: URL, ignored: Set<Hotkey>) {
        self.clock = clock
        events = Events()
        pending = Events()
        file = folder.appending(component: "events.partial")
        self.ignored = ignored
        frame = target.global
        visible = .unit
        drawsCursor = options.separateCursor && target.kind != .device
        observesClicks = (drawsCursor || options.autoZoom) && target.kind != .device
        lastPoint = nil
        lastShape = .arrow
        lastRead = 0
        guard target.kind != .device else { return }

        if observesClicks {
            mouse = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown,
                                                                  .leftMouseUp, .rightMouseUp, .otherMouseUp]) { [weak self] event in
                self?.click(event)
            }
        }
        if drawsCursor {
            let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.move() }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
            move()
        }
        if options.showKeys && AXIsProcessTrusted() {
            keyboard = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in self?.keys(event) }
        }
    }

    func update(_ clock: CaptureClock) {
        self.clock = clock
        lastPoint = nil
        if clock.pausedAt == nil && drawsCursor { move() }
    }

    func windowChanged(_ bounds: CGRect, sample: WindowFrame) {
        frame = bounds
        guard visible != sample.content else { return }
        visible = sample.content
        if events.windows == nil { events.windows = [] }
        if pending.windows == nil { pending.windows = [] }
        events.windows?.append(sample)
        pending.windows?.append(sample)
    }

    func flag() {
        guard let time else { return }
        events.flags.append(time)
        pending.flags.append(time)
    }

    func checkpoint() {
        guard let file, !pending.pointers.isEmpty || !pending.keys.isEmpty || !pending.flags.isEmpty || pending.windows != nil else { return }
        let chunk = pending
        pending = Events()
        journal.async {
            guard var data = try? JSONEncoder().encode(chunk) else { return }
            data.append(10)
            if !FileManager.default.fileExists(atPath: file.path) {
                try? data.write(to: file, options: .atomic)
            } else if let handle = try? FileHandle(forWritingTo: file) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            }
        }
    }

    func stop() -> Events {
        timer?.invalidate()
        timer = nil
        mouse.map(NSEvent.removeMonitor)
        keyboard.map(NSEvent.removeMonitor)
        mouse = nil
        keyboard = nil
        clock = nil
        checkpoint()
        file = nil
        let result = events
        events = Events()
        return result
    }

    private var time: Tick? {
        guard let clock, clock.pausedAt == nil else { return nil }
        return clock.elapsed()
    }

    private func normalized(_ point: CGPoint) -> CGPoint? {
        guard frame.contains(point) else { return nil }
        return CGPoint(x: visible.minX + (point.x - frame.minX) / frame.width * visible.width,
                       y: visible.minY + (point.y - frame.minY) / frame.height * visible.height)
    }

    private func add(_ pointer: Pointer) {
        events.pointers.append(pointer)
        pending.pointers.append(pointer)
    }

    private func click(_ event: NSEvent) {
        guard let time, let location = event.cgEvent?.location, let point = normalized(location) else { return }
        let pressed = [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type)
        add(Pointer(time: time, point: point, kind: pressed ? .down : .up, shape: lastShape, button: event.buttonNumber))
        lastPoint = point
    }

    private func move() {
        guard let time else { return }
        let mouse = NSEvent.mouseLocation
        let point = CGPoint(x: mouse.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - mouse.y)
        guard let next = normalized(point) else {
            if let lastPoint {
                add(Pointer(time: time, point: lastPoint, kind: .exit))
                self.lastPoint = nil
            }
            return
        }

        if time - lastRead > .seconds(0.09) || lastPoint == nil {
            lastRead = time
            let cursor = NSCursor.currentSystem
            if cursor == .pointingHand { lastShape = .hand }
            else if cursor == .iBeam { lastShape = .text }
            else if cursor == .openHand || cursor == .closedHand { lastShape = .grab }
            else if cursor == .columnResize { lastShape = .horizontal }
            else if cursor == .rowResize { lastShape = .vertical }
            else if cursor == .crosshair { lastShape = .cross }
            else { lastShape = .arrow }
        }
        guard next != lastPoint || lastShape != events.pointers.last?.shape else { return }
        let dragging = NSEvent.pressedMouseButtons != 0
        add(Pointer(time: time, point: next, kind: dragging ? .drag : .move, shape: lastShape))
        lastPoint = next
    }

    private func keys(_ event: NSEvent) {
        guard let time, !IsSecureEventInputEnabled(), !event.isARepeat, event.modifierFlags.contains(.command) else { return }
        let shortcut = Hotkey(Int(event.keyCode), event.modifierFlags)
        guard !ignored.contains(shortcut) else { return }
        let key = KeyPress(time: time, keys: shortcut.label)
        events.keys.append(key)
        pending.keys.append(key)
    }
}
