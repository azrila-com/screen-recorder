import AppBase
import AppKit
import SwiftUI

final class Projects: NSObject, NSTextFieldDelegate, NSWindowDelegate, NSDraggingDestination {
    enum Scope: String, CaseIterable {
        case all = "All Items", sources = "Sources", projects = "Projects"
    }

    private enum Entry: Equatable {
        case source(SourceKind)
        case project(Summary)

        var title: String {
            switch self {
            case .source(.display): "Entire Display"
            case .source(.area): "Selected Area"
            case .source(.device): "iPhone or iPad"
            case .source(let source): source.rawValue
            case .project(let row): row.name
            }
        }
    }

    private struct Detail: View {
        let entry: Entry?
        let studio: Studio

        var body: some View {
            switch entry {
            case .source(let kind):
                RecordingOptions(capture: studio.capture, kind: kind)
            case .project(let project):
                RecordingDetails(project: project, unsaved: studio.hasUnsavedEdits(project.url))
                    .id(project)
            case nil:
                EmptyView()
            }
        }
    }

    private let panel: SearchPanel
    private let header = SearchHeader("Search sources and projects…")
    private let footer = ActionFooter(icon: .symbol("record.circle", size: 15))
    private let filter = NSButton()
    private let list = ItemList<Entry>()
    private let line = Hairline(.vertical)
    private let detail: NSHostingView<Detail>
    private let notice = NoticeView()
    private unowned let studio: Studio
    private var loading: Task<Void, Never>?
    private var index = ProjectIndex()
    private var pending: URL?
    private var scope = Scope.all
    private var bindings: [String: Hotkey] = [:]

    var busy: String? { didSet { updateCaption() } }
    var choosingSource: Bool {
        if case .source = detail.rootView.entry { return panel.isVisible }
        return false
    }

    init(_ studio: Studio) {
        self.studio = studio
        detail = NSHostingView(rootView: Detail(entry: nil, studio: studio))
        detail.sizingOptions = []
        panel = SearchPanel(header: header, footer: footer)
        super.init()
        panel.title = "Screen Recorder"
        panel.delegate = self
        panel.registerForDraggedTypes([.fileURL])
        panel.onKey = { [unowned self] in handle($0) }
        panel.isMovableByWindowBackground = true
        header.search.delegate = self
        header.search.setAccessibilityLabel("Search sources and projects")
        filter.bezelStyle = .accessoryBarAction
        filter.imagePosition = .imageTrailing
        filter.image = .symbol("chevron.down", size: 9, weight: .semibold)
        filter.font = .systemFont(ofSize: 12, weight: .medium)
        filter.target = self
        filter.action = #selector(pickScope)
        filter.refusesFirstResponder = true
        filter.setContentHuggingPriority(.required, for: .horizontal)
        header.addArrangedSubview(filter)
        footer.primary.onClick = { [unowned self] in run() }
        footer.actions.onClick = { [unowned self] in actions() }

        list.configure = { [unowned self] cell, entry in
            switch entry {
            case .source(let source):
                let symbol = source == .device ? "ipad.and.iphone" : source.symbol
                let keys = self.bindings[source.rawValue.lowercased()]?.symbols ?? []
                cell.toolTip = nil
                cell.show(entry.title, icon: .symbol(symbol, size: 15), keys: keys)
            case .project(let project):
                cell.toolTip = project.url.path
                let icon = project.missing ? "questionmark.folder" : project.recoverable ? "exclamationmark.triangle" : project.kind?.symbol ?? "film"
                cell.show(entry.title, icon: .symbol(icon, size: 14), detail: project.duration?.clock ?? "",
                          tint: project.recoverable ? .systemOrange : .secondaryLabelColor)
            }
        }
        list.onSelect = { [unowned self] in changed() }
        list.onActivate = { [unowned self] in run() }
        list.onMenu = { [unowned self] in actions() }
        let body = panel.body
        body.addSubviews(list, line, detail, notice)
        NSLayoutConstraint.activate([
            list.leadingAnchor.constraint(equalTo: body.leadingAnchor),
            list.widthAnchor.constraint(equalTo: body.widthAnchor, multiplier: 0.4),
            line.leadingAnchor.constraint(equalTo: list.trailingAnchor),
            detail.leadingAnchor.constraint(equalTo: line.trailingAnchor),
            detail.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            notice.centerXAnchor.constraint(equalTo: body.centerXAnchor),
            notice.centerYAnchor.constraint(equalTo: body.centerYAnchor)
        ])
        for view in [list, line, detail] {
            view.topAnchor.constraint(equalTo: body.topAnchor).isActive = true
            view.bottomAnchor.constraint(equalTo: body.bottomAnchor).isActive = true
        }
    }

