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
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                if editor.selection != nil {
                    Text(title).font(.system(size: 14, weight: .semibold))
                    Spacer()
                    IconButton("Deselect", "xmark", shortcut: "Esc") { editor.select(nil) }
                } else {
                    Menu {
                        ForEach(SectionID.allCases) { item in
                            Button {
                                editor.inspect(item)
                            } label: {
                                Label(item.rawValue, systemImage: item.symbol)
                            }
                            .keyboardShortcut(KeyEquivalent(Character(String(item.number))), modifiers: .command)
                            .disabled(editor.unavailable(item) != nil)
                        }
                    } label: {
                        Label(title, systemImage: editor.section.symbol)
                    }
                    .menuStyle(.borderlessButton)
                    .font(.system(size: 14, weight: .semibold))
                    .fixedSize().help("Inspector sections  ⌘1–9")
                    Spacer(minLength: 3)
                    if editor.section == .general { PresetMenu(editor: editor).font(.callout) }
                }
            }
            .padding(.horizontal, 16)
            .frame(height: 46)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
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
                .padding(.horizontal, 18)
                .padding(.vertical, 15)
            }
            .id(editor.selection?.uuidString ?? editor.section.rawValue)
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
                            Text(range.lowerBound.label).foregroundStyle(Color.accentColor).monospacedDigit()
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
            HStack {
                Text("Aspect ratio")
                Spacer()
                Picker("Aspect Ratio", selection: editor.binding(\.look.aspect)) {
                    ForEach(Aspect.allCases, id: \.self) { aspect in Text(aspect.rawValue) }
                }
                .labelsHidden().frame(width: 94)
            }
            Divider()
            Text("Background").font(.system(size: 13, weight: .semibold))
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
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 7), count: 8), spacing: 7) {
                    ForEach(colors.indices, id: \.self) { i in
                        let start = RGB(colors[i].0)
                        let end = RGB(colors[i].1)
                        let selected = editor.edit.look.startColor == start && editor.edit.look.endColor == end
                        Button {
                            editor.change { $0.look.startColor = start; $0.look.endColor = end }
                        } label: {
                            Circle()
                                .fill(LinearGradient(colors: [start.color, end.color], startPoint: .topLeading, endPoint: .bottomTrailing))
                                .frame(height: 24)
                                .overlay { Circle().strokeBorder(.primary.opacity(0.13), lineWidth: 1) }
                                .overlay {
                                    if selected {
                                        Circle().strokeBorder(.primary, lineWidth: 1.5).padding(-3)
                                        Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.white).shadow(radius: 2)
                                    }
                                }
                        }
                        .accessibilityLabel("Gradient \(i + 1)")
                        .accessibilityAddTraits(selected ? .isSelected : [])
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
                Text("Frame").font(.system(size: 13, weight: .semibold))
                Spacer()
                Button("Reset") {
                    editor.change { edit in
                        edit.look.padding = 0.1
                        edit.look.radius = 16
                        edit.look.shadow = 0.3
                        edit.look.border = 0
                    }
                }.buttonStyle(.plain).foregroundStyle(.secondary)
            }
            Adjust("Padding", editor.binding(\.look.padding), 0...0.45, 0.1)
            Adjust("Corners", editor.binding(\.look.radius), 0...80, 16, suffix: " px")
            Adjust("Shadow", editor.binding(\.look.shadow), 0...1, 0.3)
            Adjust("Border", editor.binding(\.look.border), 0...12, 0, suffix: " px")
            Divider()
            HStack {
                Text("Source")
                Spacer()
                Text(editor.source.size.dimensions + " px")
                Divider().frame(height: 12)
                Text(editor.source.duration.label).monospacedDigit()
            }
            .foregroundStyle(.secondary)
            .help("Original dimensions and duration")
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
        HStack(spacing: 9) {
            Text(title).fixedSize().frame(minWidth: 56, alignment: .leading)
            Slider(value: $value, in: range, onEditingChanged: editor.group)
                .accessibilityLabel(title)
            Button {
                value = initial
            } label: {
                Text((suffix == "%" ? value * 100 : value).formatted(.number.precision(.fractionLength(0...(suffix == " s" || suffix == "×" ? 2 : 0)))) + suffix)
                    .monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 43, alignment: .trailing)
            }
            .buttonStyle(.plain).help("Reset \(title)")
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
