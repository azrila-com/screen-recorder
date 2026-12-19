import AVFoundation
import CoreMedia
import Foundation

nonisolated struct Waveform: Sendable {
    let id = UUID()
    private let peaks: [Float]
    private let stride: Tick

    func peak(from start: Tick, to end: Tick) -> Double {
        let first = max(0, Int(start / stride))
        let last = min(peaks.count, Int(end / stride) + 1)
        guard first < last else { return 0 }
        return Double(peaks[first..<last].max() ?? 0)
    }

    @concurrent static func read(_ document: Document) async throws -> Waveform? {
        let source = document.source
        guard source.has(.system) || source.has(.microphone) else { return nil }
        let step = max(Tick.second / 100, source.duration / 500_000)
        var peaks = [Float](repeating: 0, count: Int(source.duration / step) + 1)
        for track in source.tracks where !track.role.isVideo {
            try Task.checkCancellation()
            let file = try document.url.media.checkedFile(track.file)
            let asset = AVURLAsset(url: file)
            let inputs = try await asset.loadTracks(withMediaType: .audio)
            guard inputs.indices.contains(track.index) else { continue }
            let input = inputs[track.index]
            let time = try await input.load(.timeRange).start
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: input, outputSettings: Profile.pcm)
            let samples = reader.outputProvider(for: output)
            try reader.start()
            while let sample = try await samples.next() {
                try Task.checkCancellation()
                let at = track.offset + Tick(time: sample.presentationTimeStamp - time)
                sample.withUnsafeSampleBuffer { buffer in
                    guard let data = buffer.dataBuffer else { return }
                    var bytes = 0
                    var address: UnsafeMutablePointer<Int8>?
                    guard CMBlockBufferGetDataPointer(data, atOffset: 0, lengthAtOffsetOut: &bytes,
                                                      totalLengthOut: nil, dataPointerOut: &address) == noErr,
                          let address else { return }
                    let values = UnsafeRawPointer(address).assumingMemoryBound(to: Int16.self)
                    var index = 0
                    while index < bytes / 2 {
                        let tick = at + Tick(index / 2) * (Tick.second / 48000)
                        let bin = Int(tick / step)
                        let end = min(bytes / 2, index + 480)
                        var value = 0
                        for i in index..<end { value = max(value, abs(Int(values[i]))) }
                        if peaks.indices.contains(bin) { peaks[bin] = max(peaks[bin], Float(value) / 32768) }
                        index = end
                    }
                }
            }
        }
        return Waveform(peaks: peaks, stride: step)
    }
}