    func show(_ scope: Scope = .projects) {
        if studio.capture.phase == .choosing { studio.capture.close() }
        if bindings != studio.shortcuts.bindings {
            bindings = studio.shortcuts.bindings
            list.refresh()
        }
        panel.place(on: .underPointer)
        header.search.stringValue = ""
        refresh()
        setScope(studio.capture.inProgress ? .projects : scope)
        panel.present()
        header.focus()
        if choosingSource, studio.capture.inputs.feeds[.camera] != nil { studio.capture.panel.syncCamera() }
    }

    func hide() {
        guard panel.isVisible else { return }
        loading?.cancel()
        loading = nil
        pending = nil
        panel.actionMenu.close()
        panel.orderOut(nil)
        if case .project = detail.rootView.entry { detail.rootView = Detail(entry: nil, studio: studio) }
    }

    private func dismiss() {
        let stopInputs = choosingSource
        hide()
        if stopInputs { studio.capture.close() }
    }

    func windowDidResignKey(_ notification: Notification) {
        Task { @MainActor in
            guard panel.isVisible, !panel.isKeyWindow, NSApp.modalWindow == nil,
                  studio.capture.inputs.feeds[.camera] == nil || !studio.capture.panel.cameraIsKey else { return }
            dismiss()
        }
    }

    func placeIfVisible() {
        if panel.isVisible { panel.place(on: .underPointer) }
    }

    func refreshIfVisible() {
        if panel.isVisible { refresh() }
    }

    private func refresh() {
        loading?.cancel()
        loading = Task {
            let prefs = studio.preferences
            let result = await index.updated(in: prefs.options.folder, recent: prefs.recent, excluding: studio.capture.activeURL)
            guard !Task.isCancelled else { return }
            loading = nil
            index = result
            if scope != .sources { reload(keeping: list.selected) }
        }
    }

    func checkRecovery() {
        Task {
            if let loading {
                await loading.value
                guard !loading.isCancelled, panel.isVisible, header.search.stringValue.isEmpty,
                      let project = index.projects.first(where: \.recoverable) else { return }
                pending = project.url
                setScope(.projects)
            } else {
                let prefs = studio.preferences
                guard let url = await Library.shared.interrupted(in: prefs.options.folder, recent: prefs.recent),
                      studio.capture.phase == .idle, url.path != studio.capture.activeURL?.path else { return }
                pending = url
                show()
            }
        }
    }

    private func setScope(_ value: Scope) {
        scope = value
        panel.actionMenu.close()
        filter.title = scope.rawValue
        filter.isEnabled = !studio.capture.inProgress
        header.search.placeholderString = switch scope {
        case .all: "Search sources and projects…"
        case .sources: "Search sources…"
        case .projects: "Search projects…"
        }
        reload()
    }

    func controlTextDidChange(_ obj: Notification) {
        pending = nil
        reload()
    }

    private func reload(keeping selection: Entry? = nil) {
        let query = header.search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let sources = [SourceKind.display, .window, .area, .device].map(Entry.source)
        let matches = query.isEmpty ? sources : sources.matching(query) { [$0.title, "Record \($0.title)"].map(Search.fold) }
        var rows: [ListRow<Entry>] = []
        if scope != .projects && !matches.isEmpty {
            rows = [.section("Record")] + matches.map(ListRow.item)
        }
        if scope != .sources {
            let sections: [(String, [Summary])]
            if !query.isEmpty { sections = [("Projects", index.find(query))] }
            else if scope == .all { sections = [("Recent Projects", index.recent)] }
            else { sections = index.groups }
            for (title, items) in sections where !items.isEmpty {
                rows.append(.section(title))
                rows += items.map { .item(.project($0)) }
            }
        }
        let reset = selection == nil && list.selected != rows.first(where: { $0.item != nil })?.item
        if pending != nil || reset || !list.rows.elementsEqual(rows, by: sameRow) {
            list.show(rows) { item in
                if case .project(let project) = item {
                    if let pending { return project.url.path == pending.path }
                    if case .project(let selected) = selection { return project.url == selected.url }
                }
                return item == selection
            }
        }
        if loading == nil { pending = nil }
        for view in [list, line, detail] { view.isHidden = rows.isEmpty }
        notice.isHidden = !rows.isEmpty
        if rows.isEmpty {
            if loading != nil { notice.show("Loading projects…") }
            else if header.search.stringValue.isEmpty { notice.show("No projects yet", "Record your screen or drop a video here.") }
            else { notice.show("No results", "Try a different name or change the filter.") }
        }
        changed()
    }

