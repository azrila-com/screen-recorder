import AVFoundation
import AudioToolbox
import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

nonisolated struct Profile: Equatable, Codable, Sendable {
    enum Format: String, Codable, CaseIterable, Sendable {
        case mp4 = "MP4", proRes = "ProRes", gif = "GIF"

        var suffix: String { self == .proRes ? "mov" : rawValue.lowercased() }
        var type: UTType {
            switch self {
            case .mp4: .mpeg4Movie
            case .proRes: .quickTimeMovie
            case .gif: .gif
            }
        }
    }

    enum Codec: String, Codable, CaseIterable, Sendable {
        case h264 = "H.264", hevc = "HEVC"
        case lt = "422 LT", standard = "422", hq = "422 HQ", full = "4444"

        var video: AVVideoCodecType {
            switch self {
            case .h264: .h264
            case .hevc: .hevc
            case .lt: .proRes422LT
            case .standard: .proRes422
            case .hq: .proRes422HQ
            case .full: .proRes4444
            }
        }
    }

    enum Quality: String, Codable, CaseIterable, Sendable {
        case high = "High Quality", social = "Social Media", web = "Web", small = "Web (Low)"

        var factor: Double {
            switch self {
            case .high: 0.32
            case .social: 0.16
            case .web: 0.095
            case .small: 0.055
            }
        }
    }

    var format = Format.mp4
    var shortSide = 720
    var fps = 60
    var codec = Codec.h264
    var quality = Quality.social
    var loop = true

    var dimensions: [Int] { format == .gif ? [480, 720, 1080] : [720, 1080, 2160] }
    var rates: [Int] { format == .gif ? [50, 30, 25, 20, 15, 10] : [60, 50, 30, 25, 24, 20, 10] }
    var codecs: [Codec] { format == .proRes ? [.lt, .standard, .hq, .full] : [.h264, .hevc] }
    var label: String { "\(format.rawValue)  ·  \(shortSide == 2160 ? "4K" : "\(shortSide)p")  ·  \(fps) fps" }

    static func standard(_ format: Format) -> Profile {
        switch format {
        case .mp4: Profile()
        case .proRes: Profile(format: format, shortSide: 1080, codec: .hq)
        case .gif: Profile(format: format, shortSide: 480, fps: 15)
        }
    }

    func bitRate(_ size: CGSize) -> Int {
        let factor: Double = switch format {
        case .mp4: quality.factor * (codec == .hevc ? 0.7 : 1)
        case .proRes: codec == .lt ? 1.7 : codec == .standard ? 2.4 : codec == .hq ? 3.6 : 5.5
        case .gif: 4
        }
        return Int(max(300_000, min(2_500_000_000, size.width * size.height * Double(fps) * factor)))
    }

    func bytes(_ size: CGSize, duration: Tick) -> Int64 {
        Int64(Double(bitRate(size) + 192_000) * duration.seconds / 8)
    }

    func videoSettings(_ size: CGSize) -> [String: Any] {
        var settings: [String: Any] = [
            AVVideoCodecKey: codec.video, AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ]
        if format == .mp4 {
            settings[AVVideoCompressionPropertiesKey] = [
                AVVideoAverageBitRateKey: bitRate(size),
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoMaxKeyFrameIntervalKey: fps * 2,
            ]
        }
        return settings
    }

    static let pcm: [String: any Sendable] = [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
        AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsNonInterleaved: false,
    ]

    var audioSettings: [String: Any] {
        format == .proRes ? Profile.pcm : Profile.aac(channels: 2)
    }

    static func aac(channels: Int) -> [String: Any] {
        [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: channels,
         AVEncoderBitRateKey: channels * 96_000]
    }
}

