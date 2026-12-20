import AppBase
import AppKit
import Foundation
import Observation
import SwiftUI

enum SectionID: String, CaseIterable, Identifiable {
    case general = "Canvas", cursor = "Cursor", layout = "Camera Layout", camera = "Camera"
    case captions = "Captions", transcript = "Edit by Transcript", audio = "Audio"
    case shortcuts = "Keyboard Shortcuts", animations = "Animations"

    var id: Self { self }
    var number: Int { Self.allCases.firstIndex(of: self)! + 1 }
    var symbol: String {
        switch self {
        case .general: "slider.horizontal.3"
        case .cursor: "cursorarrow"
        case .layout: "rectangle.inset.filled"
        case .camera: "video"
        case .captions: "captions.bubble"
        case .transcript: "text.alignleft"
        case .audio: "waveform"
        case .shortcuts: "keyboard"
        case .animations: "wand.and.rays"
        }
    }
}

enum ToolSheet: Identifiable {
    case export, crop, review, voiceover
    var id: Self { self }
}

@Observable final class Editor {
    private struct Step {
        let edit: Edit
        let time: Tick
        let selection: UUID?
    }

    private(set) var document: Document
    private(set) var timeline: Timeline
    private(set) var timelineRevision = 0
    private(set) var dirty = false
    let playback = Playback()
    let exporter = Exporter()
    let speech = Transcription()
    let review = Review()
    let hasCursor: Bool
    weak var owner: ProjectWindow?

    var selection: UUID?
    var passage: Passage?
    var section = SectionID.general
    var tool: Effect.Kind?
    var sheet: ToolSheet?
    var inspectorVisible = true
    var timelineVisible = true
    var preview = false
    var waveform = true
    var peaks: Waveform?
    var reel = false
    var scissors = false
    var magnification: Double
    var viewScale = 1.0
    var profile = Profile()
    var edit: Edit { document.edit }
    var source: Source { document.source }
    var name: String { document.name }
    var sourceTime: Tick { timeline.source(at: playback.position) }
    var selectedClip: Clip? { selection.flatMap { id in edit.clips.first { $0.id == id } } }
    var selectedEffect: Effect? { selection.flatMap { id in edit.effects.first { $0.id == id } } }
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    private var undoStack: [Step] = []
    private var redoStack: [Step] = []
    @ObservationIgnored private var grouping = false
    @ObservationIgnored private var baseline: Step?
    @ObservationIgnored private var autosave: Task<Void, Never>?
    @ObservationIgnored private var poster: Task<Void, Never>?

    init(_ document: Document) {
        self.document = document
        timeline = document.timeline
        magnification = min(2048, max(1, document.project.magnification))
        hasCursor = document.events.hasCursor
    }

    func open(quick: Bool) {
        playback.loop = quick
        playback.load(document, at: document.project.playhead, autoplay: quick)
        if !FileManager.default.fileExists(atPath: document.url.poster.path) { updatePoster() }
        autosave = Task { [weak self] in
            while !Task.isCancelled {
                let options = Preferences.shared.options
                do {
                    try await Task.sleep(for: .seconds(max(5, options.autosaveInterval)))
                    guard let self else { return }
                    if self.dirty && Preferences.shared.options.autosave && !self.grouping && self.owner?.busy == false {
                        try await self.save()
                    }
                } catch {
                    if !Task.isCancelled { report(error) }
                    break
                }
            }
        }
    }

    func unavailable(_ section: SectionID) -> String? {
        switch section {
        case .camera, .layout: source.has(.camera) ? nil : "This project has no camera track."
        case .cursor: hasCursor ? nil : "This project has no separate cursor data."
        case .shortcuts: document.events.keys.isEmpty ? "No keyboard shortcuts were recorded." : nil
        case .transcript: source.has(.microphone) || edit.mix.narrationFile != nil || edit.effects.contains(where: { $0.kind == .caption })
            ? nil : "Add captions or a voiceover, or open a recording with a microphone track."
        default: nil
        }
    }

    func inspect(_ item: SectionID) {
        guard unavailable(item) == nil else { return }
        passage = nil
        section = item
        inspectorVisible = true
        selection = nil
        tool = nil
        preview = false
    }

    func select(_ id: UUID?) {
        tool = nil
        passage = nil
        selection = id
        if id != nil { inspectorVisible = true }
    }

    func useTool(_ kind: Effect.Kind?) {
        playback.pause()
        selection = nil
        passage = nil
        scissors = false
        tool = tool == kind ? nil : kind
    }

