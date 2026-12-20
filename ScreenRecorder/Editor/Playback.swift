import AVFoundation
import AppKit
import CoreMedia
import Observation
import SwiftUI

@Observable final class Playback {
    let player = AVPlayer()
    private(set) var position: Tick = 0
    private(set) var duration: Tick = 0
    private(set) var rate: Float = 0
    private(set) var muted: Bool
    private(set) var ready = false
    private(set) var failure: String?
    private(set) var renderPlan: Plan?
    var loop = false
    var previewSize = 720
    var quality = 1
    var isPlaying: Bool { rate != 0 }

    @ObservationIgnored private var movie: Movie?
    @ObservationIgnored private var update: Task<Void, Never>?
    @ObservationIgnored private var periodic: Any?
    @ObservationIgnored private var ended: NSObjectProtocol?
    @ObservationIgnored private var status: NSKeyValueObservation?
    @ObservationIgnored private var seeking = false
    @ObservationIgnored private var wanted: Tick?
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var chasing: Timer?
    @ObservationIgnored private var lastEdit: Edit?
    @ObservationIgnored private var renderSize = CGSize.zero
    @ObservationIgnored private var nextPreview = ContinuousClock.now
    @ObservationIgnored private var preroll: Task<Void, Never>?

    init(muted: Bool = false) {
        self.muted = muted
        player.actionAtItemEnd = .pause
        player.automaticallyWaitsToMinimizeStalling = false
        periodic = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, time.isNumeric, self.isPlaying, self.ready, !self.seeking, self.chasing == nil else { return }
                self.position = max(0, min(Tick(time: time), self.duration.lastFrame()))
            }
        }
    }

    func toggleMute(_ document: Document) {
        muted.toggle()
        load(document, at: position, rebuild: true)
    }

    func load(_ document: Document, at start: Tick, rebuild: Bool = false, autoplay: Bool = false) {
        let previousPosition = position
        let last = lastEdit
        let edit = document.edit
        if last?.clips != edit.clips || movie == nil || rebuild { duration = document.timeline.duration }
        position = min(max(0, start), duration.lastFrame())
        update?.cancel()
        if rebuild { movie = nil }
        let assemble = movie == nil || last?.hasSameMedia(as: edit) != true
        let side = max(120, previewSize / quality)
        let size = edit.outputSize(for: document.source.size, shortSide: side)
        guard size.width <= 16384, size.height <= 16384 else {
            failure = "This preview is too large. Choose a fixed aspect ratio."
            return
        }
        if assemble {
            let resume = autoplay ? 1 : max(0, rate)
            pause()
            rate = resume
            movie = nil
            ready = false
        } else if !isPlaying, previousPosition != position {
            seek(position)
        }
        failure = nil
        update = Task { [weak self] in
            guard let self else { return }
            do {
                if last != nil && !rebuild {
                    try await Task.sleep(until: nextPreview, clock: .continuous)
                    try Task.checkCancellation()
                    nextPreview = .now + .milliseconds(16)
                }
                let result: Movie
                if !assemble, let movie { result = movie }
                else { result = try await Movie.assemble(document, includeAudio: !muted) }
                try Task.checkCancellation()
                if !assemble, let last, renderSize == size, last.hasSamePicture(as: edit) {
                    player.currentItem?.audioMix = result.soundtrack.mix(for: edit)
                    lastEdit = edit
                    return
                }
                let plan = await Self.plan(document, reusing: assemble ? nil : renderPlan)
                try Task.checkCancellation()
                let video = result.video(plan, size: size, fps: 60, cursors: .system)
                renderPlan = plan
                renderSize = size
                self.movie = result
                self.lastEdit = edit
                if assemble {
                    replace(with: result, video: video, audio: result.soundtrack.mix(for: edit))
                    if position > 0 { seek(position) }
                    if rate > 0 { player.playImmediately(atRate: rate) }
                } else {
                    if last?.mix != edit.mix || last?.clips != edit.clips {
                        player.currentItem?.audioMix = result.soundtrack.mix(for: edit)
                    }
                    player.currentItem?.videoComposition = video
                }
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled {
                    pause()
                    failure = error.localizedDescription
                }
            }
        }
    }

    @concurrent private static func plan(_ document: Document, reusing previous: Plan?) async -> Plan {
        Plan(document, reusing: previous)
    }

    private func replace(with movie: Movie, video: AVVideoComposition, audio: AVAudioMix?) {
        ready = false
        revision += 1
        seeking = false
        wanted = nil
        let item = AVPlayerItem(asset: movie.asset)
        item.videoComposition = video
        item.audioMix = audio
        item.audioTimePitchAlgorithm = .spectral
        status = item.observe(\.status, options: [.new, .initial]) { [weak self] _, _ in
            Task { @MainActor in
                guard let self, let current = self.player.currentItem else { return }
                let becameReady = !self.ready && current.status == .readyToPlay
                self.ready = current.status == .readyToPlay
                if becameReady { self.preparePlayback() }
                if current.status == .failed {
                    self.failure = current.error?.localizedDescription ?? "This preview could not be played."
                    self.pause()
                }
            }
        }
        ended.map(NotificationCenter.default.removeObserver)
        ended = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification,
                                                       object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pause()
                self.seek(self.loop ? 0 : self.duration.lastFrame())
                if self.loop { self.play() }
            }
        }
        player.replaceCurrentItem(with: item)
    }

    private func preparePlayback() {
        preroll?.cancel()
        guard ready, !isPlaying, !seeking, !muted, movie?.soundtrack.channels.isEmpty == false else { return }
        preroll = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled, let self, ready, !isPlaying, !seeking,
                  player.status == .readyToPlay, player.rate == 0 else { return }
            player.preroll(atRate: 1, completionHandler: nil)
        }
    }

    func seek(_ time: Tick) {
        position = min(max(0, time), duration.lastFrame())
        wanted = position
        chase()
    }

    private func chase() {
        guard let wanted, !seeking, player.currentItem != nil else { return }
        self.wanted = nil
        seeking = true
        let generation = revision
        player.seek(to: wanted.time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.revision == generation else { return }
                self.seeking = false
                if self.wanted != nil { self.chase() }
                else { self.preparePlayback() }
            }
        }
    }

    func move(_ delta: Tick) {
        pause()
        seek(position + delta)
    }

    func pause() {
        chasing?.invalidate()
        chasing = nil
        rate = 0
        player.pause()
    }

    func toggle() {
        if isPlaying { pause() } else { play() }
    }

    func play(_ speed: Float = 1) {
        if isPlaying { pause() }
        guard duration > 0 else { return }
        if position >= duration.lastFrame() && speed > 0 { seek(0) }
        if position == 0 && speed < 0 { seek(duration.lastFrame()) }
        rate = speed
        if speed < 0 {
            let anchor = Tick.host
            let origin = position
            let timer = Timer(timeInterval: 1 / 30, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let next = origin + Tick(Double(Tick.host - anchor) * Double(speed))
                    self.seek(max(0, next))
                    if next <= 0 { self.pause() }
                }
            }
            chasing = timer
            RunLoop.main.add(timer, forMode: .common)
        } else {
            player.playImmediately(atRate: speed)
        }
    }

    func stop() {
        pause()
        update?.cancel()
        preroll?.cancel()
        if let periodic { player.removeTimeObserver(periodic) }
        periodic = nil
        status = nil
        ended.map(NotificationCenter.default.removeObserver)
        ended = nil
        player.replaceCurrentItem(with: nil)
        movie = nil
        renderPlan = nil
    }
}

struct PlayerSurface: NSViewRepresentable {
    let playback: Playback

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        let video = AVPlayerLayer(player: playback.player)
        video.videoGravity = .resizeAspect
        view.layer = video
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}
