import AppBase
import AppKit
import SwiftUI
import UniformTypeIdentifiers

@Observable final class Projects {
    unowned let studio: Studio
    var rows: [Summary] = []
    var query = ""
    var busy: String?
    var selected: URL?
    var visible: [Summary] { query.isEmpty ? rows : rows.filter { $0.name.localizedStandardContains(query) } }

    @ObservationIgnored private lazy var window: NSWindow = {
        let host = NSHostingController(rootView: ProjectList(projects: self))
        let window = NSWindow(contentViewController: host)
        window.title = "Projects"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.isReleasedWhenClosed = false
        window.setContentSize(CGSize(width: 760, height: 490))
        window.setFrameAutosaveName("Projects")
        window.center()
        return window
    }()

    init(_ studio: Studio) { self.studio = studio }

    func show() {
        studio.capture.close()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        refresh()
    }

    func hide() { window.orderOut(nil) }
    func refreshIfVisible() { if window.isVisible { refresh() } }

    func refresh() {
        Task {
            let prefs = studio.preferences
            let result = await Library.shared.packages(in: prefs.options.folder, recent: prefs.recent)
            rows = result.filter { $0.url.path != studio.capture.activeURL?.path }
            if !visible.contains(where: { $0.url == selected }) { selected = visible.first?.url }
        }
    }

    func checkRecovery() {
        Task {
            let prefs = studio.preferences
            if let pending = await Library.shared.interrupted(in: prefs.options.folder, recent: prefs.recent),
               pending.path != studio.capture.activeURL?.path {
                selected = pending
                show()
            }
        }
    }

    func locate(_ url: URL) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.screenProject]
        panel.prompt = "Locate"
        guard panel.choose(), let new = panel.url else { return }
        studio.preferences.forget(url)
        studio.open(new)
        refresh()
    }

    func openSelection() {
        guard let row = visible.first(where: { $0.id == selected }) else { return }
        if row.missing { locate(row.url) } else { studio.open(row.url) }
    }
}

private struct ProjectList: View {
    @Bindable var projects: Projects
    @FocusState private var focused: Bool
    private var studio: Studio { projects.studio }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search projects", text: $projects.query)
                        .textFieldStyle(.plain)
                        .focused($focused)
                        .onSubmit(projects.openSelection)
                    if !projects.query.isEmpty {
                        IconButton("Clear Search", "xmark.circle.fill") { projects.query = "" }
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(.quaternary, in: .rect(cornerRadius: 8))
                .frame(maxWidth: 300)
                Spacer()
                Button("Open…", action: studio.chooseProject)
                Button("Import Video…", action: studio.importVideo)
                Button("New Recording", systemImage: "record.circle") { studio.capture.open() }
                    .buttonStyle(.borderedProminent)
            }
            .padding(16)
            Divider()
            if let busy = projects.busy {
                ProgressView(busy).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if projects.visible.isEmpty {
                ContentUnavailableView {
                    Label(projects.query.isEmpty ? "No projects yet" : "No matching projects", systemImage: "film.stack")
                } description: {
                    Text(projects.query.isEmpty ? "Record your screen or drag a video here to start editing." : "Try a different name or open a project from Finder.")
                } actions: {
                    if !projects.query.isEmpty { Button("Clear Search") { projects.query = "" } }
                }
            } else {
                List(projects.visible, selection: $projects.selected) { row in
                    ProjectRow(row: row, projects: projects)
                        .tag(row.url)
                        .contentShape(Rectangle())
                        .simultaneousGesture(TapGesture(count: 2).onEnded {
                            projects.selected = row.url
                            projects.openSelection()
                        })
                }
                .listStyle(.inset)
                .onKeyPress(.return) { projects.openSelection(); return .handled }
            }
            Divider()
            HStack {
                Button("Show in Finder", systemImage: "folder") {
                    let folder = studio.preferences.options.folder
                    do {
                        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(folder)
                    } catch { report(error) }
                }
                .buttonStyle(.borderless)
                Spacer()
                Text(projects.visible.count == 1 ? "1 project" : "\(projects.visible.count) projects")
                    .foregroundStyle(.secondary).font(.callout)
            }
            .padding(.horizontal, 18)
            .frame(height: 42)
        }
        .frame(minWidth: 645, minHeight: 350)
        .onChange(of: projects.query) { projects.selected = projects.visible.first?.id }
        .onExitCommand {
            if projects.query.isEmpty { projects.hide() } else { projects.query = "" }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            studio.open(url)
            return true
        }
    }
}

private struct ProjectRow: View {
    let row: Summary
    let projects: Projects
    @State private var thumbnail: NSImage?

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 7).fill(.quaternary)
                if let thumbnail, !projects.studio.hasUnsavedEdits(row.url) { Image(nsImage: thumbnail).resizable().scaledToFit() }
                else { Image(systemName: row.kind?.symbol ?? "film").font(.title3).foregroundStyle(.secondary) }
            }
            .frame(width: 90, height: 52)
            .clipShape(.rect(cornerRadius: 7))
            .task(id: row.date) {
                thumbnail = nil
                guard let data = try? await Task.detached(operation: { [url = row.url.poster] in try Data(contentsOf: url) }).value
                else { return }
                thumbnail = NSImage(data: data)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(row.name).fontWeight(.medium)
                if row.missing {
                    Text("Project not found").foregroundStyle(.secondary)
                } else if row.recoverable {
                    Text("Recording interrupted").foregroundStyle(.orange)
                } else {
                    HStack(spacing: 6) {
                        Text(row.kind?.rawValue ?? "Project")
                        Text("·")
                        Text(row.duration?.label ?? "—").monospacedDigit()
                        Text("·")
                        Text(ByteCountFormatter.string(fromByteCount: row.size, countStyle: .file))
                    }
                    .foregroundStyle(.secondary).font(.callout)
                }
            }
            .lineLimit(1)
            Spacer()
            if row.missing { Button("Locate…") { projects.locate(row.url) } }
            else if row.recoverable { Button("Recover") { projects.studio.open(row.url) } }
            else if let date = row.date {
                Text(date.formatted(.relative(presentation: .named))).font(.callout).foregroundStyle(.secondary)
            }
            Menu { actions } label: { Image(systemName: "ellipsis").frame(width: 26, height: 26) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Project Actions").help("Project Actions")
        }
        .padding(.vertical, 5)
        .help(row.url.path)
        .contextMenu { actions }
    }

    @ViewBuilder private var actions: some View {
        let studio = projects.studio
        if row.missing {
            Button("Locate…") { projects.locate(row.url) }
            Button("Remove from Recents") { studio.preferences.forget(row.url); projects.refresh() }
        } else {
            Button(row.recoverable ? "Recover" : "Open") { studio.open(row.url) }
            if row.hasPrevious {
                Button("Restore Previous Save as Copy") { studio.open(row.url, previous: true) }
            }
            Button("Rename…") { studio.rename(row.url) }
            Button("Show in Finder") { reveal(row.url) }
            Divider()
            Button("Move to Trash…", role: .destructive) { studio.remove(row.url) }
        }
    }
}
