import AppBase
import AppKit
import Carbon.HIToolbox

enum EditorAction: String, CaseIterable {
    case commands = "Search Commands"
    case play = "Play or Pause", reverse = "Play Backward", forward = "Play Forward"
    case previous = "Previous Frame", next = "Next Frame", back = "Back One Second", ahead = "Forward One Second"
    case first = "Go to Start", last = "Go to End", loop = "Loop Playback"
    case split = "Split at Playhead", removePrevious = "Remove Previous Slice", remove = "Remove Selection"
    case undo = "Undo", redo = "Redo", crop = "Crop Source…"
    case zoom = "Add Zoom", loupe = "Add Loupe", cover = "Cover an Area", highlight = "Highlight an Area", blur = "Blur an Area"
    case preview = "Toggle Preview", inspector = "Toggle Inspector", timeline = "Toggle Timeline"
    case waveform = "Toggle Waveform", reel = "Toggle Reel Guides", zoomIn = "Zoom In Timeline", zoomOut = "Zoom Out Timeline"
    case copyFrame = "Copy Current Frame", saveFrame = "Export Current Frame…", export = "Export…"
    case file = "Quick Export to File…", clipboard = "Quick Export to Clipboard", share = "Quick Export and Share…"
    case raw = "Extract Raw Recording Files…", archive = "Copy and Zip Project…"
    case review = "Review Before Sharing…"

    var name: String { rawValue }
    var keys: String {
        switch self {
        case .commands: "⌘K"
        case .play: "Space"
        case .reverse: "J"
        case .forward: "L"
        case .previous: "←"
        case .next: "→"
        case .back: "⇧←"
        case .ahead: "⇧→"
        case .first: "⌘←"
        case .last: "⌘→"
        case .split: "C"
        case .removePrevious: "X"
        case .remove: "⌫"
        case .undo: "⌘Z"
        case .redo: "⇧⌘Z"
        case .preview: "⇧⌘↩"
        case .zoomIn: "⌘="
        case .zoomOut: "⌘−"
        case .copyFrame: "⌘C"
        case .file: "⌥⌘S"
        case .clipboard: "⌥⌘C"
        case .share: "⌃⌘S"
        case .export: "⇧⌘E"
        default: ""
        }
    }

    var category: String {
        switch self {
        case .play, .reverse, .forward, .previous, .next, .back, .ahead, .first, .last, .loop: "Playback"
        case .commands, .preview, .inspector, .timeline, .waveform, .reel, .zoomIn, .zoomOut: "View"
        case .copyFrame, .saveFrame, .export, .file, .clipboard, .share, .raw, .archive: "Export"
        default: "Edit"
        }
    }
}

extension Editor {
    func available(_ action: EditorAction) -> Bool {
        switch action {
        case .removePrevious: timeline.index(at: playback.position) > 0
        case .split: timeline.span(at: playback.position).start < playback.position
        case .remove: selectedEffect != nil || (selectedClip != nil && edit.clips.count > 1)
        case .undo: canUndo
        case .redo: canRedo
        case .copyFrame, .saveFrame, .export, .file, .clipboard, .share, .raw, .archive: !exporter.isBusy
        default: true
        }
    }

    func perform(_ action: EditorAction) {
        guard available(action), sheet == nil, owner?.busy != true else { return }
        switch action {
        case .commands: owner?.palette.open()
        case .play: playback.toggle()
        case .reverse: playback.play(playback.rate < 0 ? max(playback.rate * 2, -16) : -1)
        case .forward: playback.play(playback.rate > 0 ? min(playback.rate * 2, 16) : 1)
        case .previous: playback.move(-Tick.frame)
        case .next: playback.move(.frame)
        case .back: playback.move(-Tick.second)
        case .ahead: playback.move(.second)
        case .first: playback.move(-playback.duration)
        case .last: playback.move(playback.duration)
        case .loop: playback.loop.toggle()
        case .split: split()
        case .removePrevious: removePrevious()
        case .remove: removeSelection()
        case .undo: undo()
        case .redo: redo()
        case .review:
            playback.pause()
            sheet = .review
        case .crop, .export:
            playback.pause()
            sheet = action == .crop ? .crop : .export
        case .zoom: useTool(.zoom)
        case .loupe: useTool(.loupe)
        case .cover: useTool(.cover)
        case .highlight: useTool(.highlight)
        case .blur: useTool(.blur)
        case .preview:
            tool = nil
            preview.toggle()
        case .inspector: inspectorVisible.toggle()
        case .timeline: timelineVisible.toggle()
        case .waveform: waveform.toggle()
        case .reel: reel.toggle()
        case .zoomIn: magnification = min(max(2, timeline.duration.seconds * 2), magnification * 1.6)
        case .zoomOut: magnification = max(1, magnification / 1.6)
        case .copyFrame, .saveFrame: exporter.frame(self, copy: action == .copyFrame)
        case .file, .clipboard, .share: exporter.movie(self, to: action, profile: Preferences.shared.options.quick)
        case .raw, .archive: exporter.extract(self, archive: action == .archive)
        }
    }

