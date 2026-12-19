import AVFoundation
import AudioToolbox
import CoreMedia
import CoreVideo
import Foundation

nonisolated final class TrackWriter: @unchecked Sendable {
    private let writer: AVAssetWriter
    private typealias Sample = CMReadySampleBuffer<CMSampleBuffer.DynamicContent>
    private let input: AsyncStream<Sample>.Continuation
    private let encoding: Task<Void, Error>
    private var latest: CVReadOnlyPixelBuffer?
    private var last: Tick = -1
    private var pendingAudio: (sample: CMSampleBuffer, position: Tick)?
    private var audioFrames = 0
    private(set) var track: Track
    private(set) var dropped = 0

    init(role: Track.Role, first sample: CMSampleBuffer, at offset: Tick, folder: URL) throws {
        let file = role.rawValue + (role.isVideo ? ".mp4" : ".m4a")
        track = Track(role: role, file: file, offset: offset)
        writer = try AVAssetWriter(outputURL: folder.appending(component: file), fileType: role.isVideo ? .mp4 : .m4a)
        writer.movieFragmentInterval = CMTime(seconds: 2, preferredTimescale: 600)
        writer.initialMovieFragmentInterval = CMTime(seconds: 1, preferredTimescale: 600)

        let channel: AVAssetWriterInput
        if role.isVideo {
            guard let buffer = sample.imageBuffer else { throw Issue("No video frame arrived.") }
            let width = CVPixelBufferGetWidth(buffer)
            let height = CVPixelBufferGetHeight(buffer)
            let rate = min(120_000_000, max(3_000_000, width * height * (role == .screen ? 8 : 5)))
            let settings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: width, AVVideoHeightKey: height,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: rate, AVVideoExpectedSourceFrameRateKey: role == .screen ? 60 : 30,
                    AVVideoMaxKeyFrameIntervalDurationKey: 1, AVVideoAllowFrameReorderingKey: false,
                ],
            ]
            channel = AVAssetWriterInput(mediaType: .video, outputSettings: settings, sourceFormatHint: sample.formatDescription)
            channel.mediaTimeScale = 60_000
        } else {
            guard let format = sample.formatDescription?.audioStreamBasicDescription else {
                throw Issue("The audio format is not supported.")
            }
            let channels = min(2, Int(format.mChannelsPerFrame))
            channel = AVAssetWriterInput(mediaType: .audio, outputSettings: Profile.aac(channels: channels),
                                         sourceFormatHint: sample.formatDescription)
        }
        channel.expectsMediaDataInRealTime = true
        guard writer.canAdd(channel) else { throw Issue("The recording format is not supported.") }
        let receiver = writer.inputReceiver(for: channel)
        try writer.start()
        writer.startSession(atSourceTime: .zero)
        let (stream, continuation) = AsyncStream.makeStream(of: Sample.self, bufferingPolicy: .bufferingOldest(role.isVideo ? 4 : 128))
        input = continuation
        encoding = Task.detached(priority: .userInitiated) {
            defer { receiver.finish() }
            for await sample in stream {
                try await receiver.append(sample)
            }
        }
    }

    func append(_ sample: CMSampleBuffer, at time: Tick) throws {
        let position = time - track.offset
        guard position > last else { return }
        if writer.status == .failed { throw writer.error ?? Issue("Recording stopped. Check available space.") }
        if track.role.isVideo, let buffer = sample.imageBuffer {
            nonisolated(unsafe) let pixels = buffer
            let image = CVReadOnlyPixelBuffer(unsafeBuffer: pixels)
            guard enqueue(Sample(CMReadySampleBuffer(pixelBuffer: image, presentationTimeStamp: position.time))) else { return }
            if track.role == .screen { latest = image }
        } else if !track.role.isVideo {
            try flushAudio(until: time)
            pendingAudio = (sample, position)
        } else {
            return
        }
        last = position
        let duration = sample.duration.isNumeric && sample.duration > .zero ? Tick(time: sample.duration) : Tick.frame
        track.duration = position + duration
    }

    func flushAudio(until time: Tick) throws {
        guard let (sample, position) = pendingAudio, let format = sample.formatDescription,
              let asbd = format.audioStreamBasicDescription else { return }
        pendingAudio = nil
        let rate = asbd.mSampleRate
        let start = Int((position.seconds * rate).rounded())
        let end = min(start + sample.numSamples, Int(((time - track.offset).seconds * rate).rounded()))
        guard end > max(start, audioFrames) else { return }

        let planes = asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0 ? 1 : Int(asbd.mChannelsPerFrame)
        let bytes = Int(asbd.mBytesPerFrame) * planes
        let stalled = Issue("Audio could not be saved at the current input rate.")
        while start > audioFrames {
            let count = min(4096, start - audioFrames)
            let silent = CMReadySampleBuffer(audioDataBuffer: CMReadOnlyDataBlockBuffer(Data(count: bytes * count)),
                                             formatDescription: format, sampleCount: count,
                                             presentationTimeStamp: CMTime(value: Int64(audioFrames), timescale: CMTimeScale(rate)))
            guard enqueue(Sample(silent)) else { throw stalled }
            audioFrames += count
        }

        let range = (audioFrames - start)..<(end - start)
        let trimmed = range.count == sample.numSamples ? sample : try CMSampleBuffer(copying: sample, forRange: range)
        let timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: CMTimeScale(rate)),
                                        presentationTimeStamp: CMTime(value: Int64(audioFrames), timescale: CMTimeScale(rate)),
                                        decodeTimeStamp: .invalid)
        nonisolated(unsafe) let copy = try CMSampleBuffer(copying: trimmed, withNewTiming: [timing])
        guard enqueue(Sample(unsafeBuffer: copy)) else { throw stalled }
        audioFrames = end
    }

    private func enqueue(_ sample: Sample) -> Bool {
        if case .enqueued = input.yield(sample) { return true }
        dropped += 1
        return false
    }

    func extendScreen(to time: Tick) throws {
        guard let latest, time - last >= .frame else { return }
        if writer.status == .failed { throw writer.error ?? Issue("Cannot write the screen recording.") }
        if enqueue(Sample(CMReadySampleBuffer(pixelBuffer: latest, presentationTimeStamp: time.time))) {
            last = time
            track.duration = time + .frame
        }
    }

    func close(at end: Tick, completion: @escaping @Sendable (Result<Track, Error>) -> Void) {
        do {
            try flushAudio(until: end)
        } catch {
            cancel()
            completion(.failure(error))
            return
        }
        if track.role == .screen {
            try? extendScreen(to: end - .frame)
            track.duration = max(end, last + 1)
        } else {
            track.duration = min(track.duration, end - track.offset)
        }
        guard last >= 0, track.duration > 0, writer.status == .writing else {
            let error = writer.error ?? Issue("No usable \(track.role.rawValue) samples arrived.")
            cancel()
            completion(.failure(error))
            return
        }
        latest = nil
        input.finish()
        Task { [self, track] in
            do {
                try await encoding.value
                writer.endSession(atSourceTime: track.duration.time)
                await writer.finishWriting()
                guard writer.status == .completed else {
                    throw writer.error ?? Issue("The \(track.role.rawValue) track could not be saved.")
                }
                completion(.success(track))
            } catch {
                completion(.failure(error))
            }
        }
    }

    func cancel() {
        input.finish()
        encoding.cancel()
        if writer.status == .writing { writer.cancelWriting() }
    }
}
