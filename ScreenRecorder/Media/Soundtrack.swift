import AVFoundation
import CoreMedia
import Foundation

nonisolated struct Soundtrack: Sendable {
    enum Source { case system, microphone, voiceover, music }

    struct Channel: Sendable {
        let track: CMPersistentTrackID
        let source: Source
        let ranges: [Range<Tick>]
        var corrected = false
    }

    var channels: [Channel] = []

    func mix(for edit: Edit) -> AVAudioMix? {
        guard !channels.isEmpty else { return nil }
        let timeline = Timeline(edit.clips)
        let cuts = Set(zip(timeline.spans, timeline.spans.dropFirst()).compactMap { before, after in
            before.clip.end != after.clip.start || before.clip.speed != after.clip.speed ? after.start : nil
        })
        let mix = AVMutableAudioMix()
        mix.inputParameters = channels.map { channel in
            let input = AVMutableAudioMixInputParameters()
            input.trackID = channel.track
            let music = channel.source == .music
            if !music { input.audioTimePitchAlgorithm = channel.corrected ? .spectral : .varispeed }
            for range in channel.ranges {
                let start = range.lowerBound
                let end = range.upperBound
                let gain: Double = switch channel.source {
                case .system: edit.mix.system * timeline.span(at: start).clip.system
                case .microphone: edit.mix.microphone * timeline.span(at: start).clip.microphone
                case .voiceover: edit.mix.narration
                case .music: edit.mix.music
                }
                let fade = min((end - start) / 2, Tick.seconds(music ? 0.045 : 0.003))
                if fade > 0, music || cuts.contains(start) {
                    input.setVolumeRamp(fromStartVolume: 0, toEndVolume: Float(gain),
                                        timeRange: CMTimeRange(start: start.time, duration: fade.time))
                } else {
                    input.setVolume(Float(gain), at: start.time)
                }
                if fade > 0, music || cuts.contains(end) {
                    input.setVolumeRamp(fromStartVolume: Float(gain), toEndVolume: 0,
                                        timeRange: CMTimeRange(start: (end - fade).time, duration: fade.time))
                }
            }
            return input
        }
        return mix.copy() as? AVAudioMix
    }
}
