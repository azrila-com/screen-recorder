import AppBase
import AppKit
import SwiftUI

private extension NSToolbarItem.Identifier {
    static let project = Self("Project")
    static let history = Self("History")
    static let tools = Self("Canvas")
    static let actions = Self("Actions")
    static let export = Self("Export")
}

extension ProjectWindow: NSToolbarDelegate {
    private var titleLimit: CGFloat { window.frame.width < 1010 ? 96 : 215 }

    func windowDidResize(_ notification: Notification) {
        if titleWidth?.constant != titleLimit { titleWidth?.constant = titleLimit }
    }

    func installToolbar() {
        window.titlebarAppearsTransparent = false
        window.toolbarStyle = .unified
        let bar = NSToolbar(identifier: "Workspace")
        bar.delegate = self
        bar.displayMode = .iconOnly
        bar.centeredItemIdentifiers = [.tools]
        window.toolbar = bar
        window.titlebarSeparatorStyle = .line
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.project, .space, .history, .flexibleSpace, .tools, .flexibleSpace, .actions, .space, .export]
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarAllowedItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        item.label = id == .tools ? "Editing Tools" : id.rawValue
        item.autovalidates = false
        let actions = WorkspaceActions(editor: editor, id: id)
        let view = NSHostingView(rootView: actions.fixedSize(horizontal: id != .project, vertical: true))
        view.sizingOptions = [.intrinsicContentSize]
        item.view = view
        item.isBordered = false
        if id == .project {
            item.visibilityPriority = .high
            view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            view.widthAnchor.constraint(greaterThanOrEqualToConstant: 74).isActive = true
            let limit = view.widthAnchor.constraint(lessThanOrEqualToConstant: titleLimit)
            limit.isActive = true
            titleWidth = limit
        }
        if id == .history {
            item.visibilityPriority = .low
            let menu = NSMenu()
            menu.items = [
                .action("Undo") { [weak editor] in editor?.undo() },
                .action("Redo") { [weak editor] in editor?.redo() }
            ]
            item.menuFormRepresentation?.submenu = menu
        }
        if id == .actions {
            item.menuFormRepresentation = .action("Search Commands…") { [weak editor] in editor?.perform(.commands) }
        }
        if id == .export { item.visibilityPriority = .user }
        return item
    }
}

struct KeyboardHint: View {
    let symbols: [String]
    var body: some View {
        HStack(spacing: 2) {
            ForEach(symbols, id: \.self) { symbol in
                Text(symbol).font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 4.5).frame(minWidth: 18, minHeight: 18)
                    .foregroundStyle(Color(nsColor: Style.keyText))
                    .background(Color(nsColor: Style.keyFill), in: .rect(cornerRadius: 4.5))
            }
        }
        .accessibilityHidden(true)
    }
}

private struct WorkspaceActions: View {
    let editor: Editor
    let id: NSToolbarItem.Identifier

    var body: some View {
        Group {
            switch id {
            case .project: project
            case .history:
                HStack(spacing: 3) {
                    IconButton("Undo", "arrow.uturn.backward", shortcut: "⌘Z") { editor.undo() }.disabled(!editor.canUndo)
                    IconButton("Redo", "arrow.uturn.forward", shortcut: "⇧⌘Z") { editor.redo() }.disabled(!editor.canRedo)
                }
            case .tools: tools
            case .actions:
                Button { editor.perform(.commands) } label: {
                    HStack(spacing: 7) {
                        Text("Actions")
                        KeyboardHint(symbols: ["⌘", "K"])
                    }
                    .frame(height: 28)
                }
                .help("Search Commands  ⌘K")
                .buttonStyle(BarStyle())
            case .export: output
            default: EmptyView()
            }
        }
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(.primary)
        .menuStyle(.borderlessButton)
    }

    private var project: some View {
        Menu {
            Button("Rename…") { editor.owner?.rename() }.disabled(editor.exporter.isBusy)
            Button("Save As…") { editor.owner?.saveAs() }
            Button("Show Project in Finder") { reveal(editor.document.url) }
            Button("Projects…") { Studio.shared.projects.show() }
            Divider()
            Button("Move to Trash…", role: .destructive) { editor.owner?.remove() }
        } label: {
            Text(editor.name).font(.system(size: 14, weight: .semibold)).lineLimit(1).truncationMode(.middle)
        }
        .frame(maxWidth: 215)
        .help(editor.name)
    }

    private var tools: some View {
        HStack(spacing: 16) {
            Button { editor.perform(.crop) } label: {
                Label("Crop", systemImage: "crop")
            }
            .buttonStyle(.plain)
            Divider().frame(height: 15)
            Menu {
                Button("Zoom", systemImage: Effect.Kind.zoom.symbol) { editor.perform(.zoom) }
                Button("Loupe", systemImage: Effect.Kind.loupe.symbol) { editor.perform(.loupe) }
            } label: {
                let kind = editor.tool == .loupe ? Effect.Kind.loupe : .zoom
                Label(kind.rawValue, systemImage: kind.symbol)
            }
            .foregroundStyle(editor.tool?.isZoom == true ? Color.accentColor : Color.primary)
            Menu {
                ForEach([Effect.Kind.cover, .blur, .highlight], id: \.self) { kind in
                    Button(kind.rawValue, systemImage: kind.symbol) { editor.useTool(kind) }
                }
                Divider()
                Button("Review Before Sharing…", systemImage: "checkmark.shield") { editor.perform(.review) }
                let masks = editor.edit.effects.filter { $0.kind.isMask }
                if !masks.isEmpty {
                    Section("In This Project") {
                        ForEach(masks) { mask in
                            if let range = editor.timeline.visible(mask.range) {
                                Button("\(mask.name)   \(range.lowerBound.label)") {
                                    editor.playback.pause()
                                    editor.playback.seek(range.lowerBound)
                                    editor.select(mask.id)
                                }
                            }
                        }
                    }
                }
            } label: {
                if let tool = editor.tool, tool.isMask {
                    Label(tool.rawValue, systemImage: tool.symbol)
                } else {
                    Label("Mask", systemImage: "rectangle.dashed")
                }
            }
            .foregroundStyle(editor.tool?.isMask == true ? Color.accentColor : Color.primary)
        }
        .labelStyle(.titleAndIcon)
    }

    private var output: some View {
        HStack(spacing: 9) {
            if let progress = editor.review.progress {
                Button { editor.sheet = .review } label: {
                    Label(progress == 0 ? "Preparing…" : progress.formatted(.percent), systemImage: "checkmark.shield")
                }
                .buttonStyle(.plain)
            }
            if let progress = editor.speech.progress {
                Button { editor.inspect(.captions) } label: {
                    Label(progress == 0 ? "Transcribing…" : progress.formatted(.percent), systemImage: "captions.bubble")
                }
                .buttonStyle(.plain)
            }
            if editor.exporter.isBusy {
                ExportProgress(exporter: editor.exporter)
            } else {
                if let file = editor.exporter.lastFile {
                    IconButton("Show in Finder", "folder.badge.checkmark") { reveal(file) }
                }
                QuickMenu(editor: editor)
                Button { editor.perform(.export) } label: {
                    Text("Export").fontWeight(.semibold).frame(minWidth: 54)
                }
                .buttonStyle(.plain).padding(.horizontal, 11).frame(height: 29)
                .background(.primary.opacity(0.115), in: .capsule)
                .help("Export…  ⇧⌘E")
            }
            Divider().frame(height: 16).padding(.horizontal, 3)
            IconButton("Toggle Inspector", "sidebar.right", selected: editor.inspectorVisible) { editor.perform(.inspector) }
        }
    }
}
