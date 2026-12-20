import AppBase
import SwiftUI

struct QuickPreview: View {
    let editor: Editor
    private var playback: Playback { editor.playback }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                IconButton("Close Preview", "xmark.circle", shortcut: "Esc") { editor.owner?.window.performClose(nil) }
                    .foregroundStyle(.secondary)
                Text(editor.name).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                Spacer()
                if let url = editor.exporter.lastFile {
                    Button("Show in Finder") { reveal(url) }.buttonStyle(.link)
                } else {
                    Button { Studio.shared.settings.show(3) } label: {
                        HStack(spacing: 6) {
                            Text(Preferences.shared.options.quick.label)
                            Image(systemName: "chevron.down").font(.caption2)
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.callout).foregroundStyle(.secondary)
                    .help("Quick Export Settings")
                }
            }
            .padding(.leading, 7)
            .padding(.trailing, 17)
            .frame(height: 44)
            .background { Color.clear.contentShape(Rectangle()).gesture(WindowDragGesture()) }
            ZStack {
                Color.black
                PlayerSurface(playback: playback)
                if !playback.ready { ProgressView().controlSize(.small).tint(.white) }
                if let failure = playback.failure {
                    Text(failure).foregroundStyle(.white).padding().background(.black.opacity(0.7))
                }
            }
            .clipShape(.rect(cornerRadius: 9))
            .contentShape(Rectangle())
            .onTapGesture { playback.toggle() }
            .padding(.horizontal, 14)
            .frame(height: 216)
            QuickProgress(playback: playback)
            Divider()
            HStack(spacing: 17) {
                if editor.exporter.isBusy {
                    ExportProgress(exporter: editor.exporter)
                } else {
                    Button("Save…", systemImage: "arrow.down.to.line") { editor.perform(.file) }
                    Button("Copy", systemImage: "doc.on.doc") { editor.perform(.clipboard) }
                    Button("Share", systemImage: "square.and.arrow.up") { editor.perform(.share) }
                    Spacer()
                    Divider().frame(height: 15)
                    Button { editor.owner?.showEditor() } label: {
                        HStack(spacing: 7) {
                            Text("Edit")
                            KeyboardHint(symbols: ["↩"])
                        }
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
            .frame(height: 43)
            .padding(.horizontal, 18)
            .buttonStyle(.plain)
            .font(.system(size: 12, weight: .medium))
            .frame(maxWidth: .infinity)
        }
    }
}

private struct QuickProgress: View {
    let playback: Playback
    @State private var resume = false

    var body: some View {
        HStack(spacing: 12) {
            Button(action: playback.toggle) {
                Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                    .frame(width: 18, height: 25)
            }
            .buttonStyle(.plain)
            .help("Play or pause  Space")
            .accessibilityLabel(playback.isPlaying ? "Pause" : "Play")
            Text(playback.position.clock)
            Slider(value: Binding(get: { playback.position.seconds }, set: { playback.seek(.seconds($0)) }),
                   in: 0...max(0.01, playback.duration.seconds), onEditingChanged: { active in
                if active {
                    resume = playback.isPlaying
                    playback.pause()
                } else if resume {
                    playback.toggle()
                }
            })
            .controlSize(.small)
            .accessibilityLabel("Recording Position")
            Text(playback.duration.clock).foregroundStyle(.secondary)
        }
        .font(.system(size: 12, weight: .medium)).monospacedDigit()
        .padding(.horizontal, 18)
        .frame(height: 41)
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
                ProjectPoster(url: editor.document.url, available: !editor.dirty)
                    .frame(width: 84, height: 48).clipShape(.rect(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 4) {
                    Text("Export \(editor.name)").font(.system(size: 15, weight: .semibold))
                        .lineLimit(1).truncationMode(.middle)
                    HStack(spacing: 9) {
                        Text(size.dimensions + " px")
                        Divider().frame(height: 11)
                        Text(editor.timeline.duration.clock).monospacedDigit()
                    }
                    .font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 20).frame(height: 83)
            Divider()
            Form {
                Section {
                    Picker("Destination", selection: $destination) {
                        Text("File").tag(EditorAction.file)
                        Text("Clipboard").tag(EditorAction.clipboard)
                        Text("Share").tag(EditorAction.share)
                    }
                    .pickerStyle(.segmented)
                    ProfileFields(profile: $editor.profile)
                    if editor.profile.format == .mp4 && destination == .file {
                        Toggle("Export both H.264 and HEVC", isOn: $both)
                    }
                    if editor.profile.format == .gif { Text("GIF exports are silent.").foregroundStyle(.secondary) }
                }
            }
            .formStyle(.grouped)
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: editor.profile.format == .mp4 && destination == .file ? 312 : 272)
            Divider()
            HStack(spacing: 10) {
                Label(dual ? "\(estimate(.h264)) + \(estimate(.hevc))" : "About \(estimate(editor.profile.codec))",
                      systemImage: "doc")
                    .font(.callout).foregroundStyle(.secondary)
                    .help("Estimated file size")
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
            .padding(.horizontal, 20).frame(height: 58)
        }
        .frame(width: 432)
    }

    private func estimate(_ codec: Profile.Codec) -> String {
        var profile = editor.profile
        profile.codec = codec
        return ByteCountFormatter.string(fromByteCount: profile.bytes(size, duration: editor.timeline.duration), countStyle: .file)
    }
}
