import AppBase
import AppKit
import AVFoundation
import SwiftUI

struct CaptureBar: View {
    let capture: Capture

    var body: some View {
        VStack(spacing: 0) {
            switch capture.phase {
            case .idle:
                EmptyView()
            case .choosing:
                if capture.needsAccess { permission }
                else if capture.target?.kind == .device { device }
                else { selection }
            case .countdown:
                VStack(spacing: 6) {
                    Text("\(capture.seconds)").font(.system(size: 46, weight: .semibold)).monospacedDigit()
                    Text("Esc to cancel").font(.caption).foregroundStyle(.secondary)
                }
            case .preparing, .finishing:
                HStack(spacing: 12) {
                    ProgressView().controlSize(.small)
                    Text(capture.phase == .preparing ? "Preparing…" : "Saving recording…")
                }
            case .recording, .paused:
                controls
            }
            if let message = capture.selectionNotice {
                Divider()
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.callout).lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18).frame(height: 43)
                    .help(message)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: capture.inputs.feeds[.camera]?.device.id) { capture.panel.syncCamera() }
        .onChange(of: capture.inputs.errors) {
            if let error = capture.inputs.errors.values.first { Toast.show(error) }
        }
    }

    private var selection: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                IconButton("Back", "chevron.left", shortcut: "Esc", action: capture.back)
                if let target = capture.target {
                    switch target.kind {
                    case .area:
                        RegionFields(region: Binding(get: { capture.target?.area ?? target.area }, set: capture.updateArea),
                                     saved: capture.studio.preferences)
                    case .window:
                        Button(action: capture.chooseWindow) {
                            Label(target.title, systemImage: "macwindow").lineLimit(1).truncationMode(.middle)
                        }
                        .buttonStyle(.plain)
                        .help("Choose a different window")
                    default:
                        Menu {
                            ForEach(NSScreen.screens, id: \.displayID) { monitor in
                                Button(monitor.localizedName) {
                                    capture.target = Target(kind: .display, screen: monitor, options: capture.options)
                                    capture.panel.showBar()
                                    capture.overlay.refresh()
                                }
                            }
                        } label: { Label(target.title, systemImage: "display") }
                        .font(.system(size: 14, weight: .medium))
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        Text("\(target.region.pixels(scale: target.scale).size.dimensions) px")
                            .foregroundStyle(.primary.opacity(0.68)).font(.callout)
                    }
                }
                Spacer(minLength: 0)
                recordButton
            }
            .padding(.leading, 9).padding(.trailing, 15)
            .frame(height: 56)
            Divider()
            bottomRow
                .padding(.horizontal, 15)
                .frame(height: 46)
        }
    }

    private var bottomRow: some View {
        let options = capture.options
        return HStack(spacing: 15) {
            InputMenu(capture: capture, kind: .camera)
            InputMenu(capture: capture, kind: .microphone)
            if capture.target?.kind != .device {
                Button {
                    capture.studio.preferences.options.systemAudio.toggle()
                } label: {
                    Label("System Audio", systemImage: options.systemAudio ? "speaker.wave.2" : "speaker.slash")
                }
                .buttonStyle(.plain)
                .foregroundStyle(options.systemAudio ? .primary : .secondary)
                .accessibilityValue(options.systemAudio ? "On" : "Off")
                .help(options.systemAudio ? "Turn off system audio" : "Record system audio")
            }
            Spacer(minLength: 4)
            countdown
            Divider().frame(height: 14)
            optionsMenu
        }
        .font(.system(size: 12))
        .lineLimit(1)
    }

    private var recordButton: some View {
        Button(action: capture.start) {
            HStack(spacing: 7) {
                Circle().fill(.red).frame(width: 10, height: 10)
                Text("Record").font(.system(size: 13, weight: .semibold))
                KeyboardHint(symbols: ["↩"])
            }
            .frame(height: 30)
            .padding(.horizontal, 7)
        }
        .buttonStyle(BarStyle(selected: true))
        .disabled(!capture.canStart)
        .help("Start Recording  ↩")
    }

    private var permission: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Allow screen recording", systemImage: "display.badge.checkmark").font(.headline)
            Text(capture.notice ?? "Allow access to record a display or area. You can still choose one window or import a video.")
                .font(.callout).foregroundStyle(.primary.opacity(0.8)).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Cancel", action: capture.back)
                Button("Choose Window…") { capture.choose(.window) }
                Button("Import Video…", action: capture.studio.importVideo)
                Spacer()
                Button("Check Again", action: capture.checkAccess)
                Button("Open System Settings", action: capture.requestAccess).buttonStyle(.borderedProminent)
            }
        }
        .padding(.horizontal, 22)
    }

    private var device: some View {
        VStack(spacing: 10) {
            HStack {
                IconButton("Back", "chevron.left", action: capture.back)
                InputMenu(capture: capture, kind: .device)
                IconButton("Refresh Devices", "arrow.clockwise", action: capture.inputs.refresh)
                Spacer()
                recordButton
            }
            ZStack {
                if let feed = capture.inputs.feeds[.device], capture.inputs.sizes[.device] != nil {
                    LiveVideo(feed: feed)
                } else if capture.inputs.feeds[.device] != nil || capture.inputs.pending[.device] != nil {
                    VStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("Waiting for the device screen").font(.headline)
                        Text("Unlock the device and confirm Trust on its screen.").foregroundStyle(.secondary)
                    }
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "ipad.and.iphone").font(.system(size: 32)).foregroundStyle(.secondary)
                        Text("Connect your iPhone or iPad").font(.headline)
                        Text(capture.inputs.errors[.device] ?? "Use a USB cable, unlock the device, then tap Trust. Refresh the list and select the device above.")
                            .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 325)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black.opacity(0.12), in: .rect(cornerRadius: 12))
            .clipShape(.rect(cornerRadius: 12))
            bottomRow
        }
        .padding(16)
    }

    private var controls: some View {
        let paused = capture.phase == .paused
        return HStack(spacing: 10) {
            HStack(spacing: 8) {
                Circle().fill(paused ? Color.orange : .red).frame(width: 8, height: 8)
                Text(capture.elapsed.clock).monospacedDigit().font(.system(size: 14, weight: .semibold))
            }
            .accessibilityLabel(paused ? "Paused" : "Recording")
            .accessibilityValue(capture.elapsed.clock)
            Divider().frame(height: 17).padding(.horizontal, 4)
            Button(action: capture.togglePause) {
                Label(paused ? "Resume" : "Pause", systemImage: paused ? "play.fill" : "pause.fill")
                    .fixedSize().frame(minWidth: 74, minHeight: 30)
            }
            .buttonStyle(BarStyle())
            .help(paused ? "Resume Recording" : "Pause Recording")
            Button(action: capture.flag) {
                Label("\(capture.flags)", systemImage: "flag")
                    .monospacedDigit().frame(minHeight: 30)
            }
            .buttonStyle(BarStyle()).disabled(paused)
            .accessibilityLabel("Add Flag").accessibilityValue("\(capture.flags)").help("Add Flag")
            Menu {
                Button("Speaker Notes", action: capture.studio.notes.toggle)
                if capture.inputs.feeds[.camera] != nil {
                    Button(capture.showCamera ? "Hide Camera Preview" : "Show Camera Preview") {
                        capture.showCamera.toggle()
                        capture.panel.syncCamera()
                    }
                }
                Button("Hide Recording Controls", action: capture.toggleControls)
                Divider()
                Button("Restart…") { capture.discard(restart: true) }
                Button("Cancel Recording…", role: .destructive) { capture.discard(restart: false) }
            } label: { Image(systemName: "ellipsis").frame(width: 26, height: 30) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Recording Options")
            Divider().frame(height: 17)
            Button { capture.stop() } label: {
                HStack(spacing: 7) {
                    Image(systemName: "stop.fill").foregroundStyle(.red).font(.system(size: 13, weight: .bold))
                    Text("Stop").fontWeight(.medium)
                }
                .frame(height: 30)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Stop Recording")
            .help("Stop Recording")
        }
        .font(.system(size: 13, weight: .medium))
        .lineLimit(1)
        .contextMenu { Button("Hide Recording Controls", action: capture.toggleControls) }
    }

    private var countdown: some View {
        @Bindable var prefs = capture.studio.preferences
        return Menu {
            CountdownPicker(value: $prefs.options.countdown)
        } label: {
            Label(prefs.options.countdown == 0 ? "Off" : "\(prefs.options.countdown)s", systemImage: "timer")
        }
        .menuStyle(.borderlessButton).fixedSize().help("Countdown")
    }

    private var optionsMenu: some View {
        @Bindable var prefs = capture.studio.preferences
        return Menu {
            Menu("Countdown") { CountdownPicker(value: $prefs.options.countdown) }
            Menu("After Recording") { DestinationPicker(value: $prefs.options.after) }
            Toggle("Create Zooms Automatically", isOn: $prefs.options.autoZoom)
            Toggle("Show Recording Controls", isOn: $prefs.options.showControls)
            Button("Speaker Notes", action: capture.studio.notes.toggle)
            Divider()
            Button("Create Project from Video…", action: capture.studio.importVideo)
            Button("Settings…") { capture.studio.settings.show() }
            Button("Quit Screen Recorder") { NSApp.terminate(nil) }
        } label: {
            Image(systemName: "ellipsis.circle").font(.system(size: 15)).frame(width: 22, height: 30)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("Recording Options").help("Recording Options")
    }
}

struct BarStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false
    var selected = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 5)
            .background(.primary.opacity(configuration.isPressed ? 0.15 : selected ? 0.11 : hovering ? 0.075 : 0),
                        in: .rect(cornerRadius: 8))
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1 : 0.42)
            .onHover { hovering = $0 }
    }
}

struct IconButton: View {
    let title: String
    let symbol: String
    let shortcut: String
    let selected: Bool
    let action: () -> Void

    init(_ title: String, _ symbol: String, shortcut: String = "", selected: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.shortcut = shortcut
        self.selected = selected
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .frame(width: 21, height: 30)
        }
        .buttonStyle(BarStyle(selected: selected))
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(shortcut.isEmpty ? title : "\(title)  \(shortcut)")
    }
}
