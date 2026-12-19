import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers

struct CaptionControls: View {
    let editor: Editor
    let editing: Bool

    private var captions: [Effect] {
        editor.edit.effects.compactMap { $0.visibleCaption(in: editor.timeline) }.sorted { $0.start < $1.start }
    }

    var body: some View {
        Group {
            TranscriptionControls(editor: editor, speech: editor.speech)
            if !editing {
                Toggle("Show captions", isOn: editor.binding(\.look.captionsVisible))
                Adjust("Text size", editor.binding(\.look.captionSize), 0.025...0.12, 0.05)
                Toggle("Place at top", isOn: editor.binding(\.look.captionTop))
                Divider()
                Button("Add Caption…", systemImage: "plus") {
                    editor.playback.pause()
                    if let text = prompt("Caption at \(editor.playback.position.label)", initial: "", action: "Add"), !text.isEmpty {
                        editor.add(.caption, text: text)
                    }
                }
            } else {
                Text("Click a word to jump to it. Shift-click to select a range. Cutting removes the passage from all tracks.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if !captions.isEmpty {
                Menu("Export Text") {
                    Button("SubRip (.srt)…") { save("srt") }
                    Button("WebVTT (.vtt)…") { save("vtt") }
                    Button("Plain Text…") { save("txt") }
                }
                Divider()
                if editing {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(captions) { cue in
                            if let range = editor.timeline.visible(cue.range) {
                                TranscriptCue(editor: editor, cue: cue, range: range)
                                Divider()
                            }
                        }
                    }
                } else {
                    EffectList(editor: editor, effects: captions)
                }
            } else if editing {
                Button("Add Captions") { editor.inspect(.captions) }
            }
        }
        .environment(editor)
    }

    private func save(_ format: String) {
        let type = UTType(filenameExtension: format) ?? .plainText
        guard let url = NSSavePanel.destination("\(editor.name).\(format)", type: type, outside: editor.document.url) else { return }
        do {
            let text = Subtitles.text(captions, timeline: editor.timeline, format: format)
            try text.write(to: url, atomically: true, encoding: .utf8)
            reveal(url)
        } catch { report(error) }
    }
}

struct CaptionEditor: View {
    let editor: Editor
    let effect: Effect
    @FocusState private var focused: Bool
    @State private var original: Effect?
    @State private var draft: String?

    var body: some View {
        TextField("Caption", text: Binding(get: {
            draft ?? effect.visibleCaption(in: editor.timeline)?.text ?? effect.text
        }, set: { value in
            draft = value
            let words = (original ?? effect).correctedWords(for: value, in: editor.timeline)
            editor.update(effect.id) { $0.text = value; $0.words = words }
        }), axis: .vertical)
            .lineLimit(2...8).textFieldStyle(.roundedBorder)
            .controlSize(.large)
            .focused($focused)
            .onChange(of: focused) { _, current in
                original = current ? effect : nil
                if !current { draft = nil }
                editor.group(current)
            }
            .onDisappear { editor.group(false) }
        Text("Editing this text leaves the video duration unchanged.").foregroundStyle(.secondary)
    }
}