    private func sameRow(_ a: ListRow<Entry>, _ b: ListRow<Entry>) -> Bool {
        switch (a, b) {
        case (.section(let a), .section(let b)): a == b
        case (.item(let a), .item(let b)): a == b
        default: false
        }
    }

    private func updateCaption() {
        footer.caption = busy ?? (scope == .projects ? "Projects" : "Screen Recorder")
    }

    private func changed() {
        updateCaption()
        let entry = list.selected
        footer.primary.isHidden = entry == nil && (loading != nil || studio.capture.inProgress || !header.search.stringValue.isEmpty)
        let wasSource = choosingSource
        if entry != detail.rootView.entry { detail.rootView = Detail(entry: entry, studio: studio) }
        switch entry {
        case .source(let kind):
            let title = switch kind {
            case .area: "Select Area"
            case .device: "Choose Device"
            default: "Choose \(kind.rawValue)"
            }
            footer.primary.show(title, Keys("↩"))
            if !wasSource { studio.capture.prepareInputs() }
        case .project(let project):
            if wasSource { studio.capture.close() }
            footer.primary.show(project.missing ? "Locate" : project.recoverable ? "Recover" : "Open Project", Keys("↩"))
        case nil:
            if wasSource { studio.capture.close() }
            footer.primary.show("New Recording", Keys("↩"))
        }
    }

    private func run() {
        switch list.selected {
        case .source(let kind): studio.capture.choose(kind)
        case .project(let project):
            if project.missing { locate(project.url) }
            else { studio.open(project.url) }
        case nil:
            if !footer.primary.isHidden { studio.capture.open() }
        }
    }

    private func locate(_ url: URL) {
        let dialog = NSOpenPanel()
        dialog.allowedContentTypes = [.screenProject]
        dialog.prompt = "Locate"
        guard dialog.choose(), let new = dialog.url else { return }
        studio.preferences.forget(url)
        studio.open(new)
        refreshIfVisible()
    }

