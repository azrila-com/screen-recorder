import AppBase
import AppKit
import AVFoundation
import SwiftUI

struct CaptureBar: View {
    let capture: Capture

    var body: some View {
        Group {
            switch capture.phase {
            case .idle:
                sourceBar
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
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: capture.inputs.feeds[.camera]?.device.id) { capture.panel.syncCamera() }
        .onChange(of: capture.inputs.errors) {
            if let error = capture.inputs.errors.values.first { Toast.show(error) }
        }
    }

    private var sourceBar: some View {
        GeometryReader { proxy in
            let compact = proxy.size.width < 820
            HStack(spacing: compact ? 3 : 6) {
                IconButton("Close Panel", "xmark", shortcut: "Esc", action: capture.close)
                separator
                ForEach([SourceKind.display, .window, .area, .device], id: \.self) { kind in
                    Button { capture.choose(kind) } label: {
                        HStack(spacing: 6) {
                            Image(systemName: kind.symbol).font(.system(size: 15, weight: .medium))
                            if !compact { Text(kind.rawValue) }
                        }
                        .frame(minWidth: 28, minHeight: 32)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(BarStyle())
                    .accessibilityLabel("Record \(kind.rawValue)")
                    .help("Record \(kind.rawValue)  \(capture.studio.shortcuts.bindings[kind.rawValue.lowercased()]?.label ?? "")")
                }
                separator
                if proxy.size.width < 640 {
                    inputsMenu
                } else {
                    InputMenu(capture: capture, kind: .camera)
                    InputMenu(capture: capture, kind: .microphone)
                    SystemAudio(preferences: capture.studio.preferences)
                }
                Spacer(minLength: 0)
                separator
                IconButton("Projects", "folder", shortcut: "⌘P") { capture.studio.projects.show() }
                optionsMenu
            }
            .lineLimit(1)
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 13)
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
    }

    private var separator: some View { Divider().frame(height: 22).padding(.horizontal, 3) }

    private var selection: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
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
                        .fixedSize()
                        Text("\(target.region.pixels(scale: target.scale).size.dimensions) px")
                            .foregroundStyle(.secondary).font(.callout)
                    }
                }
                Spacer(minLength: 0)
                recordButton
            }
            bottomRow
        }
        .padding(.horizontal, 16)
    }

    private var bottomRow: some View {
        HStack(spacing: 10) {
            InputMenu(capture: capture, kind: .camera)
            InputMenu(capture: capture, kind: .microphone)
            if capture.target?.kind != .device { SystemAudio(preferences: capture.studio.preferences) }
            Spacer(minLength: 2)
            if let notice = capture.notice {
                Text(notice).foregroundStyle(.orange).lineLimit(2).help(notice)
            } else if capture.target?.kind == .window {
                Text(capture.target?.window == nil ? "Select a window" : "One window selected").foregroundStyle(.secondary)
            }
            countdown
            optionsMenu
        }
        .font(.callout)
        .lineLimit(1)
    }

    private var recordButton: some View {
        Button { capture.start() } label: {
            Label("Start Recording", systemImage: "record.circle")
                .fontWeight(.semibold)
                .padding(.horizontal, 4)
        }
        .buttonStyle(.borderedProminent)
        .tint(.red)
        .controlSize(.large)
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
        return HStack(spacing: 6) {
            Circle().fill(paused ? Color.orange : .red).frame(width: 8, height: 8)
            Text(capture.elapsed.clock).monospacedDigit().fontWeight(.medium).frame(minWidth: 45)
            separator
            IconButton(paused ? "Resume" : "Pause", paused ? "play.fill" : "pause.fill", action: capture.togglePause)
            IconButton("Add Flag", "flag", action: capture.flag).disabled(paused).accessibilityValue("\(capture.flags)")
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
            Button { capture.stop() } label: {
                Image(systemName: "stop.fill").font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white).frame(width: 32, height: 32)
                    .background(.red, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Stop Recording")
            .help("Stop Recording")
        }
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

    private var inputsMenu: some View {
        Menu {
            InputMenu(capture: capture, kind: .camera)
            InputMenu(capture: capture, kind: .microphone)
            SystemAudio(preferences: capture.studio.preferences)
        } label: { Label("Inputs", systemImage: "waveform") }
        .menuStyle(.borderlessButton).fixedSize()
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
            Image(systemName: "gearshape").font(.system(size: 15)).frame(width: 26, height: 30)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("Recording Options").help("Recording Options")
    }
}

struct BarStyle: ButtonStyle {
    @State private var hovering = false
    var selected = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 5)
            .background(.primary.opacity(configuration.isPressed ? 0.15 : selected ? 0.11 : hovering ? 0.075 : 0),
                        in: .rect(cornerRadius: 8))
            .contentShape(Rectangle())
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
