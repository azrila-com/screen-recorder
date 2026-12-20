import AppBase
import AppKit
import SwiftUI

extension Color {
    static let workspace = Color(nsColor: NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return NSColor(white: dark ? 0.082 : 0.918, alpha: 1)
    })
    static let panel = Color(nsColor: .windowBackgroundColor)
}

struct EditorView: View {
    @Bindable var editor: Editor

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    PreviewCanvas(editor: editor)
                    Transport(editor: editor)
                }
                .background(Color.workspace)
                if !editor.preview, editor.inspectorVisible {
                    Divider()
                    Inspector(editor: editor).frame(width: 282)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if !editor.preview, editor.timelineVisible {
                Divider()
                TimelineView(editor: editor)
            }
        }
        .background(Color.panel)
        .onChange(of: editor.preview) {
            guard let window = editor.owner?.window else { return }
            let frame = window.frame
            window.toolbar?.isVisible = !editor.preview
            window.setFrame(frame, display: true)
        }
        .sheet(item: $editor.sheet) { sheet in
            switch sheet {
            case .export: ExportSheet(editor: editor)
            case .crop: CropSheet(editor: editor)
            case .review: ReviewSheet(editor: editor, review: editor.review)
            case .voiceover: VoiceoverSheet(editor: editor, start: editor.playback.position)
            }
        }
        .frame(minWidth: 868, minHeight: 518)
    }
}

struct PresetMenu: View {
    let editor: Editor
    private let presets = Studio.shared.presets

    var body: some View {
        Menu {
            ForEach(presets.builtIn) { preset in Button(preset.name) { editor.apply(preset) } }
            if !presets.saved.isEmpty {
                Divider()
                ForEach(presets.saved) { preset in
                    Button(preset.name) { editor.apply(preset) }
                }
                Menu("Manage") {
                    ForEach(presets.saved) { preset in
                        Menu(preset.name) {
                            Button("Update from Project") { presets.save(editor.document, replacing: preset) }
                            Button("Rename…") { presets.rename(preset) }
                            Button(presets.preferred == preset.id ? "Clear Default" : "Set as Default") {
                                presets.preferred = presets.preferred == preset.id ? nil : preset.id
                            }
                            Button("Apply to Projects…") { presets.applyToProjects(preset) }
                            Button("Show in Finder") { reveal(presets.folder(preset)) }
                            Divider()
                            Button("Remove…", role: .destructive) { presets.remove(preset) }
                        }
                    }
                }
            }
            Divider()
            Button("Save as Preset…") { presets.save(editor.document) }
            Button("Import Preset…") { presets.importPreset() }
        } label: { Label("Presets", systemImage: "square.stack.3d.up") }
        .menuStyle(.borderlessButton).fixedSize().padding(.horizontal, 6)
    }
}

struct QuickMenu: View {
    let editor: Editor

    var body: some View {
        Menu {
            Section(Preferences.shared.options.quick.label) {
                ForEach([EditorAction.file, .clipboard, .share], id: \.self) { action in
                    Button(action.name) { editor.perform(action) }
                }
            }
            Divider()
            Button("Copy Current Frame") { editor.perform(.copyFrame) }
            Button("Export Current Frame…") { editor.perform(.saveFrame) }
            Divider()
            Button("Previous Clipboard Exports") {
                do {
                    try FileManager.default.createDirectory(at: Exporter.previous, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(Exporter.previous)
                } catch { report(error) }
            }
            Button("Quick Export Settings…") { Studio.shared.settings.show(3) }
        } label: {
            Image(systemName: "square.and.arrow.up").font(.system(size: 15, weight: .medium))
        }
        .menuStyle(.borderlessButton).fixedSize().menuIndicator(.hidden)
        .padding(.horizontal, 7).help("Quick Export")
    }
}

private struct QualityMenu: View {
    let editor: Editor
    private var playback: Playback { editor.playback }
    var compact = false

