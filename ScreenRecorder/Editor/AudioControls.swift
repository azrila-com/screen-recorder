import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

struct AudioControls: View {
    let editor: Editor
    private var mix: Mix { editor.edit.mix }

    var body: some View {
        Group {
            if editor.source.has(.microphone) { GainRow("Microphone", editor.binding(\.mix.microphone)) }
            if editor.source.has(.system) { GainRow("System audio", editor.binding(\.mix.system)) }
            if editor.edit.clips.contains(where: { $0.speed != .normal }) || mix.narrationClips != nil {
                Picker("Preserve pitch", selection: Binding(get: { mix.pitch ?? .speech }, set: { choice in
                    editor.change { $0.mix.pitch = choice }
                })) {
                    ForEach(Mix.Pitch.allCases, id: \.self) { Text($0.rawValue) }
                }
                Text("Voice tracks include the microphone and voiceover. Turn pitch correction off for precise timing of short sounds.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if editor.source.has(.microphone) || editor.source.has(.system) { Divider() }
            Text("Background music").fontWeight(.semibold)
            if let file = mix.musicFile {
                fileRow(file, narration: false)
                GainRow("Music", editor.binding(\.mix.music), level: 0.05)
                Text("Music repeats at its original speed until the end of the edit.").foregroundStyle(.secondary)
            }
            Button(mix.musicFile == nil ? "Add Music…" : "Replace Music…", systemImage: "music.note") { add(narration: false) }
            Divider()
            Text("Voiceover").fontWeight(.semibold)
            if let file = mix.narrationFile {
                fileRow(file, narration: true)
                GainRow("Voiceover", editor.binding(\.mix.narration))
                LabeledContent("Start in source", value: mix.narrationStart.label)
            } else {
                Text("Move the playhead to where the voiceover should start. It follows your cuts and speed changes.")
                    .foregroundStyle(.secondary)
            }
            Button("Record Voiceover…", systemImage: "mic") {
                editor.playback.pause()
                editor.sheet = .voiceover
            }
            Button("Import Voiceover…", systemImage: "waveform") { add(narration: true) }
        }
        .environment(editor)
    }

    private func fileRow(_ file: String, narration: Bool) -> some View {
        HStack {
            Text(file).lineLimit(1).truncationMode(.middle)
            Spacer()
            IconButton("Remove Audio", "xmark.circle") {
                editor.change { edit in
                    if narration { edit.mix.narrationFile = nil; edit.mix.narrationClips = nil }
                    else { edit.mix.musicFile = nil }
                }
            }
        }
    }

    private func add(narration: Bool) {
        editor.playback.pause()
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        guard panel.choose(), let input = panel.url else { return }
        let start = editor.sourceTime
        Task {
            do {
                let asset = AVURLAsset(url: input)
                guard try await asset.load(.isPlayable), let track = try await asset.loadTracks(withMediaType: .audio).first,
                      try await track.load(.timeRange).duration.seconds >= 0.1 else { throw Issue("Choose a playable audio file.") }
                let file = try await Library.shared.add(input, to: editor.document.url)
                editor.change { edit in
                    if narration {
                        edit.mix.narrationFile = file
                        edit.mix.narrationStart = start
                        edit.mix.narrationClips = nil
                    } else { edit.mix.musicFile = file }
                }
            } catch { report(error) }
        }
    }
}

private struct GainRow: View {
    let label: String
    @Binding var value: Double
    @State private var previous: Double
    let initial: Double

    init(_ title: String, _ binding: Binding<Double>, level: Double = 1) {
        label = title
        _value = binding
        _previous = State(initialValue: level)
        initial = level
    }

    var body: some View {
        HStack(spacing: 10) {
            IconButton(value == 0 ? "Unmute \(label)" : "Mute \(label)", value == 0 ? "speaker.slash" : "speaker.wave.2") {
                if value == 0 { value = previous }
                else { previous = value; value = 0 }
            }
            Adjust(label, $value, 0...1, initial)
        }
    }
}
