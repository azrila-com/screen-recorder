import AppBase
import AppKit
import SwiftUI

extension Color {
    static let workspace = Color(red: 0.075, green: 0.076, blue: 0.085)
    static let panel = Color(red: 0.112, green: 0.114, blue: 0.125)
    static let lilac = Color(red: 0.66, green: 0.65, blue: 1)
    static let action = Color(red: 0.39, green: 0.37, blue: 0.88)
}

struct EditorView: View {
    @Bindable var editor: Editor

    var body: some View {
        VStack(spacing: 0) {
            if !editor.preview {
                EditorHeader(editor: editor)
                Divider()
            }
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    if !editor.preview { CanvasHeader(editor: editor) }
                    PreviewCanvas(editor: editor)
                    Transport(editor: editor)
                }
                .background(Color.workspace)
                if !editor.preview, editor.inspectorVisible {
                    Divider()
                    Inspector(editor: editor).frame(width: 318)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if !editor.preview, editor.timelineVisible {
                Divider()
                TimelineView(editor: editor)
            }
        }
        .background(Color.panel)
        .tint(.lilac)
        .preferredColorScheme(.dark)
        .sheet(item: $editor.sheet) { sheet in
            switch sheet {
            case .export: ExportSheet(editor: editor)
            case .crop: CropSheet(editor: editor)
            case .review: ReviewSheet(editor: editor, review: editor.review)
            case .voiceover: VoiceoverSheet(editor: editor, start: editor.playback.position)
            }
        }
        .frame(minWidth: 868, minHeight: 570)
    }
}

private struct EditorHeader: View {
    let editor: Editor

    var body: some View {
        HStack(spacing: 6) {
            Menu {
                Button("Rename…") { editor.owner?.rename() }.disabled(editor.exporter.isBusy)
                Button("Save As…") { editor.owner?.saveAs() }
                Button("Show Project in Finder") { reveal(editor.document.url) }
                Button("Projects…") { Studio.shared.projects.show() }
                Divider()
                Button("Move to Trash…", role: .destructive) { editor.owner?.remove() }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "folder").foregroundStyle(.secondary)
                    Text(editor.name).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(.tertiary)
                }
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden)
            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 340, alignment: .leading)
            .help("Project Options")
            Spacer(minLength: 5)
            if let progress = editor.review.progress {
                Button {
                    editor.sheet = .review
                } label: {
                    Label(progress == 0 ? "Preparing scan…" : progress.formatted(.percent), systemImage: "checkmark.shield")
                }
                .buttonStyle(.plain).font(.callout).monospacedDigit()
            }
            if let progress = editor.speech.progress {
                Button { editor.inspect(.captions) } label: {
                    Label(progress == 0 ? "Transcribing…" : progress.formatted(.percent), systemImage: "captions.bubble")
                }
                .buttonStyle(.plain).font(.callout).monospacedDigit()
            }
            if editor.exporter.isBusy {
                ExportProgress(exporter: editor.exporter)
            } else {
                if let last = editor.exporter.lastFile {
                    IconButton("Show \(last.lastPathComponent) in Finder", "folder.badge.checkmark") { reveal(last) }
                }
                IconButton("Search Commands", "command", shortcut: "⌘/") { editor.perform(.commands) }
                hairline
                IconButton("Undo", "arrow.uturn.backward", shortcut: "⌘Z") { editor.undo() }.disabled(!editor.canUndo)
                IconButton("Redo", "arrow.uturn.forward", shortcut: "⇧⌘Z") { editor.redo() }.disabled(!editor.canRedo)
                PresetMenu(editor: editor)
                hairline
                QuickMenu(editor: editor)
                Button {
                    editor.perform(.export)
                } label: {
                    Text("Export").fontWeight(.semibold).frame(minWidth: 60)
                }
                .buttonStyle(.borderedProminent).tint(.action).controlSize(.large).help("Export…  ⇧⌘E")
            }
        }
        .padding(.leading, 88).padding(.trailing, 14)
        .frame(height: 54)
        .background { Color.clear.contentShape(Rectangle()).gesture(WindowDragGesture()) }
    }

    private var hairline: some View { Divider().frame(height: 16).padding(.horizontal, 3) }
}