    var body: some View {
        Menu {
            Section("Canvas Zoom") {
                Button("Fit to Window") { editor.viewScale = 1 }
                Button("Zoom In") { editor.viewScale = min(4, editor.viewScale * 1.25) }.disabled(editor.viewScale >= 4)
                Button("Zoom Out") { editor.viewScale = max(0.25, editor.viewScale / 1.25) }.disabled(editor.viewScale <= 0.25)
            }
            Divider()
            Section("Preview Size") {
                ForEach([480, 720, 1080, 1440, 2160], id: \.self) { side in
                    Button {
                        playback.previewSize = side
                        editor.previewChanged()
                    } label: {
                        if side == playback.previewSize { Label("\(side)p", systemImage: "checkmark") }
                        else { Text("\(side)p") }
                    }
                }
            }
            Section("Preview Quality") {
                ForEach([1, 2, 4], id: \.self) { amount in
                    let name = amount == 1 ? "Full" : amount == 2 ? "Half" : "Quarter"
                    Button {
                        playback.quality = amount
                        editor.previewChanged()
                    } label: {
                        if amount == playback.quality { Label(name, systemImage: "checkmark") }
                        else { Text(name) }
                    }
                }
            }
            Divider()
            Button(editor.reel ? "Hide Reel Guides" : "Show Reel Guides") { editor.perform(.reel) }
        } label: {
            if compact { Image(systemName: "magnifyingglass") }
            else { Text((editor.viewScale == 1 ? "Fit" : editor.viewScale.formatted(.percent.precision(.fractionLength(0)))) + "   \(playback.previewSize / playback.quality)p") }
        }
        .monospacedDigit().help("Preview Quality").menuStyle(.borderlessButton).fixedSize()
    }
}

private struct Transport: View {
    let editor: Editor
    private var playback: Playback { editor.playback }

    var body: some View {
        GeometryReader { bounds in
            let compact = bounds.size.width < 660
            ZStack {
                HStack(spacing: compact ? 3 : 7) {
                    if !editor.preview {
                        IconButton("Toggle Timeline", "rectangle.bottomthird.inset.filled", selected: !editor.timelineVisible) {
                            editor.perform(.timeline)
                        }
                        Divider().frame(height: 14)
                        Menu {
                            Button("Split at Playhead") { editor.perform(.split) }.disabled(!editor.available(.split))
                            Toggle("Cut at Click", isOn: Binding(get: { editor.scissors }, set: { on in
                                editor.tool = nil
                                editor.scissors = on
                            }))
                        } label: { Image(systemName: "scissors") }
                        .menuStyle(.borderlessButton).fixedSize().help("Cut  C")
                        .foregroundStyle(editor.scissors ? Color.accentColor : Color.primary)
                        QualityMenu(editor: editor, compact: compact).padding(.leading, 3)
                    }
                    Spacer()
                    if editor.source.tracks.contains(where: { !$0.role.isVideo }) || editor.edit.mix.narrationFile != nil || editor.edit.mix.musicFile != nil {
                        IconButton(playback.muted ? "Unmute Preview" : "Mute Preview", playback.muted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                                   selected: playback.muted) { playback.toggleMute(editor.document) }
                    }
                    Menu {
                        ForEach([0.5, 1.0, 1.5, 2, 4, 8, 16], id: \.self) { rate in
                            Button(rate.formatted() + "×") { playback.play(Float(rate)) }
                        }
                        Divider()
                        Toggle("Loop Playback", isOn: Bindable(playback).loop)
                    } label: {
                        Text((playback.isPlaying ? playback.rate.formatted() : "1") + "×")
                    }
                    .menuStyle(.borderlessButton).fixedSize().help("Playback Speed")
                    IconButton("Toggle Preview", editor.preview ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                               shortcut: "⇧⌘↩") { editor.perform(.preview) }
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.primary.opacity(0.78))
                HStack(spacing: 8) {
                    TimeLabel(playback: playback)
                    IconButton("Go to Start", "backward.end.fill", shortcut: "⌘←") { editor.perform(.first) }
                    Button { playback.toggle() } label: {
                        Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .frame(width: 33, height: 33)
                            .background(.primary.opacity(0.1), in: Circle())
                    }
                    .buttonStyle(.plain).help("Play or Pause  Space")
                    .accessibilityLabel(playback.isPlaying ? "Pause" : "Play")
                    IconButton("Go to End", "forward.end.fill", shortcut: "⌘→") { editor.perform(.last) }
                    Text(playback.duration.label).foregroundStyle(.secondary).frame(minWidth: 72)
                }
                .font(.system(size: 12, weight: .medium)).monospacedDigit()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.horizontal, 14)
        .frame(height: 53)
    }
}

private struct TimeLabel: View {
    let playback: Playback

    var body: some View {
        Text(playback.position.label)
            .frame(minWidth: 72)
            .help("Minutes, seconds and hundredths of a second")
    }
}
