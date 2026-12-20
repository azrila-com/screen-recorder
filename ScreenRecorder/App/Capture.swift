import AppBase
import AppKit
import CoreGraphics
import Foundation
import Observation
import ScreenCaptureKit

@Observable final class Capture {
    enum Phase { case idle, choosing, countdown, preparing, recording, paused, finishing }

    unowned let studio: Studio
    let inputs = Inputs()
    private(set) var phase = Phase.idle
    private(set) var sessionOptions = Options()
    private(set) var seconds = 0
    private(set) var elapsed: Tick = 0
    private(set) var activeURL: URL?
    private(set) var needsAccess = false
    private(set) var flags = 0
    var target: Target?
    var notice: String?
    var selectionNotice: String? { phase == .choosing && !needsAccess ? notice : nil }
    var showCamera = true
    var isRecording: Bool { phase == .recording || phase == .paused }
    var inProgress: Bool { phase != .idle && phase != .choosing }
    var canStart: Bool {
        guard let target, phase == .choosing, inputs.pending.isEmpty, !needsAccess else { return false }
        if target.kind == .window && target.window == nil { return false }
        if target.kind == .device && inputs.sizes[.device] == nil { return false }
        if options.microphone != nil && inputs.feeds[.microphone] == nil { return false }
        if options.camera != nil && inputs.sizes[.camera] == nil { return false }
        return true
    }
    var options: Options { studio.preferences.options }

    @ObservationIgnored private(set) lazy var panel = CapturePanel(self)
    @ObservationIgnored private(set) lazy var overlay = SelectionOverlay(self)
    @ObservationIgnored private var picker: WindowPicker?
    @ObservationIgnored private let activity = Activity()
    @ObservationIgnored private var session: Take?
    @ObservationIgnored private var stream: SCStream?
    @ObservationIgnored private var clock: CaptureClock?
    @ObservationIgnored private var attempt = UUID()
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private(set) var finishTask: Task<Void, Error>?

    init(_ studio: Studio) {
        self.studio = studio
        inputs.onLoss = { [weak self] kind, message in
            if kind == .device, self?.isRecording == true { self?.stop() }
            Toast.show(message)
        }
    }

    func open() {
        if isRecording { return panel.showControls() }
        guard !inProgress else { return }
        if phase == .choosing {
            closeSelection()
            panel.hide()
        }
        if options.showNotes { studio.notes.show() }
        studio.projects.show(.all)
    }

    func prepareInputs() {
        inputs.refresh()
        restoreInputs()
    }

    func close() {
        guard !inProgress else { return }
        if phase == .choosing {
            closeSelection()
            panel.hide()
        } else if inputs.feeds[.camera] != nil {
            panel.hide()
        }
        inputs.stop()
    }

    func back() {
        if phase == .countdown {
            pending?.cancel()
            phase = .choosing
            panel.showBar()
            overlay.show()
        } else if phase == .choosing || needsAccess {
            open()
        } else if phase == .idle {
            close()
        } else if isRecording {
            panel.hideControls()
        }
    }

    private func closeSelection() {
        pending?.cancel()
        overlay.hide()
        inputs.includeDevice = false
        inputs.clear(.device)
        phase = .idle
        target = nil
        notice = nil
        needsAccess = false
        closePicker()
    }

    private func restoreInputs() {
        for (kind, saved) in [(Device.Kind.camera, options.camera), (.microphone, options.microphone)] {
            guard let saved, inputs.feeds[kind] == nil, inputs.pending[kind] == nil else { continue }
            inputs.select(saved, for: kind, limit: options.cameraLimit)
        }
    }

    func select(_ device: Device?, for kind: Device.Kind) {
        guard !inProgress else { return }
        switch kind {
        case .microphone: studio.preferences.options.microphone = device
        case .camera:
            studio.preferences.options.camera = device
            showCamera = true
        case .device: target?.device = device
        }
        inputs.select(device, for: kind, limit: options.cameraLimit)
    }

    func choose(_ kind: SourceKind) {
        guard !inProgress, let screen = NSScreen.underPointer else { return }
        studio.projects.hide()
        closeSelection()
        inputs.includeDevice = kind == .device
        prepareInputs()
        target = Target(kind: kind, screen: screen, options: options)
        phase = .choosing
        if options.showNotes { studio.notes.show() }
        guard kind != .device else { return panel.showBar() }
        if kind == .window { return chooseWindow() }

        if !CGPreflightScreenCaptureAccess() {
            needsAccess = true
            panel.showBar()
            return
        }
        startSelection()
    }

    func requestAccess() {
        if CGRequestScreenCaptureAccess() {
            checkAccess()
        } else {
            privacy("ScreenCapture")
        }
    }

