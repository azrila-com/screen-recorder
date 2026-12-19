import AppBase
import SwiftUI

struct QuickPreview: View {
    let editor: Editor
    private var playback: Playback { editor.playback }
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black
                PlayerSurface(playback: playback)
                if !playback.ready { ProgressView().controlSize(.small) }
                if let failure = playback.failure { Text(failure).padding().background(.black.opacity(0.7)) }
                if hovering || !playback.isPlaying {
                    Button(action: playback.toggle) {
                        Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                            .font(.title3).frame(width: 40, height: 40)
                    }
                    .buttonStyle(.plain)
                    .glassEffect()
                    .accessibilityLabel(playback.isPlaying ? "Pause" : "Play")
                }
            }
            .overlay(alignment: .topTrailing) {
                Button { editor.owner?.window.performClose(nil) } label: {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).frame(width: 23, height: 23)
                }
                .buttonStyle(.plain).glassEffect().padding(9).help("Close Preview")
            }
            .overlay(alignment: .bottom) { QuickProgress(playback: playback) }
            .onHover { hovering = $0 }
            .frame(height: 211)
            VStack(spacing: 9) {
                if editor.exporter.isBusy {
                    ExportProgress(exporter: editor.exporter).frame(height: 28)
                } else {
                    HStack(spacing: 9) {
                        Button("Save…") { editor.perform(.file) }
                        Button("Copy") { editor.perform(.clipboard) }
                        Button("Share") { editor.perform(.share) }
                        Spacer()
                        Button("Edit") { editor.owner?.showEditor() }.buttonStyle(.borderedProminent)
                    }
                    .controlSize(.large)
                }
                HStack {
                    Button {
                        Studio.shared.settings.show(3)
                    } label: {
                        HStack {
                            Text(Preferences.shared.options.quick.label)
                            Image(systemName: "chevron.down").font(.caption2)
                        }
                    }
                    .buttonStyle(.plain)
                    Spacer()
                    if let url = editor.exporter.lastFile {
                        Button("Show in Finder") { reveal(url) }.buttonStyle(.link)
                    } else {
                        Text(editor.timeline.duration.clock).monospacedDigit()
                    }
                }
                .font(.callout).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 15).frame(maxHeight: .infinity)
        }
        .preferredColorScheme(.dark)
    }
}

private struct QuickProgress: View {
    let playback: Playback

    var body: some View {
        GeometryReader { proxy in
            Rectangle().fill(.white.opacity(0.15))
                .overlay(alignment: .leading) {
                    Rectangle().fill(.white)
                        .frame(width: proxy.size.width * Double(playback.position) / Double(max(1, playback.duration)))
                }
        }
        .frame(height: 2)
    }
}

struct ExportProgress: View {
    let exporter: Exporter

    var body: some View {
        HStack(spacing: 9) {
            Text(exporter.status).lineLimit(1)
            ProgressView(value: exporter.progress).progressViewStyle(.linear).frame(maxWidth: 100)
            Text(exporter.progress, format: .percent.precision(.fractionLength(0))).monospacedDigit()
            IconButton("Cancel Export", "xmark.circle", action: exporter.cancel)
        }
        .font(.callout)
    }
}

struct ExportSheet: View {
    @Bindable var editor: Editor
    @State private var destination = EditorAction.file
    @State private var both = false
    private var size: CGSize { editor.edit.outputSize(for: editor.source.size, shortSide: editor.profile.shortSide) }
    private var dual: Bool { both && editor.profile.format == .mp4 && destination == .file }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "square.and.arrow.up").font(.title2).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Export").font(.title3.weight(.semibold))
                    Text(editor.name).foregroundStyle(.secondary).lineLimit(1)
                }
            }.padding(20)
            Form {
                Section {
                    ProfileFields(profile: $editor.profile)
                    if editor.profile.format == .mp4 && destination == .file {
                        Toggle("Export both H.264 and HEVC", isOn: $both)
                    }
                }
                Section {
                    Picker("Destination", selection: $destination) {
                        Text("File").tag(EditorAction.file)
                        Text("Clipboard").tag(EditorAction.clipboard)
                        Text("Share").tag(EditorAction.share)
                    }
                    LabeledContent("Output", value: "\(size.dimensions) px  ·  \(editor.timeline.duration.label)")
                    if dual {
                        LabeledContent("Estimated size", value: "\(estimate(.h264)) + \(estimate(.hevc))")
                    } else {
                        LabeledContent("Estimated size", value: estimate(editor.profile.codec))
                    }
                    if editor.profile.format == .gif { Text("GIF exports are silent.").foregroundStyle(.secondary) }
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Spacer()
                Button("Cancel") { editor.sheet = nil }.keyboardShortcut(.cancelAction)
                Button(dual ? "Export Both…" : destination == .file ? "Export to File…" : destination == .share ? "Export and Share…" : "Copy to Clipboard") {
                    editor.sheet = nil
                    Task { @MainActor in
                        await Task.yield()
                        editor.exporter.movie(editor, to: destination, profile: editor.profile, both: dual)
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(18)
        }
        .frame(width: 442, height: 540)
    }

    private func estimate(_ codec: Profile.Codec) -> String {
        var profile = editor.profile
        profile.codec = codec
        return ByteCountFormatter.string(fromByteCount: profile.bytes(size, duration: editor.timeline.duration), countStyle: .file)
    }
}
