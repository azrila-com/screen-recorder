import AppKit
import Foundation
import Observation
import Speech
import SwiftUI

@Observable final class Transcription {
    private(set) var progress: Double?
    private(set) var languages: [Locale] = []
    private(set) var installed = Set<String>()
    private(set) var loaded = false
    @ObservationIgnored private var task: Task<Void, Never>?
    var language: Locale?
    var input: URL?

    func load() async {
        guard !loaded else { return }
        if SpeechTranscriber.isAvailable {
            let locales = await SpeechTranscriber.supportedLocales
            installed = Set(await SpeechTranscriber.installedLocales.map(\.identifier))
            languages = locales.sorted { name($0) < name($1) }
            language = await SpeechTranscriber.supportedLocale(equivalentTo: .current)
                ?? languages.first(where: { installed.contains($0.identifier) }) ?? languages.first
        }
        loaded = true
    }

    func name(_ locale: Locale) -> String {
        Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier
    }

    func start(_ editor: Editor, track: SpeechTrack) {
        guard let language, progress == nil else { return }
        let download = !installed.contains(language.identifier)
        if download && !confirm("Download \(name(language))?", "macOS will install this speech model. Your audio stays on this Mac.",
                                action: "Download") { return }
        let original = editor.edit.effects.filter { $0.kind == .caption }
        if !original.isEmpty && !confirm("Replace current captions?", "Existing captions stay unchanged until transcription finishes. You can undo the replacement.",
                                         action: "Transcribe") { return }
        progress = 0
        let duration = editor.source.duration
        task = Task { [weak editor] in
            defer { progress = nil; task = nil }
            do {
                let cues = try await track.captions(locale: language, duration: duration, download: download) { [self] value in
                    Task { @MainActor in if self.progress != nil { self.progress = value } }
                }
                try Task.checkCancellation()
                guard let editor, SpeechTrack.inProject(editor.document).contains(where: { $0.id == track.id }) else { return }
                installed.insert(language.identifier)
                if original != editor.edit.effects.filter({ $0.kind == .caption }),
                   !confirm("Replace the captions you edited?", "Your captions changed during transcription.", action: "Replace") { return }
                editor.change { edit in
                    edit.effects.removeAll { $0.kind == .caption }
                    edit.effects += cues
                    edit.look.captionsVisible = true
                }
            } catch {
                if !Task.isCancelled { report(error) }
            }
        }
    }

    func cancel() { task?.cancel() }
}

struct TranscriptionControls: View {
    let editor: Editor
    @Bindable var speech: Transcription
    var tracks: [SpeechTrack] { SpeechTrack.inProject(editor.document) }

    var body: some View {
        if let track = tracks.first(where: { $0.url == speech.input }) ?? tracks.first {
            VStack(alignment: .leading, spacing: 10) {
                Text("On-device transcription").fontWeight(.semibold)
                if let progress = speech.progress {
                    ProgressView(value: progress)
                    HStack {
                        Text(progress == 0 ? "Preparing…" : "Transcribing…").foregroundStyle(.secondary)
                        Spacer()
                        Button("Cancel", action: speech.cancel)
                    }
                } else if let current = speech.language {
                    if tracks.count > 1 {
                        Picker("Speech", selection: Binding(get: { track.url }, set: { speech.input = $0 })) {
                            ForEach(tracks) { option in Text(option.name).tag(option.url) }
                        }
                    }
                    Picker("Language", selection: Binding(get: { current }, set: { speech.language = $0 })) {
                        ForEach(speech.languages, id: \.self) { language in
                            if speech.installed.contains(language.identifier) { Text(speech.name(language)) }
                            else { Label(speech.name(language), systemImage: "arrow.down.circle") }
                        }
                    }
                    Button("Generate Transcript…", systemImage: "waveform.and.mic") { speech.start(editor, track: track) }
                } else if speech.loaded {
                    Text("On-device speech recognition is unavailable. You can still add captions by hand.").foregroundStyle(.secondary)
                } else { ProgressView().controlSize(.small) }
            }
            .task { await speech.load() }
            Divider()
        }
    }
}

struct Passage {
    let cue: UUID
    let anchor: Int
    let words: ClosedRange<Int>
    let source: Range<Tick>
}

struct TranscriptCue: View {
    let editor: Editor
    let cue: Effect
    let range: Range<Tick>

    private var selection: Passage? { editor.passage?.cue == cue.id ? editor.passage : nil }

    private var cutLabel: String {
        guard let selection else { return "Cut Passage from Video" }
        return selection.words.count == 1 ? "Cut Word from Video" : "Cut Words from Video"
    }

    private func select(_ index: Int, extend: Bool) {
        guard let words = cue.words else { return }
        let anchor = extend ? selection?.anchor ?? index : index
        let indices = min(anchor, index)...max(anchor, index)
        let low = max(cue.start, words[indices.lowerBound].start)
        let high = min(cue.end, words[indices.upperBound].end)
        guard low < high, let interval = editor.timeline.visible(low..<high) else { return }
        editor.passage = selection?.words == indices ? nil : Passage(cue: cue.id, anchor: anchor, words: indices, source: low..<high)
        editor.playback.pause()
        editor.playback.seek(interval.lowerBound)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Button(range.lowerBound.label) {
                editor.passage = nil
                editor.playback.pause()
                editor.playback.seek(range.lowerBound)
            }
            .buttonStyle(.link).monospacedDigit()
            if let words = cue.words {
                WordRows {
                    ForEach(words.indices, id: \.self) { index in
                        let selected = selection?.words.contains(index) == true
                        Button {
                            let flags = NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags
                            select(index, extend: flags.contains(.shift))
                        } label: {
                            Text(words[index].text.trimmingCharacters(in: .whitespacesAndNewlines))
                                .padding(2)
                                .background(Color.accentColor.opacity(selected ? 0.4 : 0), in: .rect(cornerRadius: 4))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? [.isSelected] : [])
                        .contextMenu {
                            if selection != nil { Button("Extend Selection Here") { select(index, extend: true) } }
                        }
                    }
                }
            } else { Text(cue.text).fixedSize(horizontal: false, vertical: true) }
            Button(cutLabel, systemImage: "scissors") { editor.removeFootage(selection?.source ?? cue.range) }
        }
    }
}

private struct WordRows: Layout {
    private func arrange(_ subviews: Subviews, in bounds: CGRect, place: Bool) -> CGFloat {
        var point = bounds.origin
        var height = 0.0
        for item in subviews {
            let size = item.sizeThatFits(.unspecified)
            if point.x + size.width > bounds.maxX && point.x > bounds.minX {
                point.x = bounds.minX
                point.y += height + 1
                height = 0
            }
            if place { item.place(at: point, anchor: .topLeading, proposal: .unspecified) }
            point.x += size.width
            height = max(height, size.height)
        }
        return point.y + height - bounds.minY
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 235
        return CGSize(width: width, height: arrange(subviews, in: CGRect(x: 0, y: 0, width: width, height: 0), place: false))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        _ = arrange(subviews, in: bounds, place: true)
    }
}
