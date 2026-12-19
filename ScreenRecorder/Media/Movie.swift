import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import Foundation

nonisolated struct Movie: @unchecked Sendable {
    let asset: AVComposition
    let soundtrack: Soundtrack
    let screen: CGAffineTransform
    let camera: CGAffineTransform?
    let image: CIImage?
    let duration: Tick

    @concurrent static func assemble(_ document: Document, includeAudio: Bool = true) async throws -> Movie {
        let composition = AVMutableComposition()
        let timeline = document.timeline
        let edit = document.edit
        var soundtrack = Soundtrack()
        var screen = CGAffineTransform.identity
        var camera: CGAffineTransform?
        var assets: [URL: AVURLAsset] = [:]

        var tracks = document.source.tracks.map { ($0, document.url.media.appending(component: $0.file)) }
        if includeAudio, let file = edit.mix.narrationFile {
            tracks.append((Track(role: .microphone, file: file, offset: edit.mix.narrationStart),
                           try document.url.assets.checkedFile(file)))
        }

        for (index, entry) in tracks.enumerated() {
            try Task.checkCancellation()
            let (track, url) = entry
            if !includeAudio && !track.role.isVideo { continue }
            let asset = assets[url] ?? AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            assets[url] = asset
            let type: AVMediaType = track.role.isVideo ? .video : .audio
            let inputs = try await asset.loadTracks(withMediaType: type)
            guard inputs.indices.contains(track.index) else { throw Issue("A \(track.role.rawValue) track is missing in “\(track.file)”.") }
            let input = inputs[track.index]
            let range = try await input.load(.timeRange)
            let offset = track.offset + (track.role == .camera ? edit.cameraDelay : 0)
            let length = Tick(time: range.duration)
            let narration = index >= document.source.tracks.count
            let recorded = narration ? edit.mix.narrationClips : nil
            let media = Timeline(recorded ?? [Clip(start: offset, end: offset + length)])
            let segments = media.segments(in: timeline, length: length)
            if segments.isEmpty { continue }

            if type == .video {
                let id: CMPersistentTrackID = track.role == .screen ? 1 : 2
                guard let output = composition.addMutableTrack(withMediaType: .video, preferredTrackID: id) else {
                    throw Issue("Could not create the video track.")
                }
                output.naturalTimeScale = CMTimeScale(Tick.second)
                for part in segments { try place(part, from: input, offset: range.start, in: output) }
                let transform = try await input.load(.preferredTransform)
                if track.role == .screen { screen = transform } else { camera = transform }
            } else {
                let preserve = edit.mix.preservesPitch(for: track.role)
                let groups = Dictionary(grouping: segments) { part in
                    preserve && part.media.count != part.output.count
                }
                for corrected in [false, true] {
                    guard let parts = groups[corrected] else { continue }
                    let id = CMPersistentTrackID(10 + soundtrack.channels.count)
                    guard let output = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: id) else {
                        throw Issue("Could not create the audio track.")
                    }
                    output.naturalTimeScale = 48_000
                    for part in parts { try place(part, from: input, offset: range.start, in: output) }
                    let source: Soundtrack.Source = narration ? .voiceover : (track.role == .microphone ? .microphone : .system)
                    soundtrack.channels.append(.init(track: id, source: source, ranges: parts.map(\.output), corrected: corrected))
                }
            }
        }

        if includeAudio, let name = edit.mix.musicFile {
            let asset = AVURLAsset(url: try document.url.assets.checkedFile(name))
            guard let input = try await asset.loadTracks(withMediaType: .audio).first,
                  let output = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { throw Issue("Choose a music file with an audio track.") }
            let range = try await input.load(.timeRange)
            let length = Tick(time: range.duration)
            guard length >= .seconds(0.1) else { throw Issue("Choose a longer music file.") }
            var loops: [Range<Tick>] = []
            var start: Tick = 0
            while start < timeline.duration {
                try Task.checkCancellation()
                let part = min(timeline.duration - start, length)
                try output.insertTimeRange(CMTimeRange(start: range.start, duration: part.time), of: input, at: start.time)
                loops.append(start..<(start + part))
                start += part
            }
            soundtrack.channels.append(.init(track: output.trackID, source: .music, ranges: loops))
        }

        return Movie(asset: composition.copy() as! AVComposition, soundtrack: soundtrack,
                     screen: screen, camera: camera, image: try background(for: document), duration: timeline.duration)
    }

    private static func place(_ part: Timeline.Segment, from input: AVAssetTrack, offset: CMTime,
                              in track: AVMutableCompositionTrack) throws {
        let start = part.output.lowerBound.time
        let range = CMTimeRange(start: offset + part.media.lowerBound.time,
                                duration: (part.media.upperBound - part.media.lowerBound).time)
        try track.insertTimeRange(range, of: input, at: start)
        let duration = (part.output.upperBound - part.output.lowerBound).time
        if range.duration != duration {
            track.scaleTimeRange(CMTimeRange(start: start, duration: range.duration), toDuration: duration)
        }
    }

    static func background(for document: Document) throws -> CIImage? {
        guard document.edit.look.background == .image else { return nil }
        guard let file = document.edit.look.image,
              let image = CIImage(contentsOf: try document.url.assets.checkedFile(file), options: [.applyOrientationProperty: true]),
              !image.extent.isEmpty else { throw Issue("Choose a readable background image.") }
        return image
    }

    func video(_ plan: Plan, size: CGSize, fps: Int, cursors: CursorArt) -> AVVideoComposition {
        let renderer = Renderer(plan: plan, size: size, cursors: cursors, image: image)
        let instruction = Instruction(renderer: renderer, screen: screen, camera: camera)
        let settings = AVVideoComposition.Configuration(
            customVideoCompositorClass: Compositor.self,
            frameDuration: CMTime(value: 1, timescale: CMTimeScale(fps)),
            instructions: [instruction], renderSize: size
        )
        return AVVideoComposition(configuration: settings)
    }
}