    private func showFolder() {
        let folder = studio.preferences.options.folder
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            NSWorkspace.shared.open(folder)
        } catch { report(error) }
    }

    @objc private func pickScope() {
        let items = Scope.allCases.map { value in
            Action(title: value.rawValue, symbol: value == scope ? "checkmark" : nil) { [unowned self] in
                setScope(value)
            }
        }
        panel.actionMenu.open(Page(placeholder: "Filter…", sections: [items]), anchor: .top, width: 190)
    }

    private func actions() {
        var primary: [Action] = []
        if !studio.capture.inProgress {
            primary.append(Action(title: "New Recording", symbol: "record.circle", keys: Keys("n", .command), run: studio.capture.open))
        }
        if scope != .projects {
            primary.append(Action(title: "Projects", symbol: "film.stack", keys: Keys("p", .command)) { [unowned self] in show() })
        }
        primary.append(Action(title: "Open Project…", symbol: "folder", keys: Keys("o", .command), run: studio.chooseProject))
        primary.append(Action(title: "Import Video…", symbol: "film", keys: Keys("i", .command), run: studio.importVideo))
        let other = [
            Action(title: "Show Recordings Folder", symbol: "folder", run: showFolder),
            Action(title: "Speaker Notes", symbol: "note.text", run: studio.notes.toggle),
            Action(title: "Settings…", symbol: "gearshape", keys: Keys(",", .command)) { [unowned self] in studio.settings.show() }
        ]
        var sections = [primary, other]
        if case .project(let item) = list.selected {
            if item.missing {
                sections.insert([
                    Action(title: "Locate…", symbol: "folder", keys: Keys("↩"), run: run),
                    Action(title: "Remove from Recents", symbol: "minus.circle") { [unowned self] in
                        studio.preferences.forget(item.url)
                        refresh()
                    }
                ], at: 0)
            } else {
                var items = [
                    Action(title: item.recoverable ? "Recover" : "Open in Editor", symbol: "slider.horizontal.3", keys: Keys("↩"), run: run),
                    Action(title: "Rename…", symbol: "pencil") { [unowned self] in studio.rename(item.url) },
                    Action(title: "Show in Finder", symbol: "folder", keys: Keys("o", [.shift, .command])) { reveal(item.url) }
                ]
                if item.hasPrevious {
                    items.append(Action(title: "Restore Previous Save as Copy", symbol: "clock.arrow.circlepath") { [unowned self] in
                        studio.open(item.url, previous: true)
                    })
                }
                sections.insert(items, at: 0)
                sections.append([Action(title: "Move to Trash…", symbol: "trash", isDestructive: true) { [unowned self] in
                    studio.remove(item.url)
                }])
            }
        }
        panel.actionMenu.open(Page(sections: sections), width: 308)
    }

    private func handle(_ keys: Keys) -> Bool {
        if panel.actionMenu.isOpen { return panel.actionMenu.handle(keys) }
        switch keys {
        case Keys("↓"), Keys("n", .control): list.move(by: 1)
        case Keys("↑"), Keys("p", .control): list.move(by: -1)
        case Keys("↩"): run()
        case Keys("k", .command): actions()
        case Keys("p", .command): show()
        case Keys("n", .command): studio.capture.open()
        case Keys("o", .command): studio.chooseProject()
        case Keys("o", [.shift, .command]):
            if case .project(let item) = list.selected, !item.missing { reveal(item.url) }
        case Keys("i", .command): studio.importVideo()
        case Keys(",", .command): studio.settings.show()
        case Keys("w", .command): dismiss()
        case Keys("⎋"):
            if header.search.stringValue.isEmpty { dismiss() }
            else {
                header.search.stringValue = ""
                reload()
            }
        default: return false
        }
        return true
    }

    func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) ? .copy : []
    }

    func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let files = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        guard let url = files?.first as? URL else { return false }
        studio.open(url)
        return true
    }
}

private nonisolated struct ProjectIndex: Sendable {
    var projects: [Summary] = []
    var recent: [Summary] = []
    var groups: [(String, [Summary])] = []
    private var names: [String] = []

    @concurrent func updated(in folder: URL, recent urls: [URL], excluding active: URL?) async -> ProjectIndex {
        var items = await Library.shared.packages(in: folder, recent: urls, cached: projects)
        if let active { items.removeAll { $0.url.path == active.path } }
        var result = ProjectIndex()
        result.projects = items
        let lookup = Dictionary(uniqueKeysWithValues: items.map { ($0.url, $0) })
        result.recent = Array(urls.compactMap { lookup[$0] }.prefix(4))
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today
        var groups: [String: [Summary]] = [:]
        for item in items {
            if Task.isCancelled { return ProjectIndex() }
            result.names.append(Search.fold(item.name))
            if result.recent.count < 4 && !result.recent.contains(item) { result.recent.append(item) }
            let title: String
            if item.recoverable { title = "Interrupted Recordings" }
            else if item.missing { title = "Missing" }
            else if let date = item.date, date >= today { title = "Today" }
            else if let date = item.date, date >= yesterday { title = "Yesterday" }
            else { title = "Earlier" }
            groups[title, default: []].append(item)
        }
        for title in ["Interrupted Recordings", "Today", "Yesterday", "Earlier", "Missing"] {
            if let items = groups[title] { result.groups.append((title, items)) }
        }
        return result
    }

    func find(_ query: String) -> [Summary] {
        let terms = Search.fold(query).split(separator: " ").map(String.init)
        return zip(projects, names).compactMap { project, name in
            terms.allSatisfy { name.range(of: $0, options: .literal) != nil } ? project : nil
        }
    }
}
