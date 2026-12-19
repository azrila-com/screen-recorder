import AVFAudio
import CoreMedia
import Foundation
import Speech

nonisolated struct SpeechTrack: Identifiable, Sendable {
    var id: URL { url }
    let name: String
    let url: URL
    let start: Tick
    var recorded: Timeline?

    static func inProject(_ document: Document) -> [SpeechTrack] {
        var tracks: [SpeechTrack] = []
        if let mic = document.source.tracks.first(where: { $0.role == .microphone }) {
            tracks.append(SpeechTrack(name: "Microphone", url: document.url.media.appending(component: mic.file), start: mic.offset))
        }
        if let file = document.edit.mix.narrationFile {
            let mix = document.edit.mix
            tracks.append(SpeechTrack(name: "Voiceover", url: document.url.assets.appending(component: file),
                                      start: mix.narrationStart, recorded: mix.narrationClips.map(Timeline.init)))
        }
        return tracks
    }

    private func word(_ text: String, range: CMTimeRange, duration: Tick) -> Word? {
        let low = max(0, Tick(time: range.start))
        let high = min(recorded?.duration ?? duration - start, Tick(time: range.end))
        guard high > low else { return nil }
        let from = recorded?.source(at: low) ?? (start + low)
        let to = recorded.map { $0.source(at: high - 1) + 1 } ?? (start + high)
        return Word(text: text, start: from, end: to)
    }

    @concurrent func captions(locale: Locale, duration: Tick, download: Bool,
                              progress: @escaping @Sendable (Double) -> Void) async throws -> [Effect] {
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            guard download else { throw Issue("Install the speech model for this language before transcribing.") }
            try await request.downloadAndInstall()
        }
        try Task.checkCancellation()
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let worker = Task {
            var cues: [Effect] = []
            for try await result in transcriber.results {
                try Task.checkCancellation()
                let text = result.text
                var words: [Word] = []
                for run in text.runs {
                    let value = String(text[run.range].characters)
                    if let range = run.audioTimeRange, range.isValid {
                        if let timed = word(value, range: range, duration: duration) { words.append(timed) }
                    } else if !words.isEmpty { words[words.count - 1].text += value }
                }
                if words.isEmpty, let timed = word(String(text.characters), range: result.range, duration: duration) {
                    words = [timed]
                }
                cues += Self.group(words)
                progress(min(1, Double(Tick(time: result.range.end)) / Double(max(1, recorded?.duration ?? duration - start))))
            }
            return cues
        }
        return try await withTaskCancellationHandler {
            do {
                let file = try AVAudioFile(forReading: url)
                guard let end = try await analyzer.analyzeSequence(from: file) else { throw Issue("The audio file is empty.") }
                try await analyzer.finalizeAndFinish(through: end)
                let result = try await worker.value
                guard !result.isEmpty else { throw Issue("No speech was found. Check the track and language.") }
                return result
            } catch {
                worker.cancel()
                await analyzer.cancelAndFinishNow()
                throw error
            }
        } onCancel: {
            worker.cancel()
            Task { await analyzer.cancelAndFinishNow() }
        }
    }

    private static func group(_ words: [Word]) -> [Effect] {
        var cues: [Effect] = []
        var line: [Word] = []
        var length = 0
        func finish() {
            guard let first = line.first, let last = line.last else { return }
            let text = line.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty && last.end > first.start {
                cues.append(Effect(kind: .caption, start: first.start, end: last.end, text: text, words: line))
            }
            length = 0
            line = []
        }
        for word in words {
            if let first = line.first, let last = line.last, length + word.text.count > 48 ||
                word.end - first.start > .seconds(4) || word.start - last.end > .seconds(0.55) {
                finish()
            }
            line.append(word)
            length += word.text.count
            if let end = word.text.last, ".?!。！？".contains(end) { finish() }
        }
        finish()
        return cues
    }
}