nonisolated struct Export: Sendable {
    typealias Progress = @Sendable (Double, String) -> Void
    typealias Samples = AVAssetReaderOutput.Provider<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>>

    let document: Document
    let profile: Profile
    let cursors: CursorArt
    let progress: Progress

    @concurrent func write(to url: URL) async throws {
        let plan = Plan(document)
        let size = document.edit.outputSize(for: document.source.size, shortSide: profile.shortSide)
        let count = max(1, Int(plan.timeline.duration / (Tick.second / Tick(profile.fps))))
        let folder = url.deletingLastPathComponent()
        guard size.width <= 8192, size.height <= 8192 else {
            throw Issue("This frame is too wide or tall to encode. Choose a smaller size or a fixed aspect ratio.")
        }
        guard !url.resolvingSymlinksInPath().path.hasPrefix(document.url.resolvingSymlinksInPath().path + "/") else {
            throw Issue("Choose a destination outside the project to keep the original tracks safe.")
        }
        try folder.requireSpace(profile.bytes(size, duration: plan.timeline.duration) + 10_000_000)
        let movie = try await Movie.assemble(document, includeAudio: profile.format != .gif)
        try Task.checkCancellation()
        let workspace = folder.appending(component: ".\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: workspace) }
        let temporary = workspace.appending(component: "Export.\(profile.format.suffix)")

        let reader = try AVAssetReader(asset: movie.asset)
        let tracks = try await movie.asset.loadTracks(withMediaType: .video)
        let output = AVAssetReaderVideoCompositionOutput(videoTracks: tracks, videoSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ])
        output.videoComposition = movie.video(plan, size: size, fps: profile.fps, cursors: cursors)
        let frames = reader.outputProvider(for: output)

        if profile.format == .gif {
            try reader.start()
            defer { reader.cancelReading() }
            try await gif(frames: frames, count: count, url: temporary)
        } else {
            try await encode(movie: movie, reader: reader, frames: frames, size: size, count: count, url: temporary)
        }

        try Task.checkCancellation()
        progress(0.98, "Checking file")
        try await verify(temporary, size: size, count: count, timeline: plan.timeline, expectsAudio: !movie.soundtrack.channels.isEmpty)
        try Task.checkCancellation()
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
        } else {
            try FileManager.default.moveItem(at: temporary, to: url)
        }
        progress(1, "Saved")
    }

    private func encode(movie: Movie, reader: AVAssetReader, frames: Samples, size: CGSize, count: Int, url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: profile.format == .mp4 ? .mp4 : .mov)
        let settings = profile.videoSettings(size)
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else {
            throw Issue("This Mac cannot encode \(profile.codec.rawValue) at this size.")
        }
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        videoInput.mediaTimeScale = 60_000
        let video = writer.inputPixelBufferReceiver(for: videoInput, pixelBufferAttributes: nil)

        var samples: Samples?
        var sound: AVAssetWriterInput.SampleBufferReceiver?
        if let audio = movie.soundtrack.mix(for: document.edit) {
            let tracks = try await movie.asset.loadTracks(withMediaType: .audio)
            let mix = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: Profile.pcm)
            mix.audioMix = audio
            mix.audioTimePitchAlgorithm = .varispeed
            samples = reader.outputProvider(for: mix)
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: profile.audioSettings)
            sound = writer.inputReceiver(for: input)
        }

        try writer.start()
        writer.startSession(atSourceTime: .zero)
        try reader.start()
        let end = CMTime(value: Int64(count), timescale: CMTimeScale(profile.fps))
        do {
            async let audio: Void = Self.transfer(samples, to: sound, until: end)
            do {
                defer { video.finish() }
                for i in 0..<count {
                    try Task.checkCancellation()
                    guard let frame = try await frames.next(), case let .pixelBuffer(buffer) = frame.content else {
                        throw Issue("A frame is missing at \(Double(i) / Double(profile.fps)) seconds.")
                    }
                    try await video.append(buffer, with: CMTime(value: Int64(i), timescale: CMTimeScale(profile.fps)))
                    if i.isMultiple(of: max(1, profile.fps / 5)) { progress(0.96 * Double(i + 1) / Double(count), "Rendering") }
                }
            }
            try await audio
            try Task.checkCancellation()
            writer.endSession(atSourceTime: end)
            progress(0.97, "Finishing")
            await writer.finishWriting()
            guard writer.status == .completed else { throw writer.error ?? Issue("Could not finish writing the video.") }
        } catch {
            reader.cancelReading()
            writer.cancelWriting()
            throw error
        }
    }

    @concurrent private static func transfer(_ samples: sending Samples?, to sound: sending AVAssetWriterInput.SampleBufferReceiver?,
                                             until end: CMTime) async throws {
        guard let samples, let sound else { return }
        defer { sound.finish() }
        while let sample = try await samples.next() {
            try Task.checkCancellation()
            if sample.presentationTimeStamp >= end { break }
            try await sound.append(sample)
        }
    }

    private func gif(frames: Samples, count: Int, url: URL) async throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, count, nil)
        else { throw Issue("Cannot write the GIF to this folder.") }
        if profile.loop {
            CGImageDestinationSetProperties(destination, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        }
        var elapsed = 0
        for i in 0..<count {
            try Task.checkCancellation()
            guard let sample = try await frames.next(), case let .pixelBuffer(buffer) = sample.content else {
                throw Issue("Could not render frame \(i + 1).")
            }
            try autoreleasepool {
                let frame = buffer.withUnsafeBuffer { CIImage(cvPixelBuffer: $0) }
                guard let image = Layers.context.createCGImage(frame, from: frame.extent) else {
                    throw Issue("Could not prepare frame \(i + 1) for GIF.")
                }
                let next = Int((Double(i + 1) * 100 / Double(profile.fps)).rounded())
                let delay = Double(next - elapsed) / 100
                let properties = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay,
                                                                  kCGImagePropertyGIFUnclampedDelayTime: delay]]
                CGImageDestinationAddImage(destination, image, properties as CFDictionary)
                elapsed = next
            }
            progress(0.96 * Double(i + 1) / Double(count), "Rendering")
        }
        guard CGImageDestinationFinalize(destination) else { throw Issue("Cannot finish the GIF. Check available space.") }
    }

    private func verify(_ url: URL, size: CGSize, count: Int, timeline: Timeline, expectsAudio: Bool) async throws {
        let error = Issue("The exported file did not pass verification. The previous file is unchanged.")
        if profile.format == .gif {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) == count,
                  CGImageSourceCreateImageAtIndex(source, count - 1, nil) != nil else { throw error }
            return
        }
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first,
              try await track.load(.naturalSize) == size else { throw error }
        if expectsAudio, try await asset.loadTracks(withMediaType: .audio).isEmpty { throw error }
        let duration = try await track.load(.timeRange).duration
        guard abs(duration.seconds - Double(count) / Double(profile.fps)) < 1.0 / Double(profile.fps) else { throw error }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.requestedTimeToleranceAfter = .zero
        generator.requestedTimeToleranceBefore = .zero
        generator.maximumSize = CGSize(width: 160, height: 160)
        let step = Tick.second / Tick(profile.fps)
        var indices: Set<Int> = [0, count - 1]
        for span in timeline.spans.dropFirst() {
            let i = min(count - 1, Int((span.start + step - 1) / step))
            indices.insert(i)
            indices.insert(max(i - 1, 0))
        }
        for index in indices.sorted() {
            try Task.checkCancellation()
            _ = try await generator.image(at: CMTime(value: Int64(index), timescale: CMTimeScale(profile.fps)))
        }
    }

    @concurrent static func frame(_ document: Document, at time: Tick, shortSide: Int, cursors: CursorArt) async throws -> Data {
        let movie = try await Movie.assemble(document, includeAudio: false)
        let generator = AVAssetImageGenerator(asset: movie.asset)
        let size = document.edit.outputSize(for: document.source.size, shortSide: shortSide)
        guard size.width <= 16384 && size.height <= 16384 else { throw Issue("Choose a fixed aspect ratio for this frame.") }
        generator.videoComposition = movie.video(Plan(document), size: size, fps: 60, cursors: cursors)
        generator.requestedTimeToleranceAfter = .zero
        generator.requestedTimeToleranceBefore = .zero
        let (image, _) = try await generator.image(at: min(time, movie.duration.lastFrame()).time)
        let png = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil) else {
            throw Issue("Could not prepare this frame.")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw Issue("Could not save this frame.") }
        return png as Data
    }
}