    func checkAccess() {
        guard needsAccess else { return }
        if CGPreflightScreenCaptureAccess() {
            needsAccess = false
            notice = nil
            startSelection()
        } else {
            notice = "If macOS asks you to reopen Screen Recorder, save your work first."
        }
    }

    private func startSelection() {
        panel.showBar()
        overlay.show()
    }

    func chooseWindow() {
        guard target?.kind == .window, phase == .choosing else { return }
        notice = nil
        panel.hide()
        let picker = picker ?? WindowPicker(self)
        self.picker = picker
        picker.present()
    }

    func pickedWindow(_ filter: SCContentFilter?, error: String? = nil) {
        guard phase == .choosing, target?.kind == .window else { return }
        notice = error
        if let filter {
            guard filter.style == .window, filter.includedWindows.count <= 1 else {
                notice = "Select a single window to record."
                return panel.showBar()
            }
            target?.window = filter
            if let frame = target?.region {
                target?.display = NSScreen.screens.max { first, second in
                    let a = first.globalFrame.intersection(frame)
                    let b = second.globalFrame.intersection(frame)
                    return a.width * a.height < b.width * b.height
                }?.displayID ?? CGMainDisplayID()
            }
        } else if error == nil, target?.window == nil {
            return open()
        }
        panel.showBar()
    }

    private func closePicker() {
        picker?.close()
        picker = nil
    }

    func updateArea(_ area: Region) {
        target?.area = area
        overlay.refresh()
    }

    func screensChanged() {
        if isRecording {
            panel.keepVisible()
            if let target, target.kind == .area || target.kind == .display, target.screen == nil {
                Toast.show("The selected display disconnected.")
                stop()
            }
        } else if !inProgress, let kind = target?.kind, kind == .area || kind == .display {
            choose(kind)
        } else if phase == .choosing, panel.visible {
            panel.showBar()
        }
        studio.projects.placeIfVisible()
    }

    func start() {
        guard canStart, let target else { return }
        if target.kind == .area {
            studio.preferences.options.area = target.area.frame
            studio.preferences.options.ratio = target.area.ratio
        }
        sessionOptions = options
        if target.kind == .device { sessionOptions.systemAudio = false }
        notice = nil
        phase = .preparing
        pending?.cancel()
        pending = Task { [self] in
            do {
                try await prepare(target)
            } catch is CancellationError {
            } catch {
                guard !isRecording, phase != .finishing else { return }
                let failed = session
                session = nil
                if let failed { _ = await failed.finish(at: 0, discard: true) }
                inputs.feeds.values.forEach { $0.record(nil) }
                if let stream { try? await stream.stopCapture() }
                stream = nil
                if let url = activeURL { try? await Library.shared.trash(url) }
                activeURL = nil
                notice = error.localizedDescription
                phase = .choosing
                studio.updateDock()
                panel.showBar()
                overlay.show()
            }
        }
    }

    private func prepare(_ target: Target) async throws {
        if sessionOptions.countdown > 0 {
            seconds = sessionOptions.countdown
            phase = .countdown
            overlay.hide()
            panel.showCountdown()
            while seconds > 0 {
                try await Task.sleep(for: .seconds(1))
                try Task.checkCancellation()
                seconds -= 1
            }
        }
        try Task.checkCancellation()
        phase = .preparing
        overlay.hide()
        panel.showControls()
        let filter = target.kind == .device ? nil : try await target.captureFilter()
        guard inputs.pending.isEmpty, (sessionOptions.camera == nil || inputs.feeds[.camera]?.device == sessionOptions.camera),
              (sessionOptions.microphone == nil || inputs.feeds[.microphone]?.device == sessionOptions.microphone),
              (target.kind != .device || inputs.feeds[.device] != nil) else {
            throw Issue("A selected device is unavailable. Reconnect it or turn off that input.")
        }

        let title = target.title.prefix(65).replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let folder = try await Library.shared.prepare(in: sessionOptions.folder, named: Library.title(title))
        activeURL = folder
        var look = studio.presets.newLook
        look.shortcutsVisible = sessionOptions.showKeys
        if !sessionOptions.separateCursor { look.cursorVisible = false }
        let journal = Journal(kind: target.kind, scale: target.scale, autoZoom: sessionOptions.autoZoom, look: look)

        let id = UUID()
        attempt = id
        let take = Take(queue: inputs.queue, url: folder, journal: journal) { [weak self] change in
            Task { @MainActor in
                guard let self, self.attempt == id else { return }
                self.receive(change)
            }
        }
        session = take
        studio.updateDock()
        inputs.feeds.values.forEach { $0.record(take) }
        if let filter {
            let stream = try target.stream(filter: filter, options: sessionOptions, take: take)
            self.stream = stream
            try await stream.startCapture()
        }

        if phase == .preparing {
            try await Task.sleep(for: .seconds(7))
            if phase == .preparing { throw Issue("No frames arrived. Check the source and try again.") }
        }
    }

