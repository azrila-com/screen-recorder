import AppBase
import AppKit
import AVFoundation
import SwiftUI

struct InputMenu: View {
    let capture: Capture
    let kind: Device.Kind

    private var selected: Device? {
        switch kind {
        case .camera: capture.options.camera
        case .microphone: capture.options.microphone
        case .device: capture.target?.device
        }
    }

    private var symbol: String {
        if capture.inputs.errors[kind] != nil { return "exclamationmark.triangle" }
        switch kind {
        case .camera: return selected == nil ? "video.slash" : "video.fill"
        case .microphone: return selected == nil ? "mic.slash" : "mic.fill"
        case .device: return "iphone"
        }
    }

    var body: some View {
        let inputs = capture.inputs
        Menu {
            if kind != .device {
                Button {
                    capture.select(nil, for: kind)
                } label: {
                    if selected == nil { Label("Off", systemImage: "checkmark") }
                    else { Text("Off") }
                }
                Divider()
            }
            if let error = inputs.errors[kind] {
                Text(error)
                Button("Open System Settings") { privacy(kind.privacy) }
                Divider()
            }
            let devices = inputs.choices[kind] ?? []
            if devices.isEmpty { Text("No \(kind.rawValue.lowercased()) available") }
            ForEach(devices) { device in
                Button {
                    capture.select(device, for: kind)
                } label: {
                    if selected?.id == device.id { Label(device.name, systemImage: "checkmark") }
                    else { Text(device.name) }
                }
            }
            if let size = inputs.sizes[kind] { Text("\(size.dimensions) px") }
            if kind == .camera, selected != nil {
                Button(capture.showCamera ? "Hide Camera Preview" : "Show Camera Preview") {
                    capture.showCamera.toggle()
                    capture.panel.syncCamera()
                }
            }
            Divider()
            Button("Refresh Devices", action: inputs.refresh)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 14))
                    .foregroundStyle(inputs.errors[kind] != nil ? Color.orange : selected == nil ? .secondary : .primary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(inputs.pending[kind] != nil ? "Starting…" : selected?.name ?? offLabel)
                        .lineLimit(1).truncationMode(.tail)
                    if kind == .microphone, selected != nil {
                        Meter(level: inputs.level)
                    }
                }
            }
            .frame(maxWidth: kind == .device ? 210 : 120, minHeight: 28)
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: kind == .device ? 220 : 122)
        .accessibilityLabel("\(kind.rawValue), \(selected?.name ?? "off")")
        .help(inputs.errors[kind] ?? selected?.name ?? "Select \(kind.rawValue)")
    }

    private var offLabel: String {
        switch kind {
        case .camera: "No camera"
        case .microphone: "No mic"
        case .device: "Select Device"
        }
    }
}

struct Meter: View {
    var level: Float
    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.secondary.opacity(0.25))
                Capsule().fill(level > 0.92 ? Color.orange : .green).frame(width: proxy.size.width * CGFloat(level))
            }
        }
        .frame(height: 3)
        .accessibilityLabel("Microphone Level")
        .accessibilityValue("\(Int(level * 100)) percent")
    }
}

struct SystemAudio: View {
    @Bindable var preferences: Preferences
    var body: some View {
        let active = preferences.options.systemAudio
        Button {
            preferences.options.systemAudio.toggle()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: active ? "speaker.wave.2.fill" : "speaker.slash")
                    .foregroundStyle(active ? Color.primary : .secondary)
                    .font(.system(size: 14))
                Text(active ? "System audio" : "No system audio").fixedSize()
            }
            .frame(minHeight: 30)
        }
        .buttonStyle(BarStyle(selected: active))
        .accessibilityLabel("Record System Audio")
        .accessibilityValue(active ? "On" : "Off")
        .help(active ? "Turn off system audio" : "Record audio from other apps")
    }
}

struct CountdownPicker: View {
    @Binding var value: Int
    var body: some View {
        Picker("Countdown", selection: $value) {
            Text("Off").tag(0)
            ForEach([3, 5, 10], id: \.self) { Text("\($0) seconds") }
        }
        .pickerStyle(.inline)
    }
}

struct DestinationPicker: View {
    @Binding var value: Destination
    var body: some View {
        Picker("After Recording", selection: $value) {
            ForEach(Destination.allCases, id: \.self) { Text($0.rawValue) }
        }
        .pickerStyle(.inline)
    }
}