private struct PresetMenu: View {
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

private struct QuickMenu: View {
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

private struct CanvasHeader: View {
    @Bindable var editor: Editor

    var body: some View {
        HStack(spacing: 12) {
            Menu {
                Picker("Aspect Ratio", selection: editor.binding(\.look.aspect)) {
                    ForEach(Aspect.allCases, id: \.self) { aspect in Text(aspect.rawValue) }
                }
            } label: { Label(editor.edit.look.aspect.rawValue, systemImage: "aspectratio") }
            .menuStyle(.borderlessButton).fixedSize()
            Button("Crop", systemImage: "crop") { editor.perform(.crop) }
                .buttonStyle(.plain)
                .foregroundStyle(editor.edit.crop == .unit ? Color.secondary : Color.lilac)
            Spacer()
            QualityMenu(editor: editor)
            Divider().frame(height: 14)
            HStack(spacing: 3) {
                IconButton("Zoom Out", "minus") { editor.viewScale = max(0.25, editor.viewScale / 1.25) }
                    .disabled(editor.viewScale <= 0.25)
                Button(editor.viewScale == 1 ? "Fit" : editor.viewScale.formatted(.percent.precision(.fractionLength(0)))) {
                    editor.viewScale = 1
                }
                .monospacedDigit().buttonStyle(.plain).frame(minWidth: 32).help("Fit to Window")
                IconButton("Zoom In", "plus") { editor.viewScale = min(4, editor.viewScale * 1.25) }
                    .disabled(editor.viewScale >= 4)
            }
            IconButton("Toggle Inspector", "sidebar.right", selected: editor.inspectorVisible) { editor.perform(.inspector) }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16)
        .frame(height: 46)
    }
}

private struct QualityMenu: View {
    let editor: Editor
    private var playback: Playback { editor.playback }

    var body: some View {
        Menu {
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
            Text("\(playback.previewSize / playback.quality)p")
        }
        .monospacedDigit().help("Preview Quality").menuStyle(.borderlessButton).fixedSize()
    }
}

private struct Transport: View {
    let editor: Editor
    private var playback: Playback { editor.playback }

    var body: some View {
        HStack(spacing: 6) {
            if !editor.preview {
                IconButton("Cut at Click", "scissors", shortcut: "⌥", selected: editor.scissors) {
                    editor.tool = nil
                    editor.scissors.toggle()
                }
                IconButton("Toggle Timeline", "rectangle.bottomthird.inset.filled", selected: !editor.timelineVisible) {
                    editor.perform(.timeline)
                }
            }
            Spacer(minLength: 3)
            TimeLabel(playback: playback)
            IconButton("Go to Start", "backward.end.fill", shortcut: "⌘←") { editor.perform(.first) }
            Button { playback.toggle() } label: {
                Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 33, height: 33)
                    .background(.white.opacity(0.1), in: Circle())
            }
            .buttonStyle(.plain).help("Play or Pause  Space")
            .accessibilityLabel(playback.isPlaying ? "Pause" : "Play")
            IconButton("Go to End", "forward.end.fill", shortcut: "⌘→") { editor.perform(.last) }
            Text(playback.duration.label).font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary).frame(minWidth: 67)
            Spacer(minLength: 3)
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
        .padding(.horizontal, 15)
        .frame(height: 54)
        .foregroundStyle(.white.opacity(0.9))
    }
}

private struct TimeLabel: View {
    let playback: Playback

    var body: some View {
        Text(playback.position.label)
            .font(.system(size: 12, weight: .medium, design: .monospaced))
            .frame(minWidth: 67)
            .help("Minutes, seconds and frames at 60 fps")
    }
}