    private func receive(_ change: Take.Change) {
        guard phase == .preparing || isRecording else { return }
        switch change {
        case .began(let clock):
            guard let target, let activeURL, phase == .preparing else { return }
            self.clock = clock
            phase = .recording
            elapsed = 0
            flags = 0
            activity.start(target: target, options: sessionOptions, clock: clock, folder: activeURL,
                           ignored: Set(studio.shortcuts.bindings.values))
            if sessionOptions.highlight, target.kind == .area { overlay.show(highlight: true) }
            if !sessionOptions.showControls { panel.hideControls() }
            else { panel.showControls() }
            studio.status.update()
            let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            self.timer = timer
            RunLoop.main.add(timer, forMode: .common)
        case .bounds(let frame, let sample): activity.windowChanged(frame, sample: sample)
        case .inactive: pauseIfNeeded("Source unavailable. Restore it and resume recording.")
        case .warning(let message): Toast.show(message)
        case .failed(let message):
            Toast.show(message)
            if isRecording { stop() }
        }
    }

    private func tick() {
        guard let clock, phase == .recording else { return }
        let now = clock.elapsed()
        if now / .second != elapsed / .second {
            elapsed = now
            studio.status.update()
            session?.heartbeat()
            if now / .second % 2 == 0 { activity.checkpoint() }
        }
    }

    func togglePause() {
        guard isRecording, var clock else { return }
        clock.toggle(at: .host)
        self.clock = clock
        session?.update(clock)
        activity.update(clock)
        phase = clock.pausedAt == nil ? .recording : .paused
        elapsed = clock.elapsed()
        studio.notes.paused = phase == .paused
        studio.status.update()
    }

    func pauseIfNeeded(_ message: String) {
        guard phase == .recording else { return }
        togglePause()
        panel.showControls()
        Toast.show(message)
    }

    func flag() {
        guard phase == .recording else { return }
        flags += 1
        activity.flag()
        Toast.show("Flag \(flags) added")
    }

    func toggleControls() {
        guard isRecording else { return }
        if panel.visible { panel.hideControls() } else { panel.showControls() }
    }

    func discard(restart: Bool) {
        guard isRecording else { return }
        let title = restart ? "Start this recording again?" : "Discard this recording?"
        guard confirm(title, "You’ll lose this \(elapsed.clock) take.", action: restart ? "Start Again" : "Discard",
                      destructive: true) else { return }
        stop(discard: true, restart: restart)
    }

    func stop(discard: Bool = false, restart: Bool = false, quitting: Bool = false) {
        guard isRecording, let session, let clock, let target else { return }
        let duration = clock.elapsed()
        phase = .finishing
        attempt = UUID()
        timer?.invalidate()
        timer = nil
        pending?.cancel()
        let events = activity.stop()
        overlay.hide()
        panel.hide()
        studio.status.update()
        studio.notes.paused = false
        studio.notes.stop()
        inputs.feeds.values.forEach { $0.record(nil) }
        let stream = self.stream
        self.stream = nil
        self.clock = nil
        self.session = nil

        finishTask = Task { [self] in
            do {
                async let result = session.finish(at: duration, discard: discard)
                if let stream { try? await stream.stopCapture() }
                let completed = await result
                activeURL = nil
                if discard {
                    try await Library.shared.trash(session.url)
                    if restart {
                        phase = .choosing
                        self.target = target
                        start()
                        return
                    }
                } else {
                    var document = try await Library.shared.finish(session.url, journal: completed.journal, events: events)
                    try await studio.presets.attachImage(to: &document)
                    if quitting { studio.preferences.remember(document.url) }
                    else { studio.present(document, after: sessionOptions.after) }
                    if let message = completed.warnings.first { Toast.show(message) }
                    else if sessionOptions.systemAudio, !document.source.has(.system) { Toast.show("No system audio was received.") }
                    else if sessionOptions.microphone != nil, !document.source.has(.microphone) { Toast.show("No microphone audio was received.") }
                }
                reset()
            } catch {
                reset()
                if quitting { throw error }
                report(Issue("\(error.localizedDescription) Look in Projects for recoverable files."))
                studio.projects.show()
            }
        }
    }

    private func reset() {
        closePicker()
        activeURL = nil
        inputs.stop()
        inputs.includeDevice = false
        phase = .idle
        target = nil
        studio.updateDock()
        studio.projects.refreshIfVisible()
    }
}

func privacy(_ pane: String) {
    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(pane)") {
        NSWorkspace.shared.open(url)
    }
}
