import AppBase
import AppKit
import AVFoundation
import CoreImage
import SwiftUI
import UniformTypeIdentifiers

struct Inspector: View {
    let editor: Editor
    private var title: String {
        if let effect = editor.selectedEffect { return effect.kind.rawValue }
        return editor.selectedClip != nil ? "Clip" : editor.section.rawValue
    }

    var body: some View {
        HStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 5) {
                    ForEach(SectionID.allCases) { item in
                        let unavailable = editor.unavailable(item)
                        let active = editor.section == item && editor.selection == nil
                        IconButton(item.rawValue, item.symbol, selected: active) { editor.inspect(item) }
                            .foregroundStyle(active ? Color.lilac : Color.secondary)
                            .disabled(unavailable != nil)
                            .opacity(unavailable == nil ? 1 : 0.38)
                            .help(unavailable ?? "\(item.rawValue)  ⌘\(item.number)")
                    }
                }
                .padding(.vertical, 12).frame(width: 49)
            }
            .scrollIndicators(.hidden)
            .frame(width: 49)
            .background(.black.opacity(0.09))
            Divider()
            VStack(spacing: 0) {
                HStack {
                    Text(title).font(.system(size: 14, weight: .semibold))
                    Spacer()
                    if editor.selection != nil {
                        IconButton("Deselect", "xmark", shortcut: "Esc") { editor.select(nil) }
                    }
                }
                .padding(.horizontal, 16).frame(height: 47)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let clip = editor.selectedClip { ClipControls(editor: editor, clip: clip) }
                        else if let effect = editor.selectedEffect { EffectControls(editor: editor, effect: effect) }
                        else {
                            switch editor.section {
                            case .general: GeneralControls(editor: editor)
                            case .cursor: cursor
                            case .camera: camera
                            case .layout: layout
                            case .audio: AudioControls(editor: editor)
                            case .captions, .transcript: CaptionControls(editor: editor, editing: editor.section == .transcript)
                            case .shortcuts: shortcuts
                            case .animations: motion
                            }
                        }
                    }
                    .font(.system(size: 12))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .controlSize(.small)
                    .toggleStyle(.switch)
                    .padding(16)
                }
                .id(editor.selection?.uuidString ?? editor.section.rawValue)
            }
        }
    }

    private var cursor: some View {
        Group {
            Toggle("Show cursor", isOn: editor.binding(\.look.cursorVisible))
            Toggle("Use a dot", isOn: editor.binding(\.look.cursorDot))
            Adjust("Size", editor.binding(\.look.cursorSize), 12...128, 48, suffix: " px")
            Picker("Movement", selection: editor.binding(\.look.cursorMotion)) {
                ForEach(Look.Motion.allCases, id: \.self) { Text($0.rawValue) }
            }
            Adjust("Hide when still", editor.binding(\.look.cursorIdle), 0...8, 0, suffix: " s")
            Divider()
            Toggle("Click ripple", isOn: editor.binding(\.look.ripple))
            ColorPicker("Click color", selection: editor.binding(\.look.clickColor).color, supportsOpacity: false)
        }
        .environment(editor)
    }

    private var layout: some View {
        Group {
            Picker("Default", selection: editor.binding(\.look.cameraLayout)) {
                ForEach(CameraLayout.allCases, id: \.self) { Text($0.rawValue) }
            }
            Button("Add Layout at Playhead", systemImage: "plus") { editor.add(.layout) }
            Text("Drag the edges of a layout in the timeline to change how long it stays on screen.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var camera: some View {
        Group {
            Toggle("Mirror camera", isOn: editor.binding(\.look.cameraMirror))
            Picker("Position", selection: editor.binding(\.look.cameraCorner)) {
                ForEach(Look.Corner.allCases, id: \.self) { Text($0.rawValue) }
            }
            Adjust("Size", editor.binding(\.look.cameraSize), 0.1...0.55, 0.23)
            Adjust("Roundness", editor.binding(\.look.cameraRoundness), 0...1, 1)
            Adjust("Size during zoom", editor.binding(\.look.cameraZoomScale), 0.25...1, 0.8)
            Divider()
            Adjust("Camera delay", Binding(get: { editor.edit.cameraDelay.seconds * 1000 },
                                           set: { ms in editor.change { $0.cameraDelay = .seconds(ms / 1000) } }),
                   -2000...2000, 0, suffix: " ms")
        }.environment(editor)
    }

    private var shortcuts: some View {
        Group {
            Toggle("Show shortcuts", isOn: editor.binding(\.look.shortcutsVisible))
            Adjust("Key size", editor.binding(\.look.shortcutSize), 0.02...0.12, 0.045)
            Divider()
            LazyVStack(spacing: 12) {
                ForEach(editor.document.events.keys, id: \.time) { event in
                    if let time = editor.timeline.output(at: event.time) {
                        HStack {
                            Button(time.label) { editor.playback.pause(); editor.playback.seek(time) }
                                .buttonStyle(.link).monospacedDigit()
                            Spacer()
                            Toggle(event.keys, isOn: Binding(get: { !editor.edit.hiddenKeys.contains(event.time) }, set: { visible in
                                editor.change {
                                    if visible { $0.hiddenKeys.remove(event.time) } else { $0.hiddenKeys.insert(event.time) }
                                }
                            }))
                        }
                    }
                }
            }
        }
        .environment(editor)
    }

    private var motion: some View {
        Group {
            Adjust("Zoom transition", editor.binding(\.look.transition), 0...1.5, 0.35, suffix: " s")
            let blocks = editor.edit.effects.filter { $0.kind.isZoom }
            if !blocks.isEmpty {
                let enabled = blocks.contains(where: \.enabled)
                Button(enabled ? "Disable All Zooms" : "Enable All Zooms") {
                    editor.change { edit in
                        for i in edit.effects.indices where edit.effects[i].kind.isZoom { edit.effects[i].enabled = !enabled }
                    }
                }
            }
            Button("Restore Default Zooms") {
                if confirm("Restore default zooms?", "Automatic zooms will be rebuilt from the original clicks. Manual zooms are kept.", action: "Restore") {
                    editor.restoreZooms()
                }
            }.disabled(!editor.document.events.pointers.contains { $0.kind == .down })
            Divider()
            EffectList(editor: editor, effects: blocks)
        }
        .environment(editor)
    }
}

struct EffectList: View {
    let editor: Editor
    let effects: [Effect]

    var body: some View {
        LazyVStack(spacing: 10) {
            ForEach(effects.sorted { $0.start < $1.start }) { effect in
                if let range = editor.timeline.visible(effect.range) {
                    Button {
                        editor.playback.pause()
                        editor.playback.seek(range.lowerBound)
                        editor.select(effect.id)
                    } label: {
                        HStack {
                            Text(range.lowerBound.label).foregroundStyle(Color.lilac).monospacedDigit()
                            Text(effect.name).lineLimit(2).multilineTextAlignment(.leading)
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .opacity(effect.enabled ? 1 : 0.6)
                }
            }
        }
    }
}

private struct GeneralControls: View {
    let editor: Editor
    private let colors: [(Int, Int)] = [
        (0x202B4C, 0x7059B7), (0x536B92, 0xC6BEED), (0x172139, 0x276F80), (0x27423D, 0x81A592),
        (0xF8CFA2, 0xBB7292), (0xB4CADE, 0xF2D3BA), (0x303238, 0x101115), (0xEEEEEF, 0xFCFCFC),
    ]

    var body: some View {
        Group {
            Text("Background").fontWeight(.semibold)
            Picker("Background", selection: Binding(get: { editor.edit.look.background }, set: { kind in
                if kind == .image && editor.edit.look.image == nil { chooseImage() }
                else { editor.change { $0.look.background = kind } }
            })) {
                ForEach(Look.Background.allCases, id: \.self) { Text($0.rawValue) }
            }
            .labelsHidden().pickerStyle(.segmented).controlSize(.regular)
            switch editor.edit.look.background {
            case .color:
                ColorPicker("Fill", selection: editor.binding(\.look.startColor).color, supportsOpacity: false)
            case .image:
                HStack {
                    Text(editor.edit.look.image ?? "No image").lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Choose…", action: chooseImage)
                }
                Adjust("Blur", editor.binding(\.look.blur), 0...60, 0, suffix: " px")
            case .gradient:
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 7), count: 4), spacing: 7) {
                    ForEach(colors.indices, id: \.self) { i in
                        let start = RGB(colors[i].0)
                        let end = RGB(colors[i].1)
                        let selected = editor.edit.look.startColor == start && editor.edit.look.endColor == end
                        Button {
                            editor.change { $0.look.startColor = start; $0.look.endColor = end }
                        } label: {
                            RoundedRectangle(cornerRadius: 7)
                                .fill(LinearGradient(colors: [start.color, end.color], startPoint: .topLeading, endPoint: .bottomTrailing))
                                .frame(height: 34)
                                .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(.white.opacity(selected ? 0.82 : 0.12), lineWidth: selected ? 1.5 : 1) }
                                .overlay { if selected { Image(systemName: "checkmark").fontWeight(.bold).foregroundStyle(.white).shadow(radius: 2) } }
                        }
                        .accessibilityLabel("Gradient \(i + 1)")
                        .buttonStyle(.plain)
                    }
                }
                HStack {
                    ColorPicker("Start", selection: editor.binding(\.look.startColor).color, supportsOpacity: false)
                    Spacer()
                    ColorPicker("End", selection: editor.binding(\.look.endColor).color, supportsOpacity: false)
                }
                Adjust("Angle", editor.binding(\.look.angle), 0...360, 45, suffix: "°")
            }
            Divider()
            HStack {
                Text("Frame").fontWeight(.semibold)
                Spacer()
                Button("Reset") {
                    editor.change { edit in
                        edit.look.padding = 0.1
                        edit.look.radius = 16
                        edit.look.shadow = 0.3
                        edit.look.border = 0
                    }
                }.buttonStyle(.link)
            }
            Adjust("Padding", editor.binding(\.look.padding), 0...0.45, 0.1)
            Adjust("Corner radius", editor.binding(\.look.radius), 0...80, 16, suffix: " px")
            Adjust("Shadow", editor.binding(\.look.shadow), 0...1, 0.3)
            Adjust("Border", editor.binding(\.look.border), 0...12, 0, suffix: " px")
            Divider()
            LabeledContent("Source", value: editor.source.size.dimensions + " px").foregroundStyle(.secondary)
            LabeledContent("Original duration", value: editor.source.duration.label).foregroundStyle(.secondary)
            EffectList(editor: editor, effects: editor.edit.effects.filter { $0.kind.isMask })
        }
        .environment(editor)
    }

    private func chooseImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        guard panel.choose(), let url = panel.url else { return }
        Task {
            do {
                guard let image = CIImage(contentsOf: url), !image.extent.isEmpty else { throw Issue("Choose a readable image.") }
                let file = try await Library.shared.add(url, to: editor.document.url)
                editor.change { $0.look.image = file; $0.look.background = .image }
            } catch { report(error) }
        }
    }
}