    func binding<T>(_ path: WritableKeyPath<Edit, T>) -> Binding<T> {
        Binding(get: { self.edit[keyPath: path] }, set: { value in self.change { $0[keyPath: path] = value } })
    }

    func clipBinding<T>(_ clip: Clip, _ path: WritableKeyPath<Clip, T>) -> Binding<T> {
        Binding(get: { (self.edit.clips.first { $0.id == clip.id } ?? clip)[keyPath: path] }, set: { value in
            self.change { edit in
                if let i = edit.clips.firstIndex(where: { $0.id == clip.id }) { edit.clips[i][keyPath: path] = value }
            }
        })
    }

    func effectBinding<T>(_ effect: Effect, _ path: WritableKeyPath<Effect, T>) -> Binding<T> {
        Binding(get: { (self.edit.effects.first { $0.id == effect.id } ?? effect)[keyPath: path] }, set: { value in
            self.update(effect.id) { $0[keyPath: path] = value }
        })
    }

    private var step: Step { Step(edit: edit, time: playback.position, selection: selection) }

    func group(_ active: Bool) {
        guard grouping != active else { return }
        grouping = active
        if active {
            baseline = step
        } else if let before = baseline {
            baseline = nil
            if before.edit != edit { record(before) }
        }
    }

    private func record(_ before: Step) {
        if undoStack.count >= 150 { undoStack.removeFirst() }
        undoStack.append(before)
        redoStack.removeAll()
    }

    func change(_ body: (inout Edit) -> Void) {
        let before = step
        var next = edit
        body(&next)
        guard before.edit != next, !next.clips.isEmpty else { return }
        if !grouping { record(before) }
        var time = before.time
        if !next.hasSameTiming(as: before.edit) {
            let nextTimeline = Timeline(next.clips)
            time = nextTimeline.output(at: sourceTime) ??
                nextTimeline.spans.first(where: { $0.clip.start >= sourceTime })?.start ?? nextTimeline.duration.lastFrame()
        }
        apply(Step(edit: next, time: time, selection: selection))
    }

    func undo() {
        group(false)
        guard let before = undoStack.popLast() else { return }
        redoStack.append(step)
        apply(before)
    }

    func redo() {
        group(false)
        guard let after = redoStack.popLast() else { return }
        undoStack.append(step)
        apply(after)
    }

    private func apply(_ step: Step) {
        let clipsChanged = step.edit.clips != edit.clips
        if !step.edit.hasSameTiming(as: edit) { playback.pause() }
        if clipsChanged || step.edit.effects != edit.effects { timelineRevision += 1 }
        document.project.edit = step.edit
        document.project.revision += 1
        if clipsChanged { timeline = document.timeline }
        passage = nil
        selection = step.selection
        if selection != nil && selectedClip == nil && selectedEffect == nil { selection = nil }
        playback.load(document, at: step.time)
        dirty = true
        owner?.window.isDocumentEdited = true
    }

    func previewChanged() {
        playback.load(document, at: playback.position)
    }

    func apply(_ preset: Preset) {
        Task {
            do {
                let look = try await Studio.shared.presets.materialize(preset, in: document.url)
                change { $0.look = look }
                inspect(.general)
            } catch { report(error) }
        }
    }

    func saveNow() {
        Task {
            do {
                try await save()
                Toast.show("Saved “\(name)”")
            } catch { report(error) }
        }
    }

    func save() async throws {
        let changed = dirty
        document.project.playhead = playback.position
        document.project.magnification = magnification
        let revision = document.project.revision
        try await Library.shared.save(document)
        guard revision == document.project.revision else { return }
        dirty = false
        owner?.window.isDocumentEdited = false
        if changed { updatePoster() }
    }

    private func updatePoster() {
        poster?.cancel()
        let copy = document
        poster = Task(priority: .utility) {
            let time = min(copy.project.playhead, copy.timeline.duration.lastFrame())
            let size = copy.edit.outputSize(for: copy.source.size, shortSide: 450)
            let side = min(450, Int(450 * 900 / max(size.width, size.height)) / 2 * 2)
            guard side > 0, !Task.isCancelled,
                  let data = try? await Export.frame(copy, at: time, shortSide: side, cursors: .system),
                  !Task.isCancelled else { return }
            try? await Library.shared.savePoster(data, for: copy)
        }
    }

    func moved(to url: URL) {
        document.url = url
        playback.load(document, at: playback.position, rebuild: true)
        updatePoster()
    }

    func close() {
        autosave?.cancel()
        speech.cancel()
        review.cancel()
        playback.stop()
    }
}