    func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let key = Int(event.keyCode)
        let action: EditorAction
        switch (key, flags) {
        case (kVK_Escape, []):
            if tool != nil { tool = nil }
            else if preview { preview = false }
            else if scissors { scissors = false }
            else if selection != nil { select(nil) }
            else { return false }
            return true
        case (kVK_Space, []), (kVK_ANSI_K, []): action = .play
        case (kVK_ANSI_J, []): action = .reverse
        case (kVK_ANSI_L, []): action = .forward
        case (kVK_LeftArrow, []): action = .previous
        case (kVK_RightArrow, []): action = .next
        case (kVK_LeftArrow, .shift): action = .back
        case (kVK_RightArrow, .shift): action = .ahead
        case (kVK_LeftArrow, .command): action = .first
        case (kVK_RightArrow, .command): action = .last
        case (kVK_ANSI_C, []): action = .split
        case (kVK_ANSI_X, []): action = .removePrevious
        case (kVK_Delete, []), (kVK_ForwardDelete, []): action = .remove
        case (kVK_ANSI_K, .command), (kVK_ANSI_Slash, .command): action = .commands
        case (kVK_ANSI_Z, .command): action = .undo
        case (kVK_ANSI_Z, [.command, .shift]): action = .redo
        case (kVK_ANSI_Equal, .command), (kVK_ANSI_Equal, [.command, .shift]): action = .zoomIn
        case (kVK_ANSI_Minus, .command): action = .zoomOut
        case (kVK_ANSI_C, .command): action = .copyFrame
        case (kVK_ANSI_C, [.command, .option]): action = .clipboard
        case (kVK_ANSI_S, [.command, .option]): action = .file
        case (kVK_ANSI_S, [.command, .control]): action = .share
        default:
            guard flags == .command, let digit = Int(event.charactersIgnoringModifiers ?? ""), (1...9).contains(digit) else { return false }
            inspect(SectionID.allCases[digit - 1])
            return true
        }
        if !event.isARepeat || [.next, .previous, .back, .ahead, .zoomIn, .zoomOut].contains(action) { perform(action) }
        return true
    }
}

final class CommandPalette: NSObject, NSTextFieldDelegate, NSWindowDelegate {
    private struct Entry {
        let name: String
        let symbol: String
        let category: String
        let keys: String
        let run: () -> Void
    }

    private unowned let editor: Editor
    private let panel: SearchPanel
    private let header = SearchHeader("Search commands…")
    private let footer = ActionFooter(icon: .symbol("film", size: 15))
    private let list = ItemList<Entry>()
    private let notice = NoticeView()
    private var entries: [Entry] = []

    init(_ editor: Editor) {
        self.editor = editor
        panel = SearchPanel(header: header, footer: footer)
        super.init()
        panel.title = "Search Commands"
        panel.delegate = self
        panel.onKey = { [unowned self] keys in
            switch keys {
            case Keys("↓"), Keys("n", .control): list.move(by: 1)
            case Keys("↑"), Keys("p", .control): list.move(by: -1)
            case Keys("↩"): run()
            case Keys("⎋"): close()
            default: return false
            }
            return true
        }
        header.search.delegate = self
        footer.showsActions = false
        footer.primary.show("Run", Keys("↩"))
        footer.primary.onClick = { [unowned self] in run() }
        list.configure = { cell, entry in
            let keys = entry.keys == "Space" ? ["Space"] : entry.keys.map(String.init)
            cell.show(entry.name, icon: .symbol(entry.symbol, size: 15), keys: keys)
        }
        list.onActivate = { [unowned self] in run() }
        panel.body.pin(list)
        panel.body.addSubviews(notice)
        NSLayoutConstraint.activate([
            notice.centerXAnchor.constraint(equalTo: panel.body.centerXAnchor),
            notice.centerYAnchor.constraint(equalTo: panel.body.centerYAnchor),
        ])
        notice.show("No commands found")
    }

    func open() {
        header.search.stringValue = ""
        footer.caption = editor.name
        entries = EditorAction.allCases.filter { $0 != .commands && editor.available($0) }.map { action in
            let symbol = switch action.category {
            case "Playback": "play"
            case "Edit": "scissors"
            case "Export": "square.and.arrow.up"
            default: "rectangle.split.3x1"
            }
            return Entry(name: action.name, symbol: symbol, category: action.category, keys: action.keys) { [unowned editor] in
                editor.perform(action)
            }
        }
        for section in SectionID.allCases where editor.unavailable(section) == nil {
            entries.append(Entry(name: section.rawValue, symbol: section.symbol, category: "Inspector",
                                 keys: "⌘\(section.number)") { [unowned editor] in editor.inspect(section) })
        }
        if let owner = editor.owner?.window {
            let size = CGSize(width: min(635, owner.frame.width - 36), height: min(430, owner.frame.height - 36))
            panel.setFrame(owner.frame.centered(size).integral, display: false)
        }
        reload()
        panel.present()
        panel.makeFirstResponder(header.search)
    }

    func windowDidResignKey(_ notification: Notification) { close() }
    func controlTextDidChange(_ notification: Notification) { reload() }
    func close() { panel.orderOut(nil) }

    private func reload() {
        let query = header.search.stringValue.trimmingCharacters(in: .whitespaces)
        var rows: [ListRow<Entry>] = []
        if query.isEmpty {
            for category in ["Edit", "Playback", "View", "Inspector", "Export"] {
                rows.append(.section(category))
                rows += entries.filter { $0.category == category }.map(ListRow.item)
            }
        } else {
            rows = entries.matching(query) {
                [Search.fold($0.name.trimmingCharacters(in: .punctuationCharacters)), Search.fold($0.category)]
            }.map(ListRow.item)
        }
        list.show(rows)
        notice.isHidden = !rows.isEmpty
        footer.primary.isHidden = rows.isEmpty
    }

    private func run() {
        guard let entry = list.selected else { return }
        close()
        editor.owner?.window.makeKeyAndOrderFront(nil)
        entry.run()
    }
}
