import AppBase
import AppKit
import ImageIO
import SwiftUI

struct RecordingOptions: View {
    let capture: Capture
    let kind: SourceKind
    private var options: Options { capture.options }

    var body: some View {
        @Bindable var prefs = capture.studio.preferences
        VStack(alignment: .leading, spacing: 0) {
            heading("Inputs")
            device(.camera, options.camera, "video")
            device(.microphone, options.microphone, "mic")
            if kind != .device {
                toggle("System Audio", "speaker.wave.2", $prefs.options.systemAudio)
            }
            Divider().padding(.vertical, 10)
            heading("Recording")
            row("Countdown", "timer") {
                Menu {
                    CountdownPicker(value: $prefs.options.countdown)
                } label: {
                    value(options.countdown == 0 ? "Off" : "\(options.countdown) seconds")
                }
            }
            toggle("Automatic Zoom", "plus.magnifyingglass", $prefs.options.autoZoom)
            toggle("Show Controls", "switch.2", $prefs.options.showControls)
            row("After Recording", "arrow.right.circle") {
                Menu {
                    DestinationPicker(value: $prefs.options.after)
                } label: { value(options.after.rawValue) }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 23)
        .padding(.top, 8)
        .onChange(of: capture.inputs.feeds[.camera]?.device.id) { capture.panel.syncCamera() }
        .font(.system(size: 13))
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .buttonStyle(.plain)
        .toggleStyle(.switch)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func heading(_ text: String) -> some View {
        Text(text).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
            .frame(height: 28)
    }

    private func row<V: View>(_ label: String, _ symbol: String, @ViewBuilder accessory: () -> V) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 14)).foregroundStyle(.secondary).frame(width: 20)
            Text(label).fixedSize()
            Spacer(minLength: 6)
            accessory().accessibilityLabel(label)
        }
        .frame(height: 39)
        .lineLimit(1)
    }

    private func toggle(_ title: String, _ symbol: String, _ binding: Binding<Bool>) -> some View {
        row(title, symbol) {
            Toggle(title, isOn: binding).labelsHidden().controlSize(.small).tint(.accentColor)
        }
    }

    private func value(_ title: String) -> some View {
        Text(title).lineLimit(1).truncationMode(.middle)
            .foregroundStyle(title == "Off" ? .secondary : .primary)
    }

    private func device(_ kind: Device.Kind, _ chosen: Device?, _ symbol: String) -> some View {
        let inputs = capture.inputs
        return row(kind.rawValue, symbol) {
            if chosen != nil, kind == .microphone, inputs.feeds[kind] != nil {
                InputLevel(inputs: inputs).frame(width: 40)
            }
            Menu {
                InputMenu(capture: capture, kind: kind).choices
            } label: {
                value(inputs.errors[kind] != nil ? "Check access" : inputs.pending[kind] != nil ? "Starting…" : chosen?.name ?? "Off")
            }
            .help(inputs.errors[kind] ?? chosen?.name ?? "Select \(kind.rawValue)")
        }
    }
}

struct RecordingDetails: View {
    let project: Summary
    let unsaved: Bool
    @State private var size: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ProjectPoster(url: project.url, available: !project.missing && !unsaved)
                .accessibilityLabel(project.name)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 6)
                .padding(.top, 4)
                .padding(.bottom, 12)
            Text("Information").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                .frame(height: 28).padding(.leading, 8)
            if project.missing { info("Status", "Project not found", true) }
            else if project.recoverable { info("Status", "Recording interrupted", true) }
            else {
                info("Source", project.kind == .video ? "Imported video" : project.kind?.rawValue ?? "Recording", true)
                info("Duration", project.duration?.clock ?? "—", false)
            }
            if !project.missing { info("Size", size ?? "—", true) }
            if let date = project.date {
                info("Modified", date.formatted(date: .abbreviated, time: .shortened), false)
            }
        }
        .padding(16)
        .task(id: project.date) {
            guard !project.missing else { return }
            let bytes = await project.mediaSize()
            guard !Task.isCancelled else { return }
            size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        }
    }

    private func info(_ label: String, _ value: String, _ alternate: Bool) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value)
        }
        .font(.system(size: 12))
        .padding(.horizontal, 8).frame(height: 26)
        .background(.primary.opacity(alternate ? 0.045 : 0), in: .rect(cornerRadius: 6))
    }
}

struct ProjectPoster: View {
    let url: URL
    let available: Bool
    @State private var poster: CGImage?

    var body: some View {
        ZStack {
            if available, let poster {
                Image(decorative: poster, scale: 2).resizable().scaledToFit().clipShape(.rect(cornerRadius: 7))
            } else {
                Image(systemName: "film").font(.title).foregroundStyle(.secondary)
            }
        }
        .task(id: available ? url : nil) {
            poster = nil
            guard available, let image = await Self.read(url.poster), !Task.isCancelled else { return }
            poster = image
        }
    }

    @concurrent private static func read(_ url: URL) async -> CGImage? {
        guard !Task.isCancelled, let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 900,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
