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

    @ViewBuilder var choices: some View {
        let inputs = capture.inputs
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
    }

    var body: some View {
        let inputs = capture.inputs
        let error = inputs.errors[kind]
        let fallback = kind == .device ? "Select Device" : kind.rawValue
        Menu { choices } label: {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                VStack(alignment: .leading, spacing: 2) {
                    Text(inputs.pending[kind] != nil ? "Starting…" : selected?.name ?? fallback)
                        .lineLimit(1).truncationMode(.middle)
                    if kind == .microphone, selected != nil {
                        InputLevel(inputs: inputs)
                    }
                }
            }
        }
        .menuStyle(.borderlessButton)
        .foregroundStyle(error != nil ? Color.orange : selected == nil && kind != .device ? Color.secondary : Color.primary)
        .fixedSize(horizontal: selected == nil, vertical: true)
        .frame(maxWidth: kind == .device ? 220 : selected == nil ? nil : 152, alignment: .leading)
        .accessibilityLabel("\(kind.rawValue), \(selected?.name ?? "Off")")
        .help(error ?? selected?.name ?? "Select \(kind.rawValue)")
    }
}

struct InputLevel: View {
    let inputs: Inputs

    var body: some View { Meter(level: inputs.level) }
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