struct Adjust: View {
    @Environment(Editor.self) private var editor
    private let title: String
    private let range: ClosedRange<Double>
    private let initial: Double
    private let suffix: String
    @Binding private var value: Double

    init(_ name: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, _ initial: Double, suffix: String = "%") {
        title = name
        _value = value
        self.range = range
        self.initial = initial
        self.suffix = suffix
    }

    var body: some View {
        VStack(spacing: 5) {
            HStack {
                Text(title)
                Spacer()
                Button {
                    value = initial
                } label: {
                    Text((suffix == "%" ? value * 100 : value).formatted(.number.precision(.fractionLength(0...(suffix == " s" || suffix == "×" ? 2 : 0)))) + suffix)
                        .monospacedDigit().foregroundStyle(.secondary)
                }
                .buttonStyle(.plain).help("Reset \(title)")
            }
            Slider(value: $value, in: range, onEditingChanged: editor.group)
                .accessibilityLabel(title)
        }
    }
}

extension RGB {
    var color: Color { Color(red: red, green: green, blue: blue) }
}

extension Binding where Value == RGB {
    var color: Binding<Color> {
        Binding<Color>(get: { wrappedValue.color }, set: { color in
            guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return }
            var value = RGB(0)
            value.red = Swift.max(0, Swift.min(rgb.redComponent, 1))
            value.green = Swift.max(0, Swift.min(rgb.greenComponent, 1))
            value.blue = Swift.max(0, Swift.min(rgb.blueComponent, 1))
            wrappedValue = value
        })
    }
}