nonisolated final class Instruction: NSObject, AVVideoCompositionInstructionProtocol {
    let renderer: Renderer
    let screen: CGAffineTransform
    let camera: CGAffineTransform?
    let enablePostProcessing = false
    let containsTweening = true
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    let timeRange: CMTimeRange
    var requiredSourceTrackIDs: [NSValue]? { camera == nil ? [NSNumber(value: 1)] : [NSNumber(value: 1), NSNumber(value: 2)] }

    init(renderer: Renderer, screen: CGAffineTransform, camera: CGAffineTransform?) {
        self.renderer = renderer
        self.screen = screen
        self.camera = camera
        timeRange = CMTimeRange(start: .zero, duration: renderer.plan.timeline.duration.time)
    }
}

nonisolated final class Compositor: NSObject, AVVideoCompositing {
    var sourcePixelBufferAttributes: [String: any Sendable]? {
        [kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                                     kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, kCVPixelFormatType_32BGRA],
         kCVPixelBufferMetalCompatibilityKey as String: true]
    }

    var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] {
        [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
         kCVPixelBufferMetalCompatibilityKey as String: true]
    }

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        autoreleasepool {
            do {
                guard let instruction = request.videoCompositionInstruction as? Instruction,
                      let pixels = request.sourceReadOnlyPixelBuffer(byTrackID: 1) else {
                    throw Issue("No screen frame at \(Tick(time: request.compositionTime).label).")
                }
                let source = pixels.withUnsafeBuffer { CIImage(cvPixelBuffer: $0) }.oriented(instruction.screen)
                let camera = instruction.camera.flatMap { transform in
                    request.sourceReadOnlyPixelBuffer(byTrackID: 2)?.withUnsafeBuffer { CIImage(cvPixelBuffer: $0) }.oriented(transform)
                }
                let time = Tick(time: request.compositionTime)
                let frame = try instruction.renderer.frame(screen: source, camera: camera, at: time)
                let output = try request.renderContext.makeMutablePixelBuffer()
                output.withUnsafeBuffer { buffer in
                    Layers.context.render(frame, to: buffer, bounds: frame.extent, colorSpace: Layers.space)
                }
                request.finish(withComposedPixelBuffer: CVReadOnlyPixelBuffer(output))
            } catch {
                request.finish(with: error)
            }
        }
    }
}
