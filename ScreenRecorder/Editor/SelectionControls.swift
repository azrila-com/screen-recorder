import AppKit
import SwiftUI

struct ClipControls: View {
    let editor: Editor
    let clip: Clip

    var body: some View {
        Group {
            Picker("Speed", selection: editor.clipBinding(clip, \.speed)) {
                ForEach(Speed.allCases, id: \.self) { Text($0.name) }
            }
            Button("Apply Speed to All Clips") {
                editor.change { edit in
                    for i in edit.clips.indices { edit.clips[i].speed = clip.speed }
                }
            }
            .disabled(editor.edit.clips.allSatisfy { $0.speed == clip.speed })
            if editor.source.has(.microphone) || editor.source.has(.system) {
                Divider()
                if editor.source.has(.microphone) { Adjust("Microphone", editor.clipBinding(clip, \.microphone), 0...1, 1) }
                if editor.source.has(.system) { Adjust("System audio", editor.clipBinding(clip, \.system), 0...1, 1) }
            }
            if editor.hasCursor {
                Divider()
                Toggle("Hide cursor", isOn: editor.clipBinding(clip, \.hideCursor))
                Toggle("Disable smoothing", isOn: editor.clipBinding(clip, \.rawCursor))
            }
            Divider()
            Text("Source range").fontWeight(.semibold)
            Text("\(clip.start.label)  –  \(clip.end.label)").monospacedDigit().foregroundStyle(.secondary)
            HStack {
                Button("Split", systemImage: "scissors") { editor.perform(.split) }
                    .disabled(editor.timeline.span(at: editor.playback.position).id != clip.id || !editor.available(.split))
                Spacer()
                Button("Remove Slice", role: .destructive) { editor.removeSelection() }
                    .disabled(editor.edit.clips.count == 1)
            }
        }
        .environment(editor)
    }
}

struct EffectControls: View {
    let editor: Editor
    let effect: Effect

    var body: some View {
        Group {
            HStack {
                Text("Enabled")
                Spacer()
                Toggle("Enabled", isOn: editor.effectBinding(effect, \.enabled)).labelsHidden()
            }
            if effect.kind.isMask { mask }
            else if effect.kind.isZoom { zoom }
            else if effect.kind == .layout {
                Picker("Layout", selection: editor.effectBinding(effect, \.layout)) {
                    ForEach(CameraLayout.allCases, id: \.self) { Text($0.rawValue) }
                }
            } else { CaptionEditor(editor: editor, effect: effect).id(effect.id) }
            Divider()
            if let range = editor.timeline.visible(effect.range) {
                HStack {
                    Text("In video")
                    Spacer()
                    Text("\(range.lowerBound.label) – \(range.upperBound.label)").monospacedDigit().foregroundStyle(.secondary)
                }
                Button("Go to Start", systemImage: "arrow.uturn.backward") {
                    editor.playback.pause()
                    editor.playback.seek(range.lowerBound)
                }
            } else {
                Text("This effect is inside a removed part of the recording.").foregroundStyle(.secondary)
            }
            Divider()
            Text("Original timing (seconds)").fontWeight(.semibold)
            HStack(spacing: 12) {
                seconds("Start", start: true)
                seconds("End", start: false)
            }
            HStack {
                Button("Split at Playhead") { editor.splitEffect(effect) }
                    .disabled(editor.sourceTime <= effect.start || editor.sourceTime >= effect.end)
                Spacer()
                Button("Remove", role: .destructive) { editor.removeSelection() }
            }
        }
        .environment(editor)
    }

    private func seconds(_ label: String, start: Bool) -> some View {
        let field = Binding(get: { (start ? effect.start : effect.end).seconds }, set: { (value: Double) in
            let tick = Tick.seconds(max(0, min(value, editor.source.duration.seconds)))
            editor.update(effect.id) { item in
                if start, tick < item.end { item.start = tick }
                if !start, tick > item.start { item.end = tick }
            }
        })
        return VStack(alignment: .leading, spacing: 4) {
            Text(label).foregroundStyle(.secondary)
            TextField(label, value: field, format: .number.grouping(.never).precision(.fractionLength(2...6)))
                .textFieldStyle(.roundedBorder).monospacedDigit().controlSize(.regular)
        }
    }

    private var mask: some View {
        Group {
            HStack {
                Text("Mask type")
                Spacer()
                Picker("Mask type", selection: editor.effectBinding(effect, \.kind)) {
                    ForEach([Effect.Kind.cover, .blur, .highlight], id: \.self) { Text($0.rawValue) }
                }
                .labelsHidden().frame(width: 108)
            }
            if effect.kind == .cover {
                HStack {
                    Text("Fill")
                    Spacer()
                    ColorPicker("Fill", selection: editor.effectBinding(effect, \.color).color, supportsOpacity: false)
                        .labelsHidden()
                }
            } else {
                Adjust(effect.kind == .highlight ? "Dim outside" : "Blur strength", editor.effectBinding(effect, \.strength), 0...1, 0.5)
                if effect.kind == .highlight {
                    Button("Apply to All Highlights") {
                        editor.change { edit in
                            for i in edit.effects.indices where edit.effects[i].kind == .highlight { edit.effects[i].strength = effect.strength }
                        }
                    }
                }
                Text("Use a solid cover to hide private information.").foregroundStyle(.secondary)
            }
            if let finding = effect.finding {
                Text("Automatic \(finding.kind.rawValue.lowercased()) cover. Review the full range before sharing.").foregroundStyle(.secondary)
                Button("Convert to Static Mask…") {
                    if confirm("Keep only the current position?", "The mask will stay in this position for the entire range.", action: "Convert") {
                        let area = effect.rect(at: editor.sourceTime)
                        editor.update(effect.id) { $0.finding = nil; $0.rect = area }
                    }
                }
            } else {
                Text("Drag the area or its handles in the preview to adjust it.").foregroundStyle(.secondary)
            }
        }
    }

    private var zoom: some View {
        Group {
            Picker("Style", selection: editor.effectBinding(effect, \.kind)) {
                Text("Classic").tag(Effect.Kind.zoom)
                Text("Loupe").tag(Effect.Kind.loupe)
            }
            .pickerStyle(.segmented)
            Adjust("Zoom level", editor.effectBinding(effect, \.level), 1...6, 2, suffix: "×")
            if effect.kind == .loupe {
                Adjust("Diameter", editor.effectBinding(effect, \.diameter), 0.1...0.9, 0.35)
            } else {
                Toggle("Instant transition", isOn: editor.effectBinding(effect, \.instant))
                let pointers = editor.document.events.pointers
                let start = pointers.firstIndexAfter { $0.time >= effect.start }
                let end = pointers.firstIndexAfter { $0.time >= effect.end }
                let hasClick = pointers[start..<end].contains {
                    $0.kind == .down && editor.timeline.output(at: $0.time) != nil
                }
                if hasClick || effect.automatic {
                    Toggle("Follow clicks", isOn: editor.effectBinding(effect, \.automatic))
                    if !hasClick {
                        Text("There are no visible clicks here. Turn off Follow clicks to place the focus yourself.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            if !effect.automatic || effect.kind == .loupe {
                Text("Click in the preview to change the focus point.").foregroundStyle(.secondary)
                Adjust("Horizontal", Binding(get: { Double(effect.point.x) }, set: { value in editor.update(effect.id) { $0.point.x = value } }), 0...1, 0.5)
                Adjust("Vertical", Binding(get: { Double(effect.point.y) }, set: { value in editor.update(effect.id) { $0.point.y = value } }), 0...1, 0.5)
            }
        }
    }
}
