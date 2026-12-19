import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import ScreenCaptureKit

nonisolated extension Tick {
    static var host: Tick { Tick(time: CMClockGetTime(CMClockGetHostTimeClock())) }
}

nonisolated struct CaptureClock: Sendable {
    let start: Tick
    private(set) var pausedAt: Tick?
    private var excluded: Tick = 0
    private(set) var resumedAt: Tick = 0

    init(start: Tick) { self.start = start }

    func elapsed(at time: Tick = .host) -> Tick {
        Swift.max(0, (pausedAt ?? time) - start - excluded)
    }

    mutating func toggle(at time: Tick) {
        if let pausedAt {
            excluded += time - pausedAt
            self.pausedAt = nil
            resumedAt = time
        } else {
            pausedAt = time
        }
    }
}

nonisolated final class Take: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    struct Result: Sendable {
        let journal: Journal
        let warnings: [String]
    }

    enum Change: Sendable {
        case began(CaptureClock)
        case bounds(CGRect, WindowFrame)
        case inactive
        case failed(String)
        case warning(String)
    }

    let queue: DispatchQueue
    let url: URL
    let notify: @Sendable (Change) -> Void
    private var journal: Journal
    private var writers: [Track.Role: TrackWriter] = [:]
    private var disabled: Set<Track.Role> = []
    private var clock: CaptureClock?
    private var ended = false
    private var warnings: [String] = []
    private var lastFrame = CGRect.zero
    private var lastContent = CGRect.zero

    init(queue: DispatchQueue, url: URL, journal: Journal, notify: @escaping @Sendable (Change) -> Void) {
        self.queue = queue
        self.url = url
        self.journal = journal
        self.notify = notify
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !ended, sample.isValid else { return }
        if type == .screen {
            guard let attachment = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]])?.first,
                  let raw = attachment[.status] as? Int, let status = SCFrameStatus(rawValue: raw) else { return }
            if status == .blank || status == .suspended {
                if clock?.pausedAt == nil && clock != nil { notify(.inactive) }
                return
            }
            guard status == .complete || status == .started, sample.imageBuffer != nil else { return }
            guard let time = consume(sample, role: .screen, clock: stream.synchronizationClock) else { return }
            if journal.kind == .window, let screen = Self.rect(attachment[.screenRect]), !screen.isEmpty,
               let buffer = sample.imageBuffer {
                let scale = attachment[.scaleFactor] as? Double ?? journal.scale
                let surface = CGSize(width: Double(CVPixelBufferGetWidth(buffer)) / scale,
                                     height: Double(CVPixelBufferGetHeight(buffer)) / scale)
                let rect = Self.rect(attachment[.contentRect])?.normalized(to: surface).intersection(.unit) ?? .unit
                let content = rect.isEmpty ? CGRect.unit : rect
                if screen != lastFrame || content != lastContent {
                    lastFrame = screen
                    lastContent = content
                    notify(.bounds(screen, WindowFrame(time: time, content: content)))
                }
            }
        } else if type == .audio {
            consume(sample, role: .system, clock: stream.synchronizationClock)
        }
    }

    private static func rect(_ value: Any?) -> CGRect? {
        if let fields = value as? NSDictionary { return CGRect(dictionaryRepresentation: fields) }
        return value as? CGRect
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async { [self] in
            guard !ended else { return }
            notify(.failed(error.localizedDescription))
        }
    }

    func streamDidBecomeInactive(_ stream: SCStream) {
        queue.async { [self] in
            if !ended, clock != nil, clock?.pausedAt == nil { notify(.inactive) }
        }
    }

    @discardableResult
    func consume(_ sample: CMSampleBuffer, role: Track.Role, clock sourceClock: CMClock?) -> Tick? {
        dispatchPrecondition(condition: .onQueue(queue))
        guard !ended, clock?.pausedAt == nil, !disabled.contains(role), sample.isValid else { return nil }

        let pts = sample.presentationTimeStamp
        guard pts.isNumeric else { return nil }
        let host = sourceClock.map { CMSyncConvertTime(pts, from: $0, to: CMClockGetHostTimeClock()) } ?? pts
        let stamp = Tick(time: host)
        if clock == nil && role != .screen { return nil }
        let timing = clock ?? CaptureClock(start: stamp)
        guard stamp >= max(timing.resumedAt, timing.start) else { return nil }
        let time = timing.elapsed(at: stamp)
        do {
            if writers[role] == nil {
                let writer = try TrackWriter(role: role, first: sample, at: time, folder: url.media)
                writers[role] = writer
                journal.tracks.append(writer.track)
                try JSONEncoder().encode(journal).write(to: url.journal, options: .atomic)
            }
            try writers[role]?.append(sample, at: time)
            if clock == nil {
                clock = timing
                notify(.began(timing))
            }
            return time
        } catch {
            disabled.insert(role)
            if role == .screen {
                notify(.failed(error.localizedDescription))
            } else {
                let message = "The \(role.rawValue) track stopped. \(error.localizedDescription)"
                warnings.append(message)
                notify(.warning(message))
            }
            return nil
        }
    }

    func update(_ value: CaptureClock) {
        queue.async { [self] in
            guard !ended else { return }
            clock = value
            if value.pausedAt != nil {
                do {
                    try writers[.screen]?.extendScreen(to: value.elapsed() - .frame)
                    for writer in writers.values { try writer.flushAudio(until: value.elapsed()) }
                } catch {
                    notify(.warning(error.localizedDescription))
                }
            }
        }
    }

    func heartbeat() {
        queue.async { [self] in
            guard let clock, !ended, clock.pausedAt == nil, let screen = writers[.screen] else { return }
            let time = clock.elapsed()
            if time - screen.track.duration > .seconds(0.6) {
                do { try screen.extendScreen(to: time - .frame) } catch { notify(.failed(error.localizedDescription)) }
            }
        }
    }

    func finish(at duration: Tick, discard: Bool) async -> Result {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                ended = true
                if discard {
                    writers.values.forEach { $0.cancel() }
                    continuation.resume(returning: Result(journal: journal, warnings: []))
                    return
                }
                let group = DispatchGroup()
                journal.tracks = []
                for writer in writers.values {
                    if writer.track.role.isVideo && writer.dropped > 0 {
                        warnings.append("Skipped \(writer.dropped) \(writer.track.role.rawValue) frames while the Mac was busy.")
                    }
                    group.enter()
                    writer.close(at: max(duration, .frame)) { [self] result in
                        queue.async { [self] in
                            switch result {
                            case .success(let track): journal.tracks.append(track)
                            case .failure(let error): warnings.append(error.localizedDescription)
                            }
                            group.leave()
                        }
                    }
                }
                group.notify(queue: queue) { [self] in
                    continuation.resume(returning: Result(journal: journal, warnings: warnings))
                }
            }
        }
    }
}
